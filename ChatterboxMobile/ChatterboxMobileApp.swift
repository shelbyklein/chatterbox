import SwiftUI
import UIKit

@main
struct ChatterboxMobileApp: App {
    @UIApplicationDelegateAdaptor(MobilePushAppDelegate.self) private var delegate
    @State private var hosts = MobileHosts()
    @State private var widgetChat: WidgetChatShortcut?
    @State private var widgetChatResult: UUID?
    @State private var foldDivision: CGRect?
    @AppStorage(MobileAppearance.schemeKey, store: AppPreferences.defaults) private var scheme = "system"

    init() {
        #if DEBUG
        // Skip UIKit animations under XCUITests to avoid 1–1.5s quiescence stalls per tap.
        // Pass CHATTERBOX_TEST_ANIMATIONS=1 in a test that specifically exercises animations.
        if ProcessInfo.processInfo.environment["CHATTERBOX_TEST_HOST"] != nil,
           ProcessInfo.processInfo.environment["CHATTERBOX_TEST_ANIMATIONS"] != "1" {
            UIView.setAnimationsEnabled(false)
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            let store = hosts.active
            Group {
                if store.isPaired {
                    ChatterboxTabs()
                        .modifier(TabletLayoutOnBigScreens())
                        .background { ScreenshotShortcut(store: store).allowsHitTesting(false) }
                        #if DEBUG
                        // A native safe-area fixture for keyboard-sized occlusion on an
                        // open screen. The window stays large while usable height shrinks.
                        .safeAreaInset(edge: .bottom, spacing: 0) {
                            if let raw = ProcessInfo.processInfo.environment["CHATTERBOX_TEST_BOTTOM_OCCLUSION"],
                               let height = Double(raw) {
                                Color.clear.frame(height: height)
                            }
                        }
                        .safeAreaInset(edge: .trailing, spacing: 0) {
                            if let raw = ProcessInfo.processInfo.environment["CHATTERBOX_TEST_TRAILING_OCCLUSION"],
                               let width = Double(raw) {
                                Color.clear.frame(width: width)
                            }
                        }
                        #endif
                } else {
                    ConnectView()
                }
            }
            .id(store.hostID)
            .background { SessionDivisionProbe(division: $foldDivision).allowsHitTesting(false).ignoresSafeArea() }
            .environment(\.foldDivision, foldDivision)
            .environment(store).defaultAppStorage(AppPreferences.defaults)
            .preferredColorScheme(MobileAppearance.colorScheme(scheme))
            // Replies read like on the Mac, at a phone's size.
            .environment(\.readerStyle, .mobile)
            .sheet(isPresented: Binding(get: { store.showingUsage || (store.isPaired && widgetChat != nil) }, set: {
                if !$0 { store.showingUsage = false; widgetChat = nil }
            }), onDismiss: {
                // Open only after the sheet closes, as with other mobile navigation actions.
                if let id = widgetChatResult {
                    widgetChatResult = nil
                    store.pendingComposerFocus = id
                    store.pendingChat = id
                }
            }) {
                if let shortcut = widgetChat {
                    MobileWidgetNewChat(shortcut: shortcut) { widgetChatResult = $0 }.environment(store)
                } else {
                    MobileUsageView().environment(store)
                }
            }
            .modifier(AgentBrowserCoverModifier(hosts: hosts, foldDivision: foldDivision))
            .onOpenURL { url in
                guard url.scheme == Flavor.current.urlScheme else { return }
                if let shortcut = WidgetChatShortcut(url: url) {
                    guard widgetChat == nil else { return }
                    guard let primary = hosts.primary else { return }
                    hosts.select(primary)
                    primary.showingUsage = false
                    widgetChat = shortcut
                    return
                }
                if url.host == "usage" {
                    guard widgetChat == nil else { return }
                    guard let primary = hosts.primary else { return }
                    hosts.select(primary)
                    primary.showingUsage = true
                    return
                }
                if url.host == "browser" {
                    guard widgetChat == nil else { return }
                    let target = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                        .queryItems?.first(where: { $0.name == "url" })?.value
                    store.openAgentBrowser(url: target)
                    return
                }
                if url.host == "screenshot" || url.host == "feedback" {
                    guard store.isPaired else { return }
                    store.startFeedback()
                    return
                }
                guard url.host == "chat",
                      let id = UUID(uuidString: url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))) else { return }
                if let target = hosts.hostOwning(chatID: id) ?? hosts.primary {
                    hosts.select(target)
                    target.pendingChat = id
                }
            }
            // On cold launch the notification can arrive before pairing finishes.
            // Keep the destination pending until its Mac is available.
            .onChange(of: hosts.primary == nil ? nil : MobilePushNotifications.shared.pendingChat, initial: true) { _, id in
                guard let id, let primary = hosts.primary else { return }
                MobilePushNotifications.shared.pendingChat = nil
                hosts.select(primary)
                primary.pendingChat = id
            }
            .onChange(of: MobilePushNotifications.shared.tokenRevision) { _, _ in
                Task { await hosts.primary?.syncPushRegistration(force: true) }
            }
            .onChange(of: MobileAppState.shared.isActive) { _, active in
                guard active, !hosts.paired.isEmpty else { return }
                Task {
                    await MobilePushNotifications.shared.refreshPermission()
                    await hosts.refreshAll(force: true)
                }
            }
            .task(id: "\(MobileAppState.shared.isActive)|\(hosts.paired.count)|\(hosts.active.isPaired)") {
                guard MobileAppState.shared.isActive, !hosts.paired.isEmpty else { return }
                while !Task.isCancelled {
                    await hosts.refreshAll()
                    do { try await Task.sleep(for: .seconds(4)) } catch { break }
                }
            }
            #if DEBUG && !CHATTERBOX_RELAY
            .task { await CompanionTransportProbe.runIfRequested() }
            .task {
                // Simulator tests: pair from the environment instead of typing.
                let env = ProcessInfo.processInfo.environment
                if !store.isPaired, let host = env["CHATTERBOX_TEST_HOST"], let code = env["CHATTERBOX_TEST_CODE"] {
                    try? await store.pair(host: host, code: code)
                }
            }
            #endif
        }
    }
}

