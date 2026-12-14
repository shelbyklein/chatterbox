import Foundation
import Darwin

func check(_ ok: @autoclosure () throws -> Bool, _ text: String) throws {
    guard try ok() else { throw RuntimeFailure(text) }
    print("PASS \(text)")
}

@MainActor func run() async throws {
    let root = RuntimePaths.data
    precondition(root.path.hasPrefix("/tmp/chatterbox-test-recovery."))
    UserDefaults.standard.setVolatileDomain(["companionEnabled":true, "keepMacAwake":false], forName: UserDefaults.argumentDomain)
    let url = root.appendingPathComponent("shared.txt")
    try Data("shared".utf8).write(to: url)
    let attachment = Attachment(name: "shared.txt", path: url.path, mediaType: "text/plain", kind: .text)
    var parent = ConversationRecord(model: "default", effort: "", personality: .neutral)
    parent.title = "Layout review"
    parent.items = [DisplayItem(kind: .user, text: "history", attachments: [attachment]),
                    DisplayItem(kind: .user, text: "later", queued: true, sendNext: true)]
    parent.autoResumeQueued = true
    parent.archivedAt = Date()
    var child = ConversationRecord(model: "default", effort: "", personality: .neutral)
    child.sidechatOf = parent.id
    child.items = [DisplayItem(kind: .user, text: "sidechat", attachments: [attachment])]
    let file = root.appendingPathComponent("Conversations/\(parent.id).json")
    do {
        let service = try ConversationRuntime(root: root)
        let s = try service.insert(parent)
        _ = try service.insert(child)
        service.updateDraft(s, text: "draft", attachments: [attachment])
        try service.flush()
        service.waitForSaves()
    }
    let deletion: Companion.DeletedThread
    do {
        let service = try ConversationRuntime(root: root)
        try check(service.session(parent.id)?.historyLoaded == false, "Cold thread starts unloaded")
        try service.remove(parent.id)
        let rows = try service.recentlyDeleted()
        try check(rows.count == 1 && rows[0].chatID == parent.id && rows[0].wasArchived, "One archived thread moved")
        deletion = rows[0]
        try check(service.session(parent.id) == nil && !FileManager.default.fileExists(atPath: file.path), "Gone from active storage")
        try check(service.session(child.id)?.record.sidechatOf == parent.id, "Child retains parent link")
        service.waitForSaves()
    }
    let service = try ConversationRuntime(root: root)
    let socket = RuntimeServer(runtime: service)
    try socket.start()
    defer { socket.stop() }
    let ui = RuntimeClient(socketName: "daemon.sock"), agent = RuntimeClient(socketName: "daemon.sock")
    ui.start(role: "ui")
    agent.start(role: "agent")
    defer { ui.stop(); agent.stop() }
    for _ in 0..<300 where !ui.connected || !agent.connected { try await Task.sleep(for: .milliseconds(20)) }
    let body: JSON = ["deletedID": .string(deletion.id.uuidString)]
    for operation in ["recentlyDeleted", "restoreDeleted", "purgeDeleted"] {
        do { _ = try await agent.request(operation, body: body) }
        catch { try check(error.localizedDescription.contains("permission_denied"), "Agent denied \(operation)"); continue }
        throw RuntimeFailure("Agent could access \(operation)")
    }
    let listed = try await ui.request("recentlyDeleted").decode([Companion.DeletedThread].self)
    try check(listed == [deletion], "Mac lists deletion after service restart")
    try Data("unrelated".utf8).write(to: file)
    do { try service.restoreDeleted(deletion.id) } catch {}
    try check(try Data(contentsOf: file) == Data("unrelated".utf8) && service.recentlyDeleted() == listed, "Restore never overwrites a file")
    try FileManager.default.removeItem(at: file)
    _ = try await ui.request("restoreDeleted", body: body)
    guard let restored = service.session(parent.id) else { throw RuntimeFailure("Restore missing") }
    try check(restored.record.archivedAt != nil && restored.items.first?.text == "history" && restored.items.first?.attachments == [attachment], "Restored archive, original UUID, history and attachment")
    try check(restored.draft == "draft" && restored.draftAttachments == [attachment], "Restored unsent draft")
    try check(!restored.isRunning && restored.items.last?.queued == true && restored.items.last?.sendNext != true && restored.record.autoResumeQueued != true, "Queue disarmed")
    let context = DaemonContext(service)
    let server = CompanionServer.shared
    server.model = context
    let paired = server.respond(to: HTTPRequest(method:"POST", path:"/v1/pair", query:[:], headers:[:],
        body:try Companion.encoder.encode(Companion.PairRequest(code:server.pairingCode,deviceName:"Recovery fixture"))))
    let token = try Companion.decoder.decode(Companion.PairResponse.self, from: paired.body).token
    func call(_ method: String, _ path: String, paired: Bool = true) -> HTTPResponse {
        server.respond(to: HTTPRequest(method: method, path: path, query: [:], headers: paired ? [Companion.tokenHeader.lowercased():token] : [:], body:Data()))
    }
    let folder = "/v1/recently-deleted"
    try check(call("GET",folder,paired:false).status == 401, "Unpaired access denied")
    try check(call("DELETE","/v1/chats/\(parent.id)").status == 200, "Paired deletion")
    try check(call("DELETE","\(folder)/\(deletion.id)").status != 200, "Stale permanent deletion refused")
    let second = try Companion.decoder.decode([Companion.DeletedThread].self, from:call("GET",folder).body)
    try check(second.count == 1 && second[0].id != deletion.id, "New deletion has its own ID")
    try check(call("POST","\(folder)/\(second[0].id)/restore").status == 200 && service.session(parent.id) != nil, "Paired restore")
    try service.remove(parent.id)
    let third = try service.recentlyDeleted()[0]
    try check(call("DELETE","\(folder)/\(third.id)").status == 200 && (try service.recentlyDeleted()).isEmpty, "Paired permanent deletion")
    try check(try Data(contentsOf:url) == Data("shared".utf8), "Shared attachment preserved")
    var main = ConversationRecord(model:"default", effort:"", personality:.neutral)
    main.projectNickname = "Chatterbox"
    _ = try service.insert(main)
    try check(call("DELETE","/v1/chats/\(main.id)").status == 403, "Main thread protected")
    try service.remove(child.id)
    let entry = try service.recentlyDeleted()[0]
    let trash = RecentlyDeletedStore(root:root)
    try check(try trash.list(now: entry.deletedAt.addingTimeInterval(30*86400-1)).count == 1, "Retained until day 30")
    try check(try trash.list(now: entry.deletedAt.addingTimeInterval(30*86400)).isEmpty && trash.list().isEmpty, "Expiry removes only the expired thread")
}

Task { @MainActor in
    do { try await run(); exit(0) }
    catch { print("FAIL \(error.localizedDescription)"); exit(1) }
}
RunLoop.main.run()
