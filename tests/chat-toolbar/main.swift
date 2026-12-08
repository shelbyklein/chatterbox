import AppKit
import SwiftUI

// Run through scripts/test-chat-toolbar.sh. Uses copies of saved chats; no agent is resumed.
// Checks #29: the chat's toolbar items survive a chat switch and show the new chat.
let app = NSApplication.shared
app.setActivationPolicy(.regular)

typealias CaptureFn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
let capture = unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"), to: CaptureFn.self)

func save(_ window: NSWindow, _ name: String, _ out: String) {
    window.displayIfNeeded()
    let rep: NSBitmapImageRep
    if let image = capture(.null, 8, UInt32(window.windowNumber), 1 | 8)?.takeRetainedValue() {
        rep = NSBitmapImageRep(cgImage: image)
    } else {
        // The harness may lack screen capture permission. Render the actual native
        // window frame (including its toolbar) directly instead.
        guard let frame = window.contentView?.superview,
              let bitmap = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { return }
        frame.cacheDisplay(in: frame.bounds, to: bitmap)
        rep = bitmap
    }
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(out)/\(name).png"))
}

func pressAccessible(_ label: String, in root: Any) -> Bool {
    guard let object = root as? NSObject else { return false }
    if object.responds(to: NSSelectorFromString("accessibilityLabel")),
       (object.value(forKey: "accessibilityLabel") as? String) == label,
       object.responds(to: NSSelectorFromString("accessibilityPerformPress")) {
        return object.perform(NSSelectorFromString("accessibilityPerformPress")) != nil || true
    }
    if object.responds(to: NSSelectorFromString("accessibilityChildren")),
       let kids = object.value(forKey: "accessibilityChildren") as? [Any] {
        for kid in kids where pressAccessible(label, in: kid) { return true }
    }
    return false
}

