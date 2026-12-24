import Foundation
import Darwin

// Read-state sync between mobile, service, and desktop:
// - POST /v1/chats/<id>/seen (and DaemonContext.markChatSeen) records seenByChat, emits a
//   "chat.seen" event for the Mac app, returns seenAt in GET /v1/chats, and persists across restart.
// - GET /v1/chats/<id> (used by prefetch) must NOT mark a chat seen.
// - Marking an unloaded chat seen must NOT load its history.
func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    guard condition() else { throw RuntimeFailure(message) }
    print("PASS \(message)")
}

@MainActor func test() async throws {
    let runtime1 = try ConversationRuntime(root: RuntimePaths.data)
    let a = try runtime1.insert(ConversationRecord(model: "default", effort: "", personality: .neutral))
    let b = try runtime1.insert(ConversationRecord(model: "default", effort: "", personality: .neutral))
    let aID = a.id, bID = b.id
    for s in runtime1.sessions { s.shutdown() }
    try runtime1.flush()
    runtime1.waitForSaves()
    // Release runtime1 ownership lock by exiting scope via helper or testing in same runtime + second runtime.
    let _ = (aID, bID)
}

@MainActor func runSuite() async throws {
    let aID: UUID
    let bID: UUID
    do {
        let runtime = try ConversationRuntime(root: RuntimePaths.data)
        var recA = ConversationRecord(model: "default", effort: "", personality: .neutral)
        recA.items.append(DisplayItem(kind: .user, text: "hello"))
        recA.items.append(DisplayItem(kind: .assistant, text: "world", phase: .final))
        let a = try runtime.insert(recA)
        let b = try runtime.insert(ConversationRecord(model: "default", effort: "", personality: .neutral))
        aID = a.id; bID = b.id
        for s in runtime.sessions { s.shutdown() }
        try runtime.flush()
        runtime.waitForSaves()
    }

    // Reopen from ConversationIndex so sessions start unloaded.
    let runtime = try ConversationRuntime(root: RuntimePaths.data)
    var events: [RuntimeEvent] = []
    runtime.onEvent = { events.append($0) }
    let context = DaemonContext(runtime)

    try check(runtime.loadedHistoryCount == 0, "reopened chats start unloaded")
    try check(CompanionMapper.chatList(context).seenAt == nil, "seenAt starts empty before any chat is viewed")

    // The paired list follows a preference written by a separate process, even if
    // no message or revision changed. Only touch this test's disposable domain.
    let suite = ProcessInfo.processInfo.environment["CHATTERBOX_PREFERENCES_SUITE"]!
    precondition(suite.hasPrefix("chatterbox.seen-sync."))
    let key = MacToolbarView.preferenceKey
    func writeIcon(_ symbol: String?) throws {
        let writer = Process()
        writer.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        writer.arguments = symbol.map { ["write",suite,key,"-dict","hubs",$0] } ?? ["delete",suite,key]
        try writer.run()
        writer.waitUntilExit()
        try check(writer.terminationStatus == 0, "fixture updated Mac view icons")
    }
    try writeIcon("square.grid.2x2")
    try check(CompanionMapper.chatList(context).viewIcons == ["hubs":"square.grid.2x2"], "service reads new Hubs choice from another process")
    try writeIcon(nil)
    try check(CompanionMapper.chatList(context).viewIcons == [:], "service follows Reset Icons")

    let original = MacModelColors.update()!
    try check(original.choices.isEmpty, "untouched defaults are not edits")
    let local = MacModelColors.update(edits: ["claude":"pink","gemini":"purple"])!
    var phone = Companion.ModelColors()
    phone.edit(["bedrock":"#10A37F", "claude":"blue"], at: 1)
    let merged = MacModelColors.update(merging: phone)!
    try check(merged.value("claude") == "pink" && merged.value("gemini") == "purple"
              && merged.value("bedrock") == "#10A37F", "independent phone and Mac model colors merge")
    let reset = MacModelColors.update(edits: Companion.ModelColors.builtIn)!
    try check(reset.value("claude") == "#D97757" && reset.merging(local) == reset,
              "reset wins over stale palette")
    try check(MacModelColors.update() == reset, "palette survives a new read")

    // Viewing chat A on mobile (POST /v1/chats/<id>/seen -> markChatSeen):
    context.markChatSeen(aID)
    let seenEvent = events.last
    try check(seenEvent?.kind == "chat.seen" && seenEvent?.payload?["chatID"]?.string == aID.uuidString,
              "markChatSeen emits chat.seen event with chatID for desktop")
    try check(runtime.loadedHistoryCount == 0, "marking an unloaded chat seen does not load its history")
    let listAfter = CompanionMapper.chatList(context)
    try check(listAfter.seenAt?[aID.uuidString] != nil && listAfter.seenAt?[bID.uuidString] == nil,
              "CompanionMapper.chatList includes seenAt for viewed chat only")

    // What the phone reads from that list: every field the Mac fills in, read marks included.
    // ChatList has a hand-written decoder, so a field added without a line there is lost.
    var sent = listAfter
    sent.pins = [.init(id: UUID(), title: "Site", kind: "website", target: "https://example.com")]
    sent.activity = [.init(id: UUID(), chatID: aID, title: "A", backend: "claude", endedAt: Date())]
    sent.viewIcons = ["activity": "bolt"]
    sent.modelColors = Companion.ModelColors()
    sent.version = "2026.12.23.1"; sent.windowVersion = "2026.12.23.1"
    sent.directoryExtras = nil // sent, but the phone doesn't list these yet
    let wire = try Companion.encoder.encode(sent)
    let received = try Companion.makeDecoder().decode(Companion.ChatList.self, from: wire)
    try check(received.seenAt?[aID.uuidString] != nil, "the phone reads which chats were seen")
    func fields(_ data: Data) throws -> Set<String> { Set((try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]).keys) }
    let lost = try fields(wire).subtracting(fields(Companion.encoder.encode(received)))
    try check(lost.isEmpty, "the phone keeps every chat list field; lost: \(lost.sorted())")

    // Wait for debounced state persist and verify persistence across restart.
    try await Task.sleep(for: .milliseconds(700))
    for s in runtime.sessions { s.shutdown() }
    runtime.waitForSaves()

    // Ensure seenByChat persisted into runtime-state.json.
    let stateData = try Data(contentsOf: RuntimePaths.data.appendingPathComponent("runtime-state.json"))
    let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
    let savedState = try dec.decode(RuntimeState.self, from: stateData)
    try check(savedState.seenByChat?[aID.uuidString] != nil, "seenByChat survives in runtime-state.json")

    print("PASS seen sync")
}

Task { @MainActor in
    do { try await runSuite(); exit(0) }
    catch { print("FAIL \(error.localizedDescription)"); exit(1) }
}
RunLoop.main.run()