/// Isolates Agent Browser cover observation from `WindowGroup.body` so opening or dismissing
/// Agent Browser never re-evaluates `ChatterboxTabs` or resets navigation state.
private struct AgentBrowserCoverModifier: ViewModifier {
    let hosts: MobileHosts
    let foldDivision: CGRect?

    func body(content: Content) -> some View {
        content.fullScreenCover(item: Binding(
            get: { hosts.agentBrowserPresentation },
            set: { if $0 == nil { hosts.dismissAgentBrowser() } }
        )) { target in
            MobileAgentBrowserView()
                .id(target.id)
                .environment(target.store)
                .environment(\.foldDivision, foldDivision)
        }
    }
}

/// Observe the window so the shortcut also reaches content presented above the tabs.
/// A full-screen cover can temporarily remove the underlying view from the hierarchy.
private struct ScreenshotShortcut: UIViewRepresentable {
    let store: MobileStore

    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) { view.store = store }
    static func dismantleUIView(_ view: Probe, coordinator: ()) {
        view.tap.view?.removeGestureRecognizer(view.tap)
    }

    final class Probe: UIView {
        weak var store: MobileStore?
        lazy var tap: UITapGestureRecognizer = {
            let gesture = UITapGestureRecognizer(target: self, action: #selector(capture(_:)))
            gesture.numberOfTouchesRequired = 3
            gesture.numberOfTapsRequired = 1
            gesture.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            gesture.delaysTouchesBegan = false
            gesture.delaysTouchesEnded = false
            return gesture
        }()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let window, tap.view !== window else { return }
            tap.view?.removeGestureRecognizer(tap)
            window.addGestureRecognizer(tap)
        }

        @objc private func capture(_ sender: UITapGestureRecognizer) {
            guard sender.state == .ended, let window = sender.view as? UIWindow,
                  window.windowScene?.activationState == .foregroundActive else { return }
            store?.startScreenshotSidechat(in: window)
        }
    }
}

/// Naming is the last step so cancelling or retrying never loses the marks.
private struct ScreenshotSidechatEditor: View {
    let review: MobileStore.ScreenshotReview
    let open: (UUID) -> Void
    @Environment(MobileStore.self) private var store
    @State private var feedback: MobileReviewResult?
    @State private var askingName = false
    @State private var name = ""
    @State private var creating = false
    @State private var problem: String?