@MainActor
func run() async throws {
    guard let root = ProcessInfo.processInfo.environment["CHATTERBOX_DATA_DIR"],
          root.hasPrefix("/tmp/chatterbox-perf.") else { fatalError("Use the isolated runner") }
    let out = ProcessInfo.processInfo.environment["TOOLBAR_OUT"] ?? "/tmp"
    UserDefaults.standard.setVolatileDomain([
        "companionEnabled": false, "notifyNeeds": false,
        "notifyFinished": false, "keepMacAwake": false,
        "themeBackground": ProcessInfo.processInfo.environment["TOOLBAR_THEME"] ?? "standard", "settingsPage": ProcessInfo.processInfo.environment["TOOLBAR_PAGE"] ?? "models"
    ], forName: UserDefaults.argumentDomain)
    let model = AppModel()
    for pin in PinStore.shared.pins { PinStore.shared.remove(pin) }
    for path in ["/Applications", "/System/Applications/Notes.app", "/System/Applications/Calendar.app"] {
        PinStore.shared.add(Pin(title: URL(fileURLWithPath: path).lastPathComponent, kind: path.hasSuffix(".app") ? .app : .file, target: path, place: nil))
    }
    let chats = model.activeSessions.filter { $0.record.backend == .claude && $0.record.projectFolder != nil }
    let others = model.activeSessions.filter { $0.record.backend == .codex }
    guard chats.count >= 2, let codex = others.first else { fatalError("Need two Claude project chats and a Codex chat") }
    let pinned = ProcessInfo.processInfo.environment["TOOLBAR_FIRST"].flatMap { t in chats.first { $0.title.hasPrefix(t) } }
    let a = pinned ?? chats[0], b = chats.first { $0.projectName != a.projectName } ?? chats[1]

    let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 1400, height: 800),
                          styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    let host = NSHostingView(rootView: ContentView().environment(model))
    host.sizingOptions = [.minSize]
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    app.activate(ignoringOtherApps: true)

    // The window installs its toolbar (and opens on Home) once it's on screen.
    try await Task.sleep(for: .milliseconds(1500))
    let openedOnHome = model.showingHome
    func show(_ s: ChatSession) async throws {
        model.showingHome = false; model.showingCommandCenter = false; model.showingSettings = false
        model.selectedID = s.id
        try await Task.sleep(for: .milliseconds(900))
    }
    func items() -> [ObjectIdentifier] { (window.toolbar?.items ?? []).map(ObjectIdentifier.init) }

    var failures = 0
    func check(_ ok: Bool, _ what: String) { print(ok ? "PASS" : "FAIL", what); if !ok { failures += 1 } }
    func item(_ id: String) -> NSToolbarItem? { window.toolbar?.items.first { $0.itemIdentifier.rawValue == "chatterbox.\(id)" } }
    func hidden(_ id: String) -> Bool { if #available(macOS 15.0, *) { return item(id)?.isHidden ?? true } else { return item(id)?.view?.isHidden ?? true } }

    try await show(a)
    check(WindowToolbar.made.count == 1, "one toolbar for the window (\(WindowToolbar.made.map(\.debugState)))")
    check(window.toolbar?.items.contains { $0.itemIdentifier.rawValue == "chatterbox.pins" } == false, "no pins in the toolbar")
    let first = items()
    let titleWidth = item("title")?.view?.frame.width ?? 0
    // AppKit adds four points of field padding to the constrained 200-point label.
    check((200...205).contains(titleWidth), "fixed title width reserves navigation space (\(titleWidth))")
    func checkGlobalBar(_ page: String) {
        check(["views", "automations", "usage", "terminal", "settings", "newChat"].allSatisfy { !hidden($0) }, "same global controls on \(page)")
        check(abs((item("title")?.view?.frame.width ?? 0) - titleWidth) < 1, "title space unchanged on \(page)")
    }
    check(first.count >= 10, "toolbar has its items (\(first.count)) for \(a.projectName)")
    check(window.title == a.title, "window title is the chat's (\(window.title))")
    check(hidden("tone") && hidden("place") && hidden("repo"), "session tools are inside the chat, not duplicated in the global toolbar")
    save(window, "12-session-tools", out)
    // Render the panel directly: this harness does not reliably expose SwiftUI controls
    // through AX or synthetic clicks. Actual popover interaction remains an installed check.
    let toolsBridge = ChatToolbarBridge()
    let toolsPanel = IssuesPanelState()
    toolsBridge.attach(a, owner: UUID(), issuesPanel: toolsPanel, showImages: {}, toggleTerminal: {}, chooseProject: {})
    let toolsWindow = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 560, height: 300), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    toolsWindow.appearance = NSAppearance(named: .darkAqua)
    // The session's controls, in the thread sidebar now (they were a column of icons).
    toolsWindow.setContentSize(NSSize(width: 320, height: 800))
    toolsWindow.contentView = NSHostingView(rootView: ThreadSidebar(session: a, bridge: toolsBridge, modelSummary: "Opus 5.5 \u{00B7} Medium")
        .environment(model).environment(\.colorScheme, .dark))
    toolsWindow.orderFrontRegardless()
    try await Task.sleep(for: .milliseconds(400))
    save(toolsWindow, "13-session-tools-panel", out)
    toolsWindow.close()
    window.makeKeyAndOrderFront(nil)
    app.activate(ignoringOtherApps: true)
    let order = (window.toolbar?.items ?? []).map { $0.itemIdentifier.rawValue.replacingOccurrences(of: "chatterbox.", with: "") }
    check(order.prefix(2) == ["title", "views"] && order.suffix(7) == ["usage", "terminal", "feedback", "NSToolbarSpaceItem", "settings", "NSToolbarSpaceItem", "newChat"]
            && order.contains("newChat") && !order.contains("threadSidebar") && !order.contains("images") && !order.contains("remote"),
          "order: title, views; usage, terminal and Feedback; Settings, New Chat, then About this Thread (\(order))")
    save(window, "1-\(a.projectName)", out)
    let baseline = Attention.shared.viewCounts(in: model)
    func fixture(_ title: String, project: Bool = false, studio: Bool = false, pending: Bool = false) -> ChatSession {
        var record = ConversationRecord(model: "opus", effort: "medium", personality: .pragmatic)
        record.title = title
        if project { record.projectFolder = root + "/badge-project" }
        if studio { record.studioID = UUID() }
        if pending { record.items = [DisplayItem(kind: .questions, text: "Choose a layout", approvalState: .pending), DisplayItem(kind: .approval, text: "Approve", approvalState: .pending)] }
        return model.insertSession(record)
    }
    let badgeProject = fixture("Badge project", project: true, pending: true)
    let badgeStudio = fixture("Badge studio", studio: true, pending: true)
    let badgeChat = fixture("Badge chat", pending: true)
    model.showingSettings = true
    badgeStudio.isRunning = true; Attention.shared.update(badgeStudio, model: model)
    badgeStudio.isRunning = false; Attention.shared.update(badgeStudio, model: model)
    let counts = Attention.shared.viewCounts(in: model)
    check(counts.projects == baseline.projects + 1 && counts.studios == baseline.studios + 1 && counts.chats == baseline.chats + 1, "view counts classify sessions and deduplicate pending requests plus unread reply")
    Attention.shared.markSeen(badgeStudio.id)
    check(Attention.shared.viewCounts(in: model) == counts, "seeing a finished Studio reply does not clear its pending requests")
    let finishedChat = fixture("Finished badge chat")
    finishedChat.isRunning = true; Attention.shared.update(finishedChat, model: model)
    finishedChat.isRunning = false; Attention.shared.update(finishedChat, model: model)
    check(Attention.shared.viewCounts(in: model).chats == counts.chats + 1, "unseen finished chat adds a view count")
    Attention.shared.markSeen(finishedChat.id)
    check(Attention.shared.viewCounts(in: model) == counts, "opening completion clears its view count")
    try await Task.sleep(for: .milliseconds(600))
    if let group = item("views") as? NSToolbarItemGroup {
        check(group.subitems[0].toolTip?.contains("sessions need you") == true && group.subitems[1].toolTip?.contains("sessions need you") == true && group.subitems[2].toolTip?.contains("sessions need you") == true, "all three view buttons expose waiting counts")
    }
    save(window, "11-view-badges", out)
    for session in [badgeProject, badgeStudio, badgeChat, finishedChat] { session.record.archivedAt = Date() }
    check(Attention.shared.viewCounts(in: model) == baseline, "archived sessions do not leave navigation badges")
    model.showingSettings = false
    try await show(b)
    check(items() == first, "same toolbar items after switching to \(b.projectName)")
    check(window.title == b.title, "title follows the switch")
    save(window, "2-\(b.projectName)", out)
    try await show(codex)
    check(items() == first, "same toolbar items for a Codex chat")
    save(window, "3-codex", out)
    try await show(a)
    check(items() == first, "same toolbar items after four switches")
    // The terminal button acts on the chat now showing.
    if let terminal = item("terminal"), let action = terminal.action { NSApp.sendAction(action, to: terminal.target, from: terminal) }
    try await Task.sleep(for: .milliseconds(700))
    save(window, "4-terminal-open", out)
    let before = WindowToolbar.reinstalls
    model.showingSettings = true
    var last = CFAbsoluteTimeGetCurrent(), worst = 0.0
    for _ in 0..<150 { try await Task.sleep(for: .milliseconds(20)); let t = CFAbsoluteTimeGetCurrent(); worst = max(worst, t - last); last = t }
    print("DIAG settings 3s: reinstalls \(WindowToolbar.reinstalls - before), worst main-thread gap \(Int(worst * 1000)) ms")
    check(WindowToolbar.reinstalls - before < 5, "Settings doesn't make the toolbar fight SwiftUI")
    check(window.title == "Settings", "title reads Settings on the Settings page")
    check(!hidden("terminal") && item("terminal")?.isEnabled == false, "Settings retains disabled Terminal")
    checkGlobalBar("Settings")
    save(window, "5-settings", out)
    model.showingSettings = false
    try await Task.sleep(for: .milliseconds(1500))
    check(items() == first && !hidden("terminal"), "chat items return, same items, after Settings")
    // Home and back.
    model.showingHome = true
    window.makeKeyAndOrderFront(nil)
    // Native toolbar validation follows the page's layout; wait for the actual
    // state rather than assuming an 800 ms page-switch deadline.
    for _ in 0..<30 {
        if !hidden("terminal") && item("terminal")?.isEnabled == false && window.title == "Studios" { break }
        try await Task.sleep(for: .milliseconds(100))
    }
    check(!hidden("terminal") && item("terminal")?.isEnabled == false && window.title == "Studios", "Studios retains disabled Terminal and uses its own title (title=\(window.title), terminal=\(String(describing: item("terminal")?.isEnabled)))")
    checkGlobalBar("Studios")
    save(window, "6-home", out)
    model.showingHome = false
    try await Task.sleep(for: .milliseconds(1200))
    check(!hidden("terminal") && window.title == a.title && items() == first, "back from Home: chat items, title and same items")
    model.showingHome = true
    if let group = item("views") as? NSToolbarItemGroup, let action = group.action {
        check(group.subitems.count == 6 && group.subitems.map(\.label) == ["Activity", "Projects", "Studios", "Chats", "Assistants", "Command Center"], "six navigation views share the group, in order")
        if let automations = item("automations"), let open = automations.action {
            NSApp.sendAction(open, to: automations.target, from: automations)
        } else { check(false, "Automations has its own button") }
        check(model.showingAutomations && !(0..<6).contains(where: group.isSelected(at:)), "Automations opens from its own toolbar button (automations=\(model.showingAutomations) index=\(group.selectedIndex) selected=\((0..<6).map(group.isSelected(at:))))")
        try await Task.sleep(for: .milliseconds(600))
        checkGlobalBar("Automations")
        check(item("terminal")?.isEnabled == false, "Automations Terminal is disabled")
        save(window, "7-automations", out)
        let count = model.sessions.count
        group.selectedIndex = 3
        NSApp.sendAction(action, to: group.target, from: group)
        try await Task.sleep(for: .milliseconds(500))
        checkGlobalBar("Chats")
        check(model.showingChatsSidebar && !model.showingAutomations && model.sessions.count == count, "Chats navigation shows standalone sidebar without creating a session (chats=\(model.showingChatsSidebar) automations=\(model.showingAutomations) count=\(model.sessions.count)/\(count) selected=\(model.selected?.title ?? "nil") folder=\(model.selected?.record.projectFolder ?? "nil") studio=\(model.studioSidebarID?.uuidString ?? "nil") home=\(model.showingHome))")
        if let plus = item("newChat"), let action = plus.action {
            NSApp.sendAction(action, to: plus.target, from: plus)
            try await Task.sleep(for: .milliseconds(800))
            // It asks for a name first; the name given is the session's.
            check(model.namingNewSession != nil && model.namingNewSession?.studio == nil, "trailing + asks for the new session's name")
            save(window, "15-name-new-session", out)
            if let request = model.namingNewSession { model.startNewSession(request, name: "Logo ideas"); model.namingNewSession = nil }
            try await Task.sleep(for: .milliseconds(500))
            check(model.showingChatsSidebar && model.selected?.record.projectFolder == nil && model.selected?.items.isEmpty == true && model.selected?.title == "Logo ideas", "and opens a standalone session with that name")
            let unnamed = model.startNewSession(.init(studio: nil, backend: nil), name: "  ")
            check(unnamed.title == "New chat", "an empty name leaves it to be named from the first message")
            check(group.isSelected(at: 3) && !group.isSelected(at: 1), "New Chat keeps Chats navigation selected")
        } else { check(false, "New Chat + has an action") }
        group.selectedIndex = 1
        NSApp.sendAction(group.action!, to: group.target, from: group)
        check(!model.showingChatsSidebar, "folder navigation returns to Projects")
        checkGlobalBar("Projects")
        group.selectedIndex = 0
        NSApp.sendAction(group.action!, to: group.target, from: group)
        try await Task.sleep(for: .milliseconds(800))
        check(model.showingActivity && model.selected != nil, "Activity tab shows Activity cards in the sidebar while keeping the current session open (showingActivity=\(model.showingActivity) selected=\(model.selected?.title ?? "nil"))")
        checkGlobalBar("Activity")
        check(item("terminal")?.isEnabled == true, "Activity keeps Terminal enabled for the open session")
        save(window, "11-activity", out)
        group.selectedIndex = 4
        NSApp.sendAction(group.action!, to: group.target, from: group)
        try await Task.sleep(for: .milliseconds(600))
        check(model.showingAssistantsSidebar && !model.showingChatsSidebar && !model.showingActivity && group.isSelected(at: 4), "Assistants tab opens dedicated Assistants sidebar (assistants=\(model.showingAssistantsSidebar) chats=\(model.showingChatsSidebar) selected=\(group.isSelected(at: 4)))")
        save(window, "12-assistants", out)
        group.selectedIndex = 5
        NSApp.sendAction(group.action!, to: group.target, from: group)
        try await Task.sleep(for: .milliseconds(800))
        checkGlobalBar("Command Center")
        check(item("terminal")?.isEnabled == false, "Command Center Terminal is disabled")
        save(window, "10-command-center", out)
        group.selectedIndex = 1
        NSApp.sendAction(group.action!, to: group.target, from: group)
    } else { check(false, "view group has a working action") }
    // Exercise the same ContentView sidebar entry point in both navigation pages.
    window.contentView = nil
    window.orderOut(nil)
    try await Task.sleep(for:.milliseconds(300))
    setenv("CHATTERBOX_TEST_SIDEBAR_ONLY", "520", 1)
    AppPreferences.defaults.set(false,forKey:"sidebarProjectsCollapsed")
    AppPreferences.defaults.set(false,forKey:"sidebarChatsCollapsed")
    AppPreferences.defaults.set(true,forKey:"macProjectsSidebarCards")
    AppPreferences.defaults.set("wordpress",forKey:"sidebarTagFilter")
    let sideWindow = NSWindow(contentRect:NSRect(x:60,y:80,width:520,height:900),styleMask:[.titled,.closable],backing:.buffered,defer:false)
    sideWindow.appearance=NSAppearance(named:.darkAqua)
    sideWindow.contentView=NSHostingView(rootView:ContentView().environment(model).environment(\.colorScheme,.dark))
    sideWindow.orderFrontRegardless()
    model.showingChatsSidebar = true
    model.showingSettings = true
    finishedChat.record.archivedAt = nil
    finishedChat.isRunning = true; Attention.shared.update(finishedChat, model: model)
    finishedChat.isRunning = false; Attention.shared.update(finishedChat, model: model)
    model.showingSettings = false
    MacHomeDebug.cards=[:]
    try await Task.sleep(for:.seconds(1))
    // SwiftUI does not expose this offscreen sidebar through the harness AX tree.
    // Inspect the native captures for section and filter parity instead.
    print("RENDER Chats sidebar with project tag filter: inspect 8-chats-sidebar.png")
    save(sideWindow,"8-chats-sidebar",out)
    check(Attention.shared.finishedChats(in: model).contains(where: { $0.id == finishedChat.id }), "Chats sidebar fixture contains an unread finished reply")
    check(Attention.shared.openFinishedChat(finishedChat.id, in: model) && !Attention.shared.unread.contains(finishedChat.id), "New replies opens the chat and clears the unread entry")
    try await Task.sleep(for: .milliseconds(400))
    save(sideWindow, "14-chats-caught-up", out)
    AppPreferences.defaults.set("",forKey:"sidebarTagFilter")
    model.showingChatsSidebar = false
    MacHomeDebug.cards=[:]
    try await Task.sleep(for:.seconds(1))
    print("RENDER Projects sidebar: inspect 9-projects-sidebar.png")
    save(sideWindow,"9-projects-sidebar",out)
    unsetenv("CHATTERBOX_TEST_SIDEBAR_ONLY")
    // Archive uses the same AppModel action as the session's context menu.
    // All sessions here are disposable copies/fixtures, never the user's originals.
    sideWindow.orderOut(nil)
    window.makeKeyAndOrderFront(nil)
    for view in [AppModel.MainView.projects, .studios, .chats] {
        let session = fixture("Archive \(view.rawValue)", project: view == .projects)
        session.record.items = [DisplayItem(kind: .user, text: "Archive this test session")]
        if view == .studios {
            let studio = Studio(name: "Archive Studio", folder: root)
            model.studios.append(studio)
            session.record.studioID = studio.id
        }
        model.showView(view)
        try await show(session)
        let studio = model.studioSidebarID, chats = model.showingChatsSidebar
        let count = model.sessions.count
        save(window, "archive-\(view.rawValue)-before", out)
        model.archive(session)
        try await Task.sleep(for: .milliseconds(500))
        check(model.selectedID == nil && session.record.archivedAt != nil, "archiving \(view.rawValue) clears the selected session")
        check(model.studioSidebarID == studio && model.showingChatsSidebar == chats,
              "archiving \(view.rawValue) preserves the sidebar view")
        check(model.sessions.count == count, "archiving \(view.rawValue) creates no replacement")
        save(window, "archive-\(view.rawValue)-after", out)
    }
    let current = fixture("Keep open", project: true)
    let other = fixture("Archive elsewhere", pending: true)
    try await show(current)
    model.showingHome = true
    model.archive(other)
    check(model.selectedID == current.id && model.showingHome, "archiving another session leaves the selection and overview alone")
    model.archive(current)
    check(model.selectedID == nil && model.showingHome, "archiving the selected session from overview preserves overview")
    model.showingHome = false
    for session in model.activeSessions { session.record.archivedAt = Date() }
    let lastSession = fixture("Last session", project: true)
    try await show(lastSession)
    let lastCount = model.sessions.count
    model.archive(lastSession)
    check(model.selectedID == nil && model.activeSessions.isEmpty && model.sessions.count == lastCount,
          "archiving the last session leaves an empty pane without creating a chat")
    let empty = fixture("Empty session")
    try await show(empty)
    let emptyCount = model.sessions.count
    model.archive(empty)
    check(model.selectedID == nil && model.activeSessions.isEmpty && model.sessions.count == emptyCount - 1,
          "archiving an empty last session keeps cleanup without creating a replacement")
    print(failures == 0 ? "RESULT all passed" : "RESULT \(failures) failed")
    exit(failures == 0 ? 0 : 1)
}

Task { @MainActor in
    do { try await run() } catch { print("error", error); exit(1) }
}
app.run()
