@testable import ChatterboxTestEngine
import AppKit
import SwiftUI
// Settings → Tools at the Chatterbox level, and a project's Tools… sheet, against a fixture
// home folder. Evidence: chatterbox.png, project.png.
let app=NSApplication.shared
app.setActivationPolicy(.accessory)
@MainActor func shot(_ view:some View,_ size:NSSize,_ name:String,_ root:String) async throws {
    let window=NSWindow(contentRect:NSRect(origin:.init(x:40,y:40),size:size),styleMask:[.titled],backing:.buffered,defer:false)
    window.appearance=NSAppearance(named:.darkAqua)
    window.contentView=NSHostingView(rootView:view.frame(width:size.width,height:size.height).environment(\.colorScheme,.dark).background(Color(white:0.12)))
    window.orderFrontRegardless()
    try await Task.sleep(for:.seconds(2))
    let v=window.contentView!;v.layoutSubtreeIfNeeded()
    let rep=v.bitmapImageRepForCachingDisplay(in:v.bounds)!;v.cacheDisplay(in:v.bounds,to:rep)
    try rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:root+"/"+name))
    window.orderOut(nil)
}
// Keeps the height asked for on any screen: rows below the window's edge have no accessibility elements.
final class TallWindow: NSWindow {
    override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
}
// Exercise the shared grid through the three real Settings tabs in the isolated fixture.
@MainActor func checkScopeGrids(_ model: AppModel, _ root: String) async throws {
    let tags = [("wordpress", "WordPress"), ("oxygen", "Oxygen Builder"), ("ios-app", "iOS App"), ("meta-ads", "Meta Ads")]
        .enumerated().map { ContextTag(id: $1.0, name: $1.1, sortOrder: $0) }
    let website = HubSpoke(kind: .project, target: root + "/playcase.gg", label: "playcase.gg")
    let marketing = HubSpoke(kind: .project, target: root + "/marketing", label: "Marketing")
    let events = HubSpoke(kind: .project, target: root + "/events", label: "Events")
    let play = Hub(name: "PlayCase", spokes: [website, marketing], sortOrder: 0)
    let usa = Hub(name: "USA Archery", spokes: [events], sortOrder: 1)
    let skd = Hub(name: "SKD", sortOrder: 2)
    model.hubs = [play, usa, skd, Hub(name: "Retro RPGs", sortOrder: 3), Hub(name: "Apps & Tools", sortOrder: 4)]
    try ContextTags.save(ContextTagRegistry(tags: tags, projectTags: [website.normalizedTarget: ["wordpress"]]))
    let agents = zip(["Archie", "SKD", "Playbot"], [usa, skd, play]).map { name, hub in
        Companion.Agent(id: UUID(), name: name, scopeKind: "hub", scopeID: hub.id.uuidString,
                        scopeLabel: hub.name, scopes: [.init(kind: "hub", scopeID: hub.id.uuidString, label: hub.name)], sessionID: UUID(), enabled: true)
    }
    AgentModel.shared.load(.init(revision: 1, agents: agents))
    let skill = try SkillCatalog.createSkill(slug: "app-icon-design", name: "App Icon Design",
        description: "Design app icons for iOS and macOS.", categories: ["iOS & Mac"], body: "Draw an icon.")
    let server = ToolServer(name: "design", kind: .command, command: "design-mcp")
    try ToolScopes.save([
        ToolScope.chatterbox.key: ToolSet(servers: [server]),
        ToolScope.hub(play.id).key: ToolSet(skills: [skill.id]),
        ToolScope.project(marketing.normalizedTarget).key: ToolSet(off: [ToolKey.skill(skill.id)])
    ])
    var record = ConversationRecord(model: "default", effort: "", personality: .neutral)
    record.projectFolder = root + "/Workspace/Illustration and product photography archive"
    record.title = "Review campaign artwork for the spring launch"
    _ = model.insertSession(record)
    for i in 1...21 {
        var thread = ConversationRecord(model: "default", effort: "", personality: .neutral)
        thread.title = "Campaign brief \(i)"
        _ = model.insertSession(thread)
    }

    let window = TallWindow(contentRect: NSRect(x: 40, y: 40, width: 1520, height: 1200),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .darkAqua)
    defer { window.orderOut(nil) }
    func show(_ view: some View) async throws {
        window.contentView = NSHostingView(rootView: view.environment(model).environment(\.colorScheme, .dark).background(Color.black))
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(450))
    }
    func capture(_ name: String) throws {
        let view = window.contentView!
        view.layoutSubtreeIfNeeded()
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: root + "/" + name + ".png"))
    }
    // SwiftUI's accessibility nodes expose AppKit selectors without conforming
    // to NSAccessibilityProtocol. Traverse the actual controls in the test window.
    func controls(_ node: AnyObject) -> [AnyObject] {
        let children = node.accessibilityChildren?() as? [AnyObject] ?? []
        return [node] + children.flatMap(controls)
    }
    func all() -> [AnyObject] { controls(window.contentView!) }
    func toggle(_ scope: ToolScope) -> AnyObject? {
        all().first { $0.accessibilityIdentifier?() == "scope-\(scope.key)" }
    }
    func button(_ label: String) -> AnyObject? { all().first { $0.accessibilityLabel?() == label } }
    func press(_ control: AnyObject?, _ name: String) async throws {
        precondition(control?.accessibilityPerformPress?() == true, "Missing control: \(name)")
        try await Task.sleep(for: .milliseconds(225))
    }
    func change(_ scope: ToolScope) async throws -> ToolSet {
        let before = ToolScopes.load()
        try await press(toggle(scope), scope.key)
        let after = ToolScopes.load()
        let changed = Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }
        precondition(changed == [scope.key], "Expected only \(scope.key) to change, got \(changed)")
        return after[scope.key] ?? ToolSet()
    }
    func checkLayout(_ count: Int) {
        print("Checking \(count) columns across \(all().count) elements"); fflush(stdout)
        let playbooks = tags.map { tag in
            let control = toggle(.tag(tag.id))!
            precondition(control.accessibilityLabel?() == tag.name)
            return control.accessibilityFrame!()
        }
        let xs = Set(playbooks.map { $0.midX.rounded() })
        precondition(xs.count == count, "Expected \(count) columns, got \(playbooks)")
        for (i, agent) in agents.enumerated() {
            let frame = toggle(.agent(agent.id))!.accessibilityFrame!()
            precondition(abs(frame.midX - playbooks[i].midX) < 1, "Agent columns align with Playbooks")
        }
    }
    for (width, n) in [(0, 1), (531, 1), (532, 2), (803, 2), (804, 3), (1075, 3), (1076, 4), (1800, 4)] {
        precondition(ScopeEnablementView.columns(for: CGFloat(width)) == n)
    }
    print("Scope grid evidence: \(root)"); fflush(stdout)
    // Query only this process to make SwiftUI vend its accessibility children.
    var value: CFTypeRef?
    _ = AXUIElementCopyAttributeValue(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute as CFString, &value)

    try await show(SkillsDirectoryView())
    checkLayout(4)
    try capture("skills")
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    func filter(_ query: String) async throws {
        let field = descendants(window.contentView!).compactMap { $0 as? NSTextField }
            .first { $0.placeholderString?.contains("Filter Playbooks") == true }!
        precondition(window.makeFirstResponder(field))
        let editor = field.currentEditor() as! NSTextView
        editor.selectAll(nil)
        editor.insertText(query, replacementRange: editor.selectedRange())
        try await Task.sleep(for: .milliseconds(250))
    }
    // Exercise the native Space key action with focus on WordPress. No system
    // keyboard navigation preference needs to be changed for the test.
    let switches = descendants(window.contentView!).compactMap { $0 as? NSSwitch }
    let first = switches.filter { $0.controlSize == .small }.min {
        let a = $0.convert($0.bounds, to: window.contentView)
        let b = $1.convert($1.bounds, to: window.contentView)
        return (a.midY, a.midX) < (b.midY, b.midX)
    }!
    // A switch only takes the key in the active app's key window, and a test started from a
    // background session isn't active. Go in front for this step, then hand focus back.
    let front = NSWorkspace.shared.frontmostApplication
    app.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
    let deadline = Date().addingTimeInterval(5)
    while !(app.isActive && window.isKeyWindow) {
        precondition(Date() < deadline, "The test's window never became active, so the Space key can't be checked")
        try await Task.sleep(for: .milliseconds(20))
    }
    precondition(window.makeFirstResponder(first))
    for type in [NSEvent.EventType.keyDown, .keyUp] {
        window.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)!)
    }
    try await Task.sleep(for: .milliseconds(250))
    precondition(ToolScopes.load()["tag:wordpress"]?.skills == [skill.id])
    if let front, front != .current { front.activate() }
    _ = try await change(.tag("wordpress"))

    let site = ToolScope.project(website.normalizedTarget)
    let event = ToolScope.project(events.normalizedTarget)
    let child = ToolScope.project(marketing.normalizedTarget)
    let initial = ToolScopes.load()
    try await press(button("Show PlayCase Spaces"), "PlayCase")
    try await press(button("Show USA Archery Spaces"), "USA Archery")
    precondition(ToolScopes.load() == initial)
    precondition(toggle(site)!.accessibilityFrame!().midY > toggle(event)!.accessibilityFrame!().midY)
    for (width, count) in [(1200, 3), (920, 2), (760, 1), (1520, 4)] {
        window.setContentSize(NSSize(width: width, height: 1200))
        try await Task.sleep(for: .milliseconds(250))
        checkLayout(count)
        precondition(button("Hide PlayCase Spaces") != nil && button("Hide USA Archery Spaces") != nil)
        try capture("skills-\(count)")
    }
    let siteChanges = try await change(site)
    precondition(siteChanges.off == [ToolKey.skill(skill.id)], "A Space can override its parent Hub")
    _ = try await change(site)
    let tagChanges = try await change(.tag("ios-app"))
    precondition(tagChanges.skills == [skill.id])
    let agentChanges = try await change(.agent(agents[2].id))
    precondition(agentChanges.off == [ToolKey.skill(skill.id)])
    try await press(button("Enabled only"), "Enabled only")
    precondition(toggle(child) == nil && toggle(site) != nil && toggle(.tag("wordpress")) == nil)
    try await press(button("Enabled only"), "Enabled only")
    try await press(button("Hide PlayCase Spaces"), "PlayCase")
    try await press(button("Hide USA Archery Spaces"), "USA Archery")
    precondition(toggle(site) == nil && toggle(event) == nil)
    let folderChanges = try await change(.project(record.projectFolder!))
    precondition(folderChanges.skills == [skill.id])
    try await filter("Marketing")
    precondition(toggle(child) != nil && toggle(site) == nil && toggle(event) == nil)
    try await filter("")
    precondition(toggle(child) == nil)
    try await press(button("Show Threads"), "Threads")
    func threadCount() -> Int {
        all().filter { $0.accessibilityIdentifier?()?.hasPrefix("scope-chat:") == true }.count
    }
    precondition(threadCount() == 20)
    try capture("skills-threads")
    try await press(button("Hide Threads"), "Threads")
    precondition(threadCount() == 0)
    try await filter("Campaign brief")
    precondition(threadCount() == 21)
    let newest = model.sessions.first { $0.title == "Campaign brief 21" }!
    let threadChanges = try await change(.chat(newest.id))
    precondition(threadChanges.skills == [skill.id])
    try await show(MCPServersSettingsView())
    checkLayout(4)
    let serverChanges = try await change(.tag("wordpress"))
    precondition(serverChanges.off.contains(ToolKey.server(server.name)))
    try capture("servers")
    try await show(ConnectorsSettingsView())
    checkLayout(4)
    let connectorChanges = try await change(.hub(usa.id))
    precondition(connectorChanges.off.contains(ToolKey.connector("Gmail")))
    try capture("connectors")
    print("PASS Skills, MCP Servers and Connectors grids, keyboard, overrides, Hub expansion, filters and thread limits")
}