    private var title: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        MobileReviewView(source: .image(review.image, name: "Screenshot"),
                         extras: MobileReviewExtras(image: review.image), submitTitle: "Next",
                         alwaysAttachImage: true, initialTool: .comment, dismissOnAdd: false) { result in
            feedback = result
            askingName = true
        }
        .disabled(creating)
        .overlay { if creating { ProgressView("Creating Sidechat…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14)) } }
        .alert("New Sidechat", isPresented: $askingName) {
            TextField("Thread name", text: $name).accessibilityIdentifier("sidechat-name")
            Button("Cancel", role: .cancel) { feedback = nil }
            Button("Create") { create() }
                .keyboardShortcut(.defaultAction)
                .disabled(title.isEmpty || creating)
        }
        .alert("Couldn’t Start Screenshot Sidechat", isPresented: Binding(
            get: { problem != nil }, set: { if !$0 { problem = nil } }
        )) {
            Button("OK") { askingName = true }
        } message: { Text(problem ?? "") }
    }

    private func create() {
        let requestedTitle = title
        guard !creating, !requestedTitle.isEmpty, let feedback else { return }
        creating = true
        Task {
            do {
                let id = try await store.createScreenshotSidechat(review, title: requestedTitle, feedback: feedback)
                open(id)
            } catch {
                creating = false
                problem = error.localizedDescription
            }
        }
    }
}

/// The iPad layout (sessions beside the open one) on any screen big enough in both directions,
/// whatever width class iOS reports: an open iPhone Duo is "compact" in portrait, like a phone,
/// though it has an iPad mini's room. Phones on their side (short) and narrow iPad windows keep
/// the phone layout.
struct TabletLayoutOnBigScreens: ViewModifier {
    static let minimumSide: CGFloat = 600
    @State private var windowSize: CGSize?

    func body(content: Content) -> some View {
        let layout = GeometryReader { geometry in
            // The keyboard reduces usable height, not the size of the open phone.
            // Window bounds also respect narrow iPad/Stage Manager windows, unlike
            // UIScreen bounds. Keep keyboard avoidance on the content itself.
            let size = windowSize ?? geometry.size
            let big = min(size.width, size.height) >= Self.minimumSide
            content.transformEnvironment(\.horizontalSizeClass) { if big { $0 = .regular } }
        }
        .background { SessionWindowSizeProbe(size: $windowSize).allowsHitTesting(false) }
        #if DEBUG
        // Tests: report compact width on an iPad, as an open iPhone Duo does in portrait.
        if ProcessInfo.processInfo.environment["CHATTERBOX_TEST_COMPACT_WIDTH"] != nil {
            return AnyView(layout.environment(\.horizontalSizeClass, .compact))
        }
        #endif
        return AnyView(layout)
    }
}

/// Measures the app window independently of keyboard/safe-area occlusion. Bounds
/// change when the Duo opens/closes or the iPad window resizes, but not when typing.
private struct SessionWindowSizeProbe: UIViewRepresentable {
    @Binding var size: CGSize?

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.report = { value in if size != value { size = value } }
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) {
        probe.report = { value in if size != value { size = value } }
        probe.check()
    }

    final class Probe: UIView {
        var report: (CGSize) -> Void = { _ in }
        override func didMoveToWindow() { super.didMoveToWindow(); check() }
        override func layoutSubviews() { super.layoutSubviews(); check() }

        func check() {
            guard let value = window?.bounds.size, value.width > 0, value.height > 0 else { return }
            DispatchQueue.main.async { [weak self] in self?.report(value) }
        }
    }
}

/// The home's bottom tabs: Agents first (gateway to the Desk), then Activity, Projects,
/// Studios and Chats. A phone's bar holds five (iOS puts the rest behind More, inside a second
/// navigation bar) and an iPad mini's scrolls the sixth out of sight, so the bar keeps to five
/// everywhere. The Desk opens from the Agents tab (either full Desk or filtered to an Agent).
struct ChatterboxTabs: View {
    typealias Page = ChatListView.Page
    /// The Agents tab (hosts Agents and the Desk inside Tab 1).
    static let agents = Page.agents.rawValue
    /// Legacy identifiers kept for migration and `-mobileChatListPage desk` test launches.
    static let desk = "desk"
    static let legacyAssistants = "assistants"
    @Environment(MobileStore.self) private var store
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// A fresh install opens on Agents; afterwards, on the tab last used.
    @AppStorage("mobileChatListPage") private var tab = ChatterboxTabs.agents
    /// Chats or All, on the Chats tab.
    @AppStorage("mobileChatsScope") private var chatsScope = Page.chats.rawValue
    /// Desk opens from the Agents tab (via the title button or an Agent card).
    @State private var showingDesk = false
    @State private var screenshotDestination: (id: UUID, ownerKey: String)?
    /// Optional scope filter when opening the Desk from a specific Agent card.
    @State private var deskFilter: Companion.DeskTagFilter = .all
    private let pages: [Page] = [.activity, .hubs, .chats, .projects]
    /// Resolve removed or migrated destinations before TabView resets an unknown selection.
    private var selectedTab: String {
        if tab == "pinned" { return Page.activity.rawValue }
        if tab == "studios" { return Page.hubs.rawValue }
        if tab == Self.desk || tab == Self.legacyAssistants { return Self.agents }
        return tab
    }

