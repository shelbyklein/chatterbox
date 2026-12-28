import Foundation
import Darwin

// A Space's main thread (plans/space-main-thread.md), as the background service runs it, with the
// pretend Claude and Codex: the mark, STATUS.md, instructions, Start Fresh and `tell --main`.
func check(_ ok: @autoclosure () throws -> Bool, _ text: String) throws {
    guard try ok() else { throw RuntimeFailure(text) }; print("PASS: \(text)")
}
@MainActor func wait(_ message: String, until predicate: () -> Bool) async throws {
    let until = Date().addingTimeInterval(15)
    while !predicate() { if Date() > until { throw RuntimeFailure("Timed out: \(message)") }; try await Task.sleep(for: .milliseconds(20)) }
}
func refused(_ body: () throws -> Void) -> String? {
    do { try body(); return nil } catch { return error.localizedDescription }
}
func git(_ arguments: String..., at folder: String) -> String {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = ["-C", folder, "-c", "user.name=t", "-c", "user.email=t@example.invalid"] + arguments
    process.standardOutput = pipe; process.standardError = pipe
    try? process.run(); process.waitUntilExit()
    return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
}

@MainActor func run() async throws {
    let root = RuntimePaths.data, fm = FileManager.default
    precondition(root.path.hasPrefix("/tmp/chatterbox-test-space-main."))
    let provider = ProcessInfo.processInfo.environment["FAKE_PROVIDER"]!
    AppPreferences.defaults.setVolatileDomain(["companionEnabled": true, "mobilePushEnabled": false, "codexFolder": root.path], forName: UserDefaults.argumentDomain)
    UserDefaults.standard.setVolatileDomain(["claudePath": provider, "codexPath": provider, "remoteControlClaudeChats": false,
                                             "companionEnabled": true, "mobilePushEnabled": false], forName: UserDefaults.argumentDomain)
    let runtime = try ConversationRuntime(root: root), model = DaemonContext(runtime), server = CompanionServer.shared
    await runtime.resume()
    server.model = model
    // As the service wires them (ChatterboxDaemon/main.swift).
    RuntimeHooks.firstMessage = { model.adoptPendingMain($0) }
    RuntimeHooks.agentTell = { try AgentStore.shared.prepareAgentDelegation(agentID: $0, to: $1) }
    RuntimeHooks.turnEnded = { session in
        session.automaticTurn = false
        if session.record.freshStart != nil { DispatchQueue.main.async { model.settleFresh(session) } }
    }

    // Two Hubs: PlayCase with three Spaces (one a repository), and another with a namesake.
    var playcase = Hub(name: "PlayCase"), other = Hub(name: "Archery")
    playcase.ensureFolderStructure(); other.ensureFolderStructure()
    let site = try playcase.createSpace(named: "Website"), ads = try playcase.createSpace(named: "Ads"), empty = try playcase.createSpace(named: "Empty")
    let otherSite = try other.createSpace(named: "Website")
    try runtime.updateHubs([playcase, other])
    let folder = site.normalizedTarget
    func thread(_ title: String, in spoke: HubSpoke = site, hub: Hub? = nil, _ edit: (inout ConversationRecord) -> Void = { _ in }) throws -> ChatSession {
        let hub = hub ?? (spoke.id == otherSite.id ? other : playcase)
        var r = ConversationRecord(model: "default", effort: "", personality: .neutral)
        r.title = title; r.activeBackend = .claude; r.claudeMode = "bypassPermissions"
        r.hubID = hub.id; r.hubFolder = hub.folder; r.studioWorkingFolder = spoke.normalizedTarget
        edit(&r)
        return try runtime.insert(r)
    }
    let marked = { (space: HubSpoke) in runtime.sessions.filter { $0.record.mainSince != nil && $0.record.studioWorkingFolder == space.normalizedTarget }.map(\.id) }

    // MARK: The mark
    let a = try thread("Site work"), b = try thread("Checkout bug"), ad = try thread("Ad copy", in: ads)
    try check(model.mainThread(of: folder) == nil && marked(site).isEmpty, "a Space starts without a main thread; none is chosen")
    try model.setMain(a, true)
    try check(model.mainThread(of: folder)?.id == a.id, "Make Main Thread marks it")
    try model.setMain(ad, true)
    try model.setMain(b, true)
    try check(marked(site) == [b.id] && model.mainThread(of: folder)?.id == b.id, "marking another takes the mark off the first")
    try check(b.record.mainSince! > ad.record.mainSince!.addingTimeInterval(-60) && marked(ads) == [ad.id], "each Space keeps its own")
    for (name, edit) in [
        ("a Sidechat", { $0.sidechatOf = a.id }), ("a work thread", { $0.workOf = a.id }), ("a sidequest", { $0.sidequestOf = a.id }),
        ("a worktree", { $0.worktreeOf = folder }), ("a routine's run", { $0.automationID = UUID() }), ("an Agent's chat", { $0.agentID = UUID() }),
        ("an archived thread", { $0.archivedAt = Date() }),
    ] as [(String, (inout ConversationRecord) -> Void)] {
        let odd = try thread("Odd", edit)
        try check(refused { try model.setMain(odd, true) } != nil && model.mainThread(of: folder)?.id == b.id, "\(name) can't be main")
        try runtime.remove(odd.id)
    }
    let loose = try runtime.insert(ConversationRecord(model: "default", effort: "", personality: .neutral))
    try check(refused { try model.setMain(loose, true) }?.contains("isn\u{2019}t in a Space") == true, "nor a thread outside a Space")
    try model.setMain(b, false)
    try check(marked(site).isEmpty, "Stop Being Main Thread leaves the Space without one")
    try model.setMain(a, true)
    a.setArchived(true)
    try check(marked(site).isEmpty, "archiving ends it")
    a.setArchived(false)
    try check(marked(site).isEmpty, "bringing it back doesn't undo that")
    try model.setMain(a, true); try model.setMain(ad, false)
    try runtime.flush()

    // Two Macs: the newest mark is the main one, and a mark made here is newer than the one there.
    func peer(_ since: Date?, in spoke: HubSpoke = site) throws {
        let place = ThreadPlace(chat: false, nested: false, hubID: playcase.id, folder: (spoke.normalizedTarget as NSString).abbreviatingWithTildeInPath, mainSince: since)
        let row: [String: Any] = ["computer": "MacBook", "title": "On the laptop", "place": try JSONSerialization.jsonObject(with: JSONEncoder().encode(place))]
        try JSONSerialization.data(withJSONObject: [row]).write(to: root.appendingPathComponent("OtherMacThreads.json"))
    }
    let later = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down) + 600)
    try peer(later)
    try check(SpaceMain.peerMain(of: folder, hubs: runtime.hubs)?.since == later, "the other Mac's main thread is known from its list")
    try model.setMain(b, true)
    try check(b.record.mainSince! > later && marked(site) == [b.id], "a mark made here is newer than the other Mac's")
    try fm.removeItem(at: root.appendingPathComponent("OtherMacThreads.json"))
    let place = model.threadPlaces()[b.id]
    try check(place?.mainSince == b.record.mainSince && model.threadPlaces()[a.id]?.mainSince == nil, "the other Mac is told which thread is main")
    let sent = try JSON.value(place).decode(ThreadPlace.self)
    try check(sent == place, "the date survives the trip")
    try check(try JSON.parse(Data(#"{"chat":false,"folder":"~/x"}"#.utf8)).decode(ThreadPlace.self).mainSince == nil, "an older Mac's places still load")

    // It's kept across a restart, and an older record has none.
    try runtime.flush(); runtime.waitForSaves()
    let disk = JSONDecoder(); disk.dateDecodingStrategy = .iso8601
    let savedRecord = try disk.decode(ConversationRecord.self, from: Data(contentsOf: root.appendingPathComponent("Conversations/\(b.id.uuidString).json")))
    try check(savedRecord.mainSince == b.record.mainSince, "the mark is saved with the thread, to the second")
    var fields = b.record.wireFields()
    for key in ["mainSince", "mainPending", "statusSeen", "freshStart", "continuedIn"] { fields[key] = nil }
    try check(try JSON.object(fields).decode(ConversationRecord.self).mainSince == nil, "a record from before loads without one")

    // MARK: STATUS.md
    let status = folder + "/STATUS.md"
    let made = try String(contentsOfFile: status, encoding: .utf8)
    try check(["# Status: Website", "## Now", "## Next", "## Waiting on", "## Decisions", "## Recent"].allSatisfy(made.contains), "a Space's first main thread makes its STATUS.md")
    try "Mine, kept\r\n  as is".write(toFile: status, atomically: true, encoding: .utf8)
    let before = try Data(contentsOf: URL(fileURLWithPath: status))
    try model.setMain(a, true); try model.setMain(b, true)
    try check(try Data(contentsOf: URL(fileURLWithPath: status)) == before, "an existing one isn't touched, byte for byte")
    // A repository's Space: never in its changes, .gitignore left alone; a worktree's too.
    let repo = ads.normalizedTarget
    _ = git("init", "-q", at: repo)
    try "node_modules\n".write(toFile: repo + "/.gitignore", atomically: true, encoding: .utf8)
    _ = git("add", "-A", ":!STATUS.md", at: repo); _ = git("commit", "-qm", "start", at: repo)
    try? fm.removeItem(atPath: repo + "/STATUS.md")
    try model.setMain(ad, true)
    try check(fm.fileExists(atPath: repo + "/STATUS.md") && git("status", "--porcelain", at: repo).isEmpty, "a repository's git status stays clean")
    try check(try String(contentsOfFile: repo + "/.gitignore", encoding: .utf8) == "node_modules\n", ".gitignore isn't touched")
    try model.setMain(ad, false); try model.setMain(ad, true)
    let exclude = try String(contentsOfFile: repo + "/.git/info/exclude", encoding: .utf8)
    try check(exclude.components(separatedBy: "/STATUS.md\n").count == 2, "it's listed once")
    let tree = root.appendingPathComponent("tree").path
    _ = git("worktree", "add", "-q", tree, at: repo)
    let inner = tree + "/docs"; try fm.createDirectory(atPath: inner, withIntermediateDirectories: true)
    SpaceStatus.ensure(in: inner, name: "Docs")
    try check(fm.fileExists(atPath: inner + "/STATUS.md") && git("status", "--porcelain", at: tree).isEmpty, "nor in a worktree's, or a folder inside a repository")

    // MARK: What each thread is told
    func note(_ s: ChatSession) -> String { Prompts.hubNote(Hubs.resolved(for: s)) }
    try check(note(b).contains("## Main thread of the Website Space") && note(b).contains(status), "the main thread is told to keep STATUS.md")
    try check(note(a).contains("## Space status: Website") && !note(a).contains("Main thread of"), "the Space's other threads are told where it is")
    let elsewhere = try thread("Elsewhere", in: otherSite)
    try check(!note(elsewhere).contains("STATUS.md"), "threads in a Space without a main thread are told nothing new")
    let side = try thread("Side") { $0.sidechatOf = a.id; $0.sidechatFolder = folder }
    try check(!note(side).contains("STATUS.md"), "nor a read-only Sidechat")
    let inputs = root.appendingPathComponent("claude-input.jsonl")
    func heard() -> [String] {
        ((try? String(contentsOf: inputs, encoding: .utf8)) ?? "").split(separator: "\n").compactMap { try? JSONDecoder().decode(String.self, from: Data($0.utf8)) }
    }
    func say(_ s: ChatSession, _ text: String) async throws -> String {
        let count = heard().count
        s.send(text)
        try await wait("reply to \(text)") { !s.isRunning && heard().count > count }
        return heard().last!
    }
    let heard1 = try await say(b, "First")
    try check(!heard1.contains("STATUS.md` changed"), "a first message carries no change note")
    let heard2 = try await say(b, "Second")
    try check(!heard2.contains("STATUS.md` changed"), "nor one with nothing changed")
    try "Changed elsewhere".write(toFile: status, atomically: true, encoding: .utf8)
    let quiet = b.items.count
    try await Task.sleep(for: .milliseconds(300))
    try check(b.items.count == quiet && !b.isRunning, "a change alone doesn't start a reply")
    let heard3 = try await say(b, "Third")
    try check(heard3.contains("STATUS.md` changed since your last reply"), "the next message says it changed")
    let heard4 = try await say(b, "Fourth")
    try check(!heard4.contains("STATUS.md` changed"), "once")
    _ = try await say(a, "I was here first")
    try model.setMain(a, true)
    let heard5 = try await say(a, "Now you")
    try check(heard5.contains("## Main thread of the Website Space"), "a thread made main mid-conversation is told with its next message")
    let heard6 = try await say(b, "And you")
    try check(heard6.contains("## Space status: Website"), "and the one it took over from is told it isn't any more")

    // MARK: An empty Space, and the phone
    let paired = server.respond(to: HTTPRequest(method: "POST", path: "/v1/pair", query: [:], headers: [:],
        body: try Companion.encoder.encode(Companion.PairRequest(code: server.pairingCode, deviceName: "Fixture"))))
    let token = try Companion.decoder.decode(Companion.PairResponse.self, from: paired.body).token
    func phone<T: Encodable>(_ method: String, _ path: String, _ body: T) throws -> HTTPResponse {
        server.respond(to: HTTPRequest(method: method, path: path, query: [:], headers: [Companion.tokenHeader.lowercased(): token], body: try Companion.encoder.encode(body)))
    }
    func space(_ spoke: HubSpoke) throws -> Companion.HubSpaceSummary {
        let reply = try phone("GET", "/v1/hubs", ["": ""])
        return try Companion.decoder.decode(Companion.HubList.self, from: reply.body).hubs.flatMap(\.spaces).first { $0.folder == spoke.normalizedTarget }!
    }
    try check(try space(site).mainID == a.id && space(site).suggestedMainID == nil && space(site).hasMainThreads == true, "the phone's Hubs name each Space's main thread")
    try model.setMain(a, false)
    try check(try space(site).mainID == nil && [a.id, b.id].contains(space(site).suggestedMainID!), "or suggest the most recent one, without choosing it")
    try check(try phone("POST", "/v1/chats/\(b.id)/main", Companion.MainThreadRequest(main: true)).status == 200 && marked(site) == [b.id], "the phone can make a thread main")
    let summary = CompanionMapper.summary(b)
    try check(summary.isSpaceMain && summary.canBeMain == true && !CompanionMapper.summary(a).isSpaceMain && CompanionMapper.summary(loose).canBeMain == nil, "each thread says whether it is, or could be")
    let odd = try phone("POST", "/v1/chats/\(loose.id)/main", Companion.MainThreadRequest(main: true))
    try check(odd.status == 409 && String(decoding: odd.body, as: UTF8.self).contains("Space"), "a thread that can't be gets a plain reason")
    let opened = try phone("POST", "/v1/chats", Companion.NewChatRequest(hub: playcase.id, spaceFolder: empty.normalizedTarget, main: true))
    let first = runtime.session(try Companion.decoder.decode(Companion.ChatDetail.self, from: opened.body).summary.id)!
    try check(first.record.mainSince == nil && !fm.fileExists(atPath: empty.normalizedTarget + "/STATUS.md"), "opening an empty Space marks nothing yet")
    try check(try space(empty).mainID == first.id, "going back to it opens the same new thread")
    try check((note(first)).contains("Main thread of the Empty Space"), "its agent knows from the start")
    _ = try await say(first, "Hello")
    try check(first.record.mainSince != nil && first.record.mainPending == nil && fm.fileExists(atPath: empty.normalizedTarget + "/STATUS.md"), "its first message makes it the main thread")
    let late = try thread("Late", in: empty) { $0.mainPending = true }
    _ = try await say(late, "Hello")
    try check(late.record.mainSince == nil && late.record.mainPending == nil && model.mainThread(of: empty.normalizedTarget)?.id == first.id, "one written in after another took the place doesn't take it back")

    // MARK: Start Fresh
    let main = b
    main.record.model = "opus"; main.record.effort = "high"; main.record.tags = ["x"]; main.record.brief = "The brief"
    try check(refused { try model.startFresh(a) }?.contains("Only a Space") == true, "only a main thread can be started fresh")
    main.send("hold"); try await wait("running") { main.isRunning }
    try check(refused { try model.startFresh(main) }?.contains("Wait for") == true, "not while it's replying")
    main.interrupt(); try await wait("stopped") { !main.isRunning }
    main.send("question"); try await wait("asks") { main.isWaitingOnYou }
    try check(refused { try model.startFresh(main) } != nil, "nor while it's waiting for an answer")
    main.interrupt(); try await wait("stopped again") { !main.isRunning }
    // A failed update changes nothing.
    try Data().write(to: root.appendingPathComponent("fresh-fails"))
    let count = runtime.sessions.count
    // The file's own time must be before the request for it to count as unsaved.
    try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-60)], ofItemAtPath: status)
    try model.startFresh(main)
    try check(main.record.freshStart != nil && main.record.freshStart?.failed == nil, "Start Fresh asks the thread to bring STATUS.md up to date first")
    try await wait("the failed update is noticed") { main.record.freshStart?.failed != nil }
    try check(runtime.sessions.count == count && main.record.archivedAt == nil && marked(site) == [main.id], "when that fails, nothing changes: same main thread, nothing archived")
    try check(CompanionMapper.summary(main).freshStart?.failed?.contains("STATUS.md") == true, "and it says why")
    model.cancelFresh(main)
    try check(main.record.freshStart == nil && marked(site) == [main.id], "it can be left as it was")
    // The real thing.
    try fm.removeItem(at: root.appendingPathComponent("fresh-fails"))
    AppPreferences.defaults.set([main.id.uuidString], forKey: "macPinnedThreads")
    runtime.updateDraft(main, text: "half a thought", attachments: [])
    try model.startFresh(main)
    try await wait("handed over") { main.record.archivedAt != nil }
    let new = runtime.session(main.record.continuedIn!)!
    try check(marked(site) == [new.id] && new.record.archivedAt == nil, "a new thread is the Space's one main thread and the old one is archived")
    try check(new.record.model == "opus" && new.record.effort == "high" && new.record.backend == .claude && new.record.tags == ["x"] && new.record.brief == "The brief"
              && new.record.claudeModeID == "bypassPermissions" && new.record.studioWorkingFolder == main.record.studioWorkingFolder && new.title == main.title,
              "on the same agent, model and settings")
    try check(new.record.claudeSessionID == nil && !new.items.contains { $0.kind == .user } && main.items.contains { $0.text == "First" }, "without the old conversation, which stays readable")
    try check(new.draft == "half a thought" && main.draft.isEmpty, "what was being typed goes along")
    try check(AppPreferences.defaults.stringArray(forKey: "macPinnedThreads") == [new.id.uuidString], "and so does its pin")
    let systems = root.appendingPathComponent("claude-system.jsonl")
    _ = try await say(new, "Where are we?")
    let system = ((try? String(contentsOf: systems, encoding: .utf8)) ?? "").split(separator: "\n").last.map(String.init) ?? ""
    try check(system.contains("Main thread of the Website Space") && system.contains("before your first answer here"), "its agent is told to read STATUS.md and CONTEXT.md before its first answer")
    // Anyway, with the file as it is, on Codex.
    new.setBackend(.codex)
    _ = try model.startFresh(new, anyway: true)
    let third = runtime.session(new.record.continuedIn!)!
    try check(marked(site) == [third.id] && third.record.backend == .codex && third.record.codex?.threadId == nil && new.record.archivedAt != nil, "\u{201C}Start anyway\u{201D} hands over at once, on the agent in use")
    let over = try phone("POST", "/v1/chats/\(third.id)/fresh", Companion.FreshStartRequest())
    try check(over.status == 409 || third.record.freshStart != nil || third.isRunning, "the phone can start fresh too")
    try await wait("settled") { third.record.freshStart == nil || third.record.freshStart?.failed != nil || third.record.archivedAt != nil }
    new.setArchived(false)
    try check(new.record.mainSince == nil, "an old one brought back is an ordinary thread")

    // MARK: tell --main
    let sender = try thread("Sender", in: ads)
    let target = model.mainThread(of: folder)!
    try await wait("target idle") { !target.isRunning }
    _ = try await say(sender, "Start")
    let received = { (s: ChatSession) in s.items.filter { $0.kind == .user && $0.text.contains("<session_message") }.count }
    let ambiguous = refused { _ = try model.tellMain("website", "News", from: sender) }
    try check(ambiguous?.contains("PlayCase/Website") == true && ambiguous?.contains("Archery/Website") == true && received(target) == 0, "a name two Spaces share is refused, and nothing is sent")
    try check(refused { _ = try model.tellMain("Nowhere", "News", from: sender) }?.contains("No Space called") == true, "an unknown name is refused")
    try check(refused { _ = try model.tellMain("Archery/Website", "News", from: sender) }?.contains("has no main thread") == true, "a Space without a main thread is refused")
    try check(try model.tellMain("PlayCase/website", "The proof is approved.", from: sender).id == target.id && received(target) == 1, "Hub/Space reaches its main thread")
    try check(refused { _ = try model.tellMain(folder, "More", from: sender) }?.contains("already sent") == true && received(target) == 1, "a second one the same turn is refused")
    try await wait("target settles") { !target.isRunning }
    _ = try await say(sender, "Next turn")
    try check((try? model.tellMain(folder, "More", from: sender)) != nil && received(target) == 2, "the next turn may send again, by folder")
    try await wait("target settles again") { !target.isRunning }
    _ = try await say(sender, "Third turn")
    try peer(target.record.mainSince!.addingTimeInterval(60))
    try check(refused { _ = try model.tellMain("PlayCase/Website", "News", from: sender) }?.contains("is on the MacBook") == true && received(target) == 2, "a main thread on the other Mac is refused, saying so")
    try fm.removeItem(at: root.appendingPathComponent("OtherMacThreads.json"))
    // An Agent reaches only its own Hubs' Spaces.
    let agent = try AgentStore.shared.createAgent(.init(name: "Archie", scopes: [.init(kind: "hub", scopeID: other.id.uuidString, label: other.name)], backend: "claude"))
    let archie = runtime.session(agent.sessionID)!
    _ = try await say(archie, "Check")
    let outside = refused { _ = try model.tellMain("Ads", "News", from: archie) }
    try check(outside?.contains("in your Hubs") == true && outside?.contains("PlayCase") != true, "an Agent can't reach a Space outside its Hubs, or learn of it")
    try model.setMain(elsewhere, true)
    try check(try model.tellMain("Website", "Rings are here.", from: archie).id == elsewhere.id && received(elsewhere) == 1, "in its own Hub a shared name is clear, and reaches the main thread")
    try await wait("all idle") { !runtime.sessions.contains(where: \.isRunning) }

    for s in runtime.sessions { s.shutdown() }
    try runtime.flush()
    print("PASS: space main threads")
}
Task { @MainActor in do { try await run(); exit(0) } catch { print("FAIL: \(error.localizedDescription)"); exit(1) } }
RunLoop.main.run()