@MainActor func run() async throws {
    let root=ProcessInfo.processInfo.environment["CHATTERBOX_DATA_DIR"]!
    precondition(root.hasPrefix("/tmp/chatterbox-tools-settings."))
    let home=ProcessInfo.processInfo.environment["CHATTERBOX_TOOLS_HOME"]!
    let fm=FileManager.default
    try fm.createDirectory(atPath:home+"/.claude/skills/impeccable",withIntermediateDirectories:true)
    try "---\nname: impeccable\n---\n".write(toFile:home+"/.claude/skills/impeccable/SKILL.md",atomically:true,encoding:.utf8)
    try fm.createDirectory(atPath:home+"/.claude/skills/dev-sync",withIntermediateDirectories:true)
    try "---\nname: dev-sync\n---\n".write(toFile:home+"/.claude/skills/dev-sync/SKILL.md",atomically:true,encoding:.utf8)
    try #"{"mcpServers":{"inspo":{"type":"http","url":"https://inspomcp.dev/api/mcp"},"graft":{"command":"node","args":["graft.mjs","mcp"]}}}"#.write(toFile:home+"/.claude.json",atomically:true,encoding:.utf8)
    try fm.createDirectory(atPath:home+"/.codex",withIntermediateDirectories:true)
    try "[mcp_servers.noun-project]\ncommand = \"node\"\nargs = [\"dist/index.js\"]\nenabled = false\n".write(toFile:home+"/.codex/config.toml",atomically:true,encoding:.utf8)
    ToolDiscovery.noteClaudeServers(["claude.ai Gmail"])
    let folder=root+"/sdhq"; try fm.createDirectory(atPath:folder,withIntermediateDirectories:true)
    try ToolScopes.save([
        "chatterbox":ToolSet(servers:[ToolServer(name:"linear",kind:.url,url:"https://mcp.linear.app/mcp")],off:[ToolKey.skill("impeccable")]),
        ToolScope.project(folder).key:ToolSet(servers:[ToolServer(name:"wordpress",kind:.command,command:"wp-mcp",args:["--site","sdhq"])],off:[ToolKey.connector("Gmail")]),
    ])
    let model=AppModel()
    // Exercise the actual button, including the loading-to-results transition. Rendering
    // SessionToolsSummary by itself never exercises NSPopover's animated window resize.
    @MainActor func openTools(_ backend:Backend,_ name:String) async throws {
        var record=ConversationRecord(model:"default",effort:"",personality:.neutral)
        record.projectFolder=folder;record.activeBackend=backend
        let session=model.insertSession(record)
        let window=NSWindow(contentRect:NSRect(x:80,y:80,width:400,height:500),styleMask:[.titled],backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false;window.appearance=NSAppearance(named:.darkAqua)
        window.contentView=NSHostingView(rootView:ToolsButton(session:session).environment(model).frame(width:400,height:500))
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for:.milliseconds(250))
        let point=window.contentView!.convert(NSPoint(x:200,y:250),to:nil)
        print("Opening Tools: \(name)");fflush(stdout)
        for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
            window.sendEvent(NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!)
        }
        try await Task.sleep(for:.milliseconds(40))
        guard let popover=NSApp.windows.first(where:{$0.isVisible && $0 != window}) else {preconditionFailure("Tools click must present its popover")}
        let first=popover.frame.size
        try await Task.sleep(for:.milliseconds(700))
        precondition(abs(popover.frame.height-first.height)<1 && abs(popover.frame.width-first.width)<1,"Tools must not resize after discovery")
        precondition(popover.frame.height>=360 && popover.frame.height<410,"Tools keeps a bounded, fixed window instead of resizing to its contents (\(popover.frame))")
        if let view=popover.contentView {
            let rep=view.bitmapImageRepForCachingDisplay(in:view.bounds)!;view.cacheDisplay(in:view.bounds,to:rep)
            try rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:root+"/"+name+".png"))
        }
        print("PASS actual Tools popover \(name), stable \(first)");fflush(stdout)
        popover.orderOut(nil);window.orderOut(nil)
    }
    for backend in [Backend.claude,.codex] {try await openTools(backend,"button-"+backend.rawValue)}
    // Populate Studios, Projects, Chats, and a SkillLibrary pack so Settings → Tools renders all segmentations.
    let libPack = root + "/SkillLibrary/print-editorial"
    for sk in ["indesign-proof-notes", "concept-to-indesign"] {
        try fm.createDirectory(atPath: libPack + "/\(sk)", withIntermediateDirectories: true)
        try "---\nname: \(sk)\ndescription: \(sk)\n---\n".write(toFile: libPack + "/\(sk)/SKILL.md", atomically: true, encoding: .utf8)
    }
    let brandStudio=Studio(name:"USA Archery",folder:root+"/studio");try fm.createDirectory(atPath:brandStudio.folder,withIntermediateDirectories:true)
    model.studios=[brandStudio]
    let archie=Companion.Agent(id:UUID(),name:"Archie",scopeKind:"studio",scopeID:brandStudio.id.uuidString,scopeLabel:brandStudio.name,sessionID:UUID(),enabled:true)
    var generalRec=ConversationRecord(model:"default",effort:"",personality:.neutral);generalRec.title="Quick brainstorm"
    _=model.insertSession(generalRec)
    var enrichedSets = ToolScopes.load()
    enrichedSets[ToolScope.studio(brandStudio.id).key] = ToolSet(servers:[ToolServer(name:"vispix",kind:.url,url:"https://mcp.vispix.dev/mcp")], skillFolders:[libPack])
    enrichedSets[ToolScope.agent(archie.id).key] = ToolSet(off:[ToolKey.skill("concept-to-indesign")])
    try ToolScopes.save(enrichedSets)
    AppPreferences.defaults.set(ToolScope.studio(brandStudio.id).key, forKey: "toolsSettingsScope")
    try await shot(ToolsSettingsView().environment(model),NSSize(width:840,height:900),"chatterbox.png",root)
    try await shot(ToolsSheet.project(folder,name:"SDHQ").environment(model),NSSize(width:680,height:900),"project.png",root)
    try await shot(ToolsSheet.studio(brandStudio).environment(model),NSSize(width:680,height:900),"studio.png",root)
    try await shot(ToolsSheet.agent(archie,folder:brandStudio.folder).environment(model),NSSize(width:680,height:900),"agent.png",root)
    var studioRecord=ConversationRecord(model:"default",effort:"",personality:.neutral);studioRecord.studioID=brandStudio.id
    try await shot(SessionToolsSummary(session:model.insertSession(studioRecord)).padding(16).frame(width:320).environment(model),NSSize(width:320,height:360),"popover-studio.png",root)
    // The toolbar's Tools popover for a Claude and a Codex chat in the project.
    try #"{"mcpServers":{"wordpress":{"command":"wp-mcp"}}}"#.write(toFile:folder+"/.mcp.json",atomically:true,encoding:.utf8)
    var sets=ToolScopes.load();sets[ToolScope.project(folder).key]?.off.append(ToolKey.server("graft"));try ToolScopes.save(sets)
    for backend in [Backend.claude,.codex] {
        var record=ConversationRecord(model:"default",effort:"",personality:.neutral);record.projectFolder=folder;record.activeBackend=backend
        let chat=model.insertSession(record)
        try await shot(SessionToolsSummary(session:chat).padding(16).frame(width:320).environment(model),NSSize(width:320,height:360),"popover-\(backend.rawValue).png",root)
    }
    // Settings → Instructions: a Studio's note, the Brief, and each project's handed-across file.
    try "# SDHQ\nBuild with the shared scripts.\n".write(toFile:folder+"/AGENTS.md",atomically:true,encoding:.utf8)
    try "@AGENTS.md\n".write(toFile:folder+"/CLAUDE.md",atomically:true,encoding:.utf8)
    let other=root+"/site"; try fm.createDirectory(atPath:other,withIntermediateDirectories:true)
    try "# Site\nDeploy with wrangler.\n".write(toFile:other+"/AGENTS.md",atomically:true,encoding:.utf8)
    var site=ConversationRecord(model:"default",effort:"",personality:.neutral);site.projectFolder=other
    _=model.insertSession(site)
    model.studios=[Studio(name:"Brand",folder:root+"/studio",instructions:"Use the brand kit in Figma.")]
    try await shot(InstructionsSettingsView().environment(model),NSSize(width:760,height:1100),"instructions.png",root)
    // A large result stays inside the same window; an empty result does too.
    let many=(0..<60).map { "[mcp_servers.server-\($0)]\ncommand = \"test-server\"\n" }.joined(separator:"\n")
    try many.write(toFile:home+"/.codex/config.toml",atomically:true,encoding:.utf8)
    try await openTools(.codex,"button-many")
    try "".write(toFile:home+"/.codex/config.toml",atomically:true,encoding:.utf8)
    try ToolScopes.save([:])
    try await openTools(.codex,"button-empty")
    try await checkScopeGrids(model, root)
    // Clean exits replace the previous-run marker, even if one already exists.
    let diagnostics=URL(fileURLWithPath:root+"/Diagnostics")
    try Data("old marker".utf8).write(to:diagnostics.appendingPathComponent("last-run.json"))
    Diagnostics.shared.stop()
    let saved=try JSONSerialization.jsonObject(with:Data(contentsOf:diagnostics.appendingPathComponent("last-run.json"))) as! [String:Any]
    precondition(saved["pid"] as? Int == Int(ProcessInfo.processInfo.processIdentifier),"the latest run replaces the stale marker")
    precondition(!fm.fileExists(atPath:diagnostics.appendingPathComponent("running.json").path),"a clean exit clears the running marker")
    print("PASS tools settings render, real popovers and crash markers. Evidence: \(root)")
}
Task { @MainActor in do {try await run();exit(0)} catch {print(error);exit(1)} }
app.run()
