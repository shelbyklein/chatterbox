import Foundation
import Darwin

func check(_ condition: @autoclosure () throws -> Bool, _ text: String) throws {
    guard try condition() else { throw RuntimeFailure(text) }
    print("PASS \(text)")
}

@MainActor func run() async throws {
    let root = RuntimePaths.data
    precondition(root.path.hasPrefix("/tmp/chatterbox-test-tab-library."))
    AppPreferences.defaults.setVolatileDomain(["companionEnabled":true, "keepMacAwake":false, "mobilePushEnabled":false], forName: UserDefaults.argumentDomain)
    let browser = root.appendingPathComponent("AgentBrowser")
    let service = BrowserHousekeeping.shared
    let runtime = try ConversationRuntime(root: root)
    let socket = RuntimeServer(runtime: runtime)
    try socket.start()
    defer { socket.stop() }
    let ui = RuntimeClient(socketName: "daemon.sock")
    let agent = RuntimeClient(socketName: "daemon.sock")
    ui.start(role: "ui")
    agent.start(role: "agent")
    defer { ui.stop(); agent.stop() }
    for _ in 0..<300 where !ui.connected || !agent.connected { try await Task.sleep(for: .milliseconds(20)) }
    try check(ui.connected && agent.connected, "Mac and agent connected to test service")
    func perform(_ request: BrowserLibrary.Request) async throws -> BrowserLibrary {
        try await ui.request("browserLibrary", body: .value(request)).decode(BrowserLibrary.self)
    }
    do {
        _ = try await agent.request("browserLibrary", body: .value(BrowserLibrary.Request(action: .list)))
        throw RuntimeFailure("An agent could manage other sessions' tabs")
    } catch { try check(error.localizedDescription.contains("permission_denied"), "Only trusted UI can access the library") }
    let context = DaemonContext(runtime)
    let server = CompanionServer.shared
    server.model = context
    let paired = server.respond(to: HTTPRequest(method:"POST", path:"/v1/pair", query:[:], headers:[:],
        body:try Companion.encoder.encode(Companion.PairRequest(code:server.pairingCode,deviceName:"Tab test"))))
    try check(paired.status == 200, "Paired with isolated service")
    let token = try Companion.decoder.decode(Companion.PairResponse.self, from: paired.body).token
    func mobile(_ request: BrowserLibrary.Request, authorized: Bool = true) async throws -> HTTPResponse {
        await server.respondAsync(to: HTTPRequest(method:"POST", path:"/v1/browser/library", query:[:],
            headers: authorized ? [Companion.tokenHeader.lowercased():token] : [:], body: try Companion.encoder.encode(request)))
    }
    let denied = try await mobile(.init(action: .list), authorized:false)
    try check(denied.status == 401, "Unpaired devices denied")
    let fresh = try await perform(.init(action: .list))
    let notes = fresh.rows.filter { $0.matches("design notes.html") }
    try check(notes.count == 2 && notes.allSatisfy { $0.protectedBy != nil }, "Real Chrome, search and active CLI use")
    try check(!fresh.options.automatic && fresh.options.idleDays == 3 && fresh.options.savedDays == 30 && fresh.options.recoveryDays == 7, "Opt-in defaults")
    try FileManager.default.removeItem(at: browser.appendingPathComponent("tab-use"))
    let first = notes[0].id
    let result = try await mobile(.init(action:.pin,id:first))
    try check(result.status == 200, "Paired pin request")
    let list = try await perform(.init(action:.list))
    try check(list.rows.first(where: { $0.id == first })?.pinned == true, "Mac sees mobile pin")
    let extra = notes[1].id
    try check(list.rows.first(where: { $0.id == extra })?.reasons.contains("Duplicate") == true, "Duplicate keeps pinned copy")
    let reviewed = list.rows.filter { $0.id == extra || $0.title == "Draft" }
    let changed = try await perform(.init(action:.cleanup, targets:reviewed, current:extra))
    try check(changed.rows.contains(where: { $0.id == extra }), "Rechecked newly selected tab")
    let safe = try await perform(.init(action:.list))
    let cleaned = try await perform(.init(action:.cleanup, targets:safe.rows))
    try check(cleaned.rows.contains { $0.title == "Draft" && $0.protectedBy != nil }, "Unsaved form protected")
    try check(cleaned.rows.contains { $0.id == first } && !cleaned.rows.contains { $0.id == extra }, "Closed only unprotected duplicate")
    guard let link = cleaned.recentlyClosed.first(where: { $0.url.hasSuffix("notes.html") }) else { throw RuntimeFailure("No closed link") }
    let recovery = try await perform(.init(action:.recover, id:link.id))
    try check(recovery.opened != nil && !recovery.recentlyClosed.contains(where: { $0.id == link.id }), "Reopens saved URL in Chrome")
    let reopened = try await perform(.init(action:.list))
    try check(reopened.rows.contains { $0.id == recovery.opened && $0.url == link.url }, "Verified actual recovered address")
    var options = reopened.options
    options.automatic = true
    let now = Date().timeIntervalSince1970
    var stale = BrowserLibrary.Row(id:"test", title:"Test", url:"https://example.test", lastUsed:now-3*86400)
    try check(service.shouldClose(stale, options:options, now:now), "Three-day idle limit")
    stale.pinned = true
    try check(!service.shouldClose(stale, options:options, now:now), "Auto-cleanup keeps pins")
    stale.pinned = false
    stale.protectedBy = "Agent working"
    try check(!service.shouldClose(stale, options:options, now:now), "Auto-cleanup keeps active agents")
    stale.protectedBy = nil
    stale.lastUsed = now
    stale.reasons = ["Archived thread"]
    try check(service.shouldClose(stale, options:options, now:now), "Archive policy")
    stale.saved = []
    stale.lastUsed = now-29*86400
    try check(!service.shouldClose(stale, options:options, now:now), "Group protected before expiry")
    try check(service.shouldClose(stale, options:options, now:now+86400), "Thirty-day group expiry")
    // Exercise the background policy on real pages with a synthetic three-day clock.
    let historyURL = browser.appendingPathComponent("tab-library.json")
    var idle = try JSONDecoder().decode(BrowserHousekeeping.History.self, from: Data(contentsOf:historyURL))
    idle.options = options
    for key in idle.visits.keys { idle.visits[key]?.time = now - 4*86400 }
    try JSONEncoder().encode(idle).write(to: historyURL, options:.atomic)
    let swept = try await service.perform(.init(action:.list), automatic:true) { runtime.sessions }
    try check(swept.rows.contains { $0.id == first } && swept.rows.contains { $0.title == "Draft" } &&
              !swept.rows.contains { $0.id == recovery.opened }, "Live scheduled sweep keeps pins and unsaved forms")
    var running = ConversationRecord(model:"default", effort:"", personality:.neutral)
    running.title = "Working"
    let owner = ChatSession(record:running)
    owner.isRunning = true
    let group = Companion.BrowserTabGroup(id:"g", name:"Working", color:"blue", sessionID:owner.id.uuidString, tabIDs:["in-use"])
    let tab = DaemonBrowserBridge.RawTab(id:"in-use", title:"Test", url:"https://example.test", type:"page", webSocketDebuggerUrl:nil)
    let working = service.inventory([tab], stored:[group], sessions:[owner], current:nil, history:&idle, now:now)
    try check(working.first?.protectedBy == "Agent working", "Running thread owns its tab")
    owner.isRunning = false
    let missing = service.inventory([tab], stored:[group], sessions:[], current:nil, history:&idle, now:now)
    try check(missing.first?.reasons.contains("Missing thread") == true, "Deleted thread cleanup suggestion")
    var history = try JSONDecoder().decode(BrowserHousekeeping.History.self, from: Data(contentsOf:historyURL))
    var expired = link
    expired.lastUsed = now - 8*86400
    history.closed = [expired]
    try JSONEncoder().encode(history).write(to: historyURL, options:.atomic)
    let afterExpiry = try await perform(.init(action:.list))
    try check(afterExpiry.recentlyClosed.isEmpty, "Closed links expire after the recovery window")
    options.recoveryDays = 0
    _ = try await perform(.init(action:.configure, options:options))
    let settings = try await perform(.init(action:.list))
    try check(settings.options == options && settings.recentlyClosed.isEmpty, "Settings persist, disabling recovery clears history")
}
Task { @MainActor in
    do { try await run(); exit(0) }
    catch { print("FAIL \(error)"); exit(1) }
}
RunLoop.main.run()