    var body: some View {
        TabView(selection: Binding(get: { selectedTab }, set: { next in
            if next == Self.agents, showingDesk { showingDesk = false }
            tab = next
        })) {
            Group {
                if showingDesk && sizeClass != .regular {
                    let deskStore = store.hosts?.deskHost ?? store
                    MobileDeskView(initialFilter: deskFilter, onBack: { showingDesk = false })
                        .environment(deskStore)
                } else {
                    ChatListView(fixedPage: .agents, isSelected: selectedTab == Self.agents && !(showingDesk && sizeClass != .regular),
                                 onOpenDesk: { filter in
                                     deskFilter = filter
                                     showingDesk = true
                                 },
                                 initialDeskFilter: deskFilter)
                }
            }
            .environment(\.railTab, Self.agents)
            .tabItem { Label("Agents", systemImage: store.viewIcon(.agents)).environment(\.symbolVariants, .none) }
            .badge(agentsTabBadge)
            .tag(Self.agents)
            ForEach(pages) { page in
                Group {
                    if page == .chats {
                        ChatListView(fixedPage: (store.hosts?.paired.count ?? 0) > 1 || chatsScope == Page.all.rawValue ? .all : .chats, isSelected: selectedTab == page.rawValue,
                                     scopes: [.chats, .all], scope: $chatsScope)
                    } else {
                        ChatListView(fixedPage: page, isSelected: selectedTab == page.rawValue)
                    }
                }
                .environment(\.railTab, page.rawValue)
                .tabItem { Label(page.title, systemImage: page.icon(in: store)).environment(\.symbolVariants, .none) }
                .badge(waiting(on: page))
                .tag(page.rawValue)
            }
        }
        // The open Duo's rail: Back, Session Settings, ⋯ and Feedback under the clock (MobileRail.swift).
        .overlay { MobileRailColumn(tab: selectedTab) }
        // What changed, once after an update brings new lines (Shared/Changelog.swift).
        .whatsNewNote()
        .fullScreenCover(item: Binding(get: { store.screenshotReview }, set: { store.screenshotReview = $0 }), onDismiss: {
            guard let destination = screenshotDestination else { return }
            screenshotDestination = nil
            let owner = store.hosts?.paired.first(where: { $0.computerKey == destination.ownerKey }) ?? store
            owner.pendingComposerFocus = destination.id
            store.pendingChatOwnerKey = destination.ownerKey
            store.pendingChat = destination.id
        }) { review in
            ScreenshotSidechatEditor(review: review) { id in
                screenshotDestination = (id, review.ownerKey)
                store.screenshotReview = nil
            }
            .environment(store)
        }
        // Feedback: the screenshot opens in the same MobileReviewView editor as images and PDFs,
        // then lands in the Chatterbox session's message box ready to send.
        .fullScreenCover(item: Binding(get: { store.feedbackSketch }, set: { store.feedbackSketch = $0 })) { request in
            if let shot = request.background {
                MobileReviewView(
                    source: .image(shot, name: "Screenshot"),
                    extras: MobileReviewExtras(image: shot),
                    submitTitle: "Done",
                    originalAttached: false,
                    alwaysAttachImage: true,
                    initialTool: .pen
                ) { result in
                    store.placeFeedback(result)
                }
            }
        }
        .alert("Couldn't Send Feedback", isPresented: Binding(get: { store.feedbackProblem != nil }, set: { if !$0 { store.feedbackProblem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(store.feedbackProblem ?? "") }
        .onAppear(perform: settleTab)
        // "Go to Desk" from a thread card menu: open the Desk unfiltered so MobileDeskView can
        // jump to the card's column, scroll to it, and highlight it.
        .onChange(of: store.activeDeskReveal, initial: true) { _, request in
            guard request != nil else { return }
            deskFilter = .all
            tab = Self.agents
            showingDesk = true
        }
        // A tapped notification, or a session opened from the Desk, opens in the tab its chat
        // lives in; that tab's list opens it (ChatListView). Also at launch, from a notification.
        .onChange(of: store.pendingChat, initial: true) { _, id in
            guard let id else { return }
            Task {
                let targetStore: MobileStore = {
                    if let key = store.pendingChatOwnerKey,
                       let match = store.hosts?.paired.first(where: { $0.computerKey == key }) {
                        return match
                    }
                    if let match = store.hosts?.paired.first(where: { mac in
                        mac.chatList?.groups.contains(where: { $0.chats.contains { $0.id == id } }) == true
                    }) {
                        return match
                    }
                    return store
                }()
                // The tab comes from the chat list; a new session may not be in it yet.
                if targetStore.chatList?.groups.contains(where: { $0.chats.contains { $0.id == id } }) != true {
                    await targetStore.loadChats()
                }
                guard store.pendingChat == id else { return }
                // Activity lists everything active; All lists non-Agent chats; otherwise go to the chat's own tab.
                let group = targetStore.chatList?.groups.first { $0.chats.contains { $0.id == id } }
                let isAgent = group?.kind == .agents
                    || group?.chats.first(where: { $0.id == id })?.agentID != nil
                    || targetStore.latestDesk?.agents?.contains(where: { $0.sessionID == id }) == true
                if tab == Page.activity.rawValue || ((!isAgent || (store.hosts?.paired.count ?? 0) > 1) && tab == Page.chats.rawValue && ((store.hosts?.paired.count ?? 0) > 1 || chatsScope == Page.all.rawValue)) { return }
                if isAgent {
                    showingDesk = false
                    tab = Self.agents
                } else {
                    let page = Page.home(for: group?.kind)
                    if page == .chats { chatsScope = Page.chats.rawValue }
                    tab = page.rawValue
                }
            }
        }
    }

    /// Pinned is now Activity. The older All tab is Chats showing All. Agents is Tab 1 and opens the Desk.
    private func settleTab() {
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "-mobileChatListPage"), idx + 1 < args.count, args[idx + 1] == Self.desk {
            tab = Self.agents
            deskFilter = .all
            showingDesk = true
            return
        }
        if tab == "pinned" { tab = Page.activity.rawValue }
        else if tab == "studios" { tab = Page.hubs.rawValue }
        else if tab == Page.all.rawValue { chatsScope = Page.all.rawValue; tab = Page.chats.rawValue }
        else if tab == Self.desk || tab == Self.legacyAssistants { tab = Self.agents }
        else if tab != Self.agents, Page(rawValue: tab) == nil { tab = Self.agents }
        // Agents is the primary Tab 1: land on it once after updating, then remember last tab.
        if !UserDefaults.standard.bool(forKey: "assistantsPrimaryIntroduced") {
            UserDefaults.standard.set(true, forKey: "assistantsPrimaryIntroduced")
            if !args.contains("-mobileChatListPage") {
                tab = Self.agents
                showingDesk = false
            }
        }
    }

    private var agentsTabBadge: Int {
        let stores = store.hosts?.paired ?? [store]
        let deskWaiting = stores.reduce(0) { total, mac in
            total + (mac.latestDesk.map(MobileDeskView.waiting) ?? 0)
        }
        let agentWaiting = waiting(on: .agents)
        return max(deskWaiting, agentWaiting)
    }

    private func waiting(on page: ChatListView.Page) -> Int {
        let stores: [MobileStore] = (page == .activity || page == .chats || page == .all || page == .agents || page == .projects)
            ? (store.hosts?.paired ?? [store])
            : [store]
        return stores.reduce(0) { total, mac in
            let counts = mac.waitingCounts
            switch page {
            case .activity: return total + counts.activity
            case .hubs: return total + counts.hubs
            case .chats: return total + counts.chats
            case .all: return total + counts.all
            case .projects: return total + counts.projects
            case .agents: return total + counts.agents
            }
        }
    }
}
