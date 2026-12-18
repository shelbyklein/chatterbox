import Foundation
import Darwin
// The Desk, as the service runs it (plans/front-desk.md): proposals for Studios and projects,
// places, ignore, desk.json across a reload, Needs you and Working from sessions (named as the
// session lists name them), silence (kept, pruned, shown again when something new waits), the
// phone's routes with a paired token, the service socket's "desk" operation and desk.changed, Claude's
// propose_work, and starting a request in a Studio, as a project's work thread, or loose. The board
// (plans/desk-board.md): Review (silenced until something new), Mark complete
// into Done, Reopen, older bodies. Tasks (plans/work-threads.md): a request stays a task once
// started, linked to its thread; Working and Ready show only threads with a task, Needs you every
// thread; link, unlink and Make this a task (one task per thread); a thread archived elsewhere
// completes its task, a deleted one sends it back to To do; desk.json from before tasks. No
// agent ever starts: the first message goes to a stand-in, and the agents' paths lead nowhere.
func check(_ ok: @autoclosure () throws -> Bool, _ text: String) throws {
    guard try ok() else { throw RuntimeFailure(text) }; print("PASS: \(text)")
}
@MainActor func wait(_ what: String, seconds: Double = 8, until done: () -> Bool) async throws {
    let until = Date().addingTimeInterval(seconds)
    while !done() { if Date() > until { throw RuntimeFailure("Timed out: \(what)") }; try await Task.sleep(for: .milliseconds(20)) }
}
@MainActor final class DeskSuite {
    let root: URL
    let runtime: ConversationRuntime
    let model: DaemonContext
    let server: CompanionServer
    let desk: DeskStore
    var sent: [(chat: UUID, text: String)] = []
    var sentOn: [String] = []
    var announced: [Companion.Desk] = []
    var quickScores: [String: Companion.DeskConfidence] = [:]
    var archery: Studio!
    var playcase: Studio!
    var old: Studio!
    var dogearRecord: ConversationRecord!
    var dogear: ChatSession!
    let goalTitle = "PlayCase Holiday 2026 Facebook ads"
    var token: String = ""
    var auth: [String: String] = [:]
    var retried: Companion.DeskRequest!
    var unrelated: Companion.DeskRequest!
    var plan: ChatSession!
    var busy: ChatSession!
    var socketTodo: Companion.DeskRequest!
    var wrapUpLater: ChatSession!
    var socket: RuntimeServer!
    var ui: RuntimeClient!
    var agent: RuntimeClient!
    var changes: [Companion.Desk] = []

    init() throws {
        root = RuntimePaths.data
        precondition(root.path.hasPrefix("/tmp/chatterbox-test-desk."))
        let nowhere = root.appendingPathComponent("no-agent").path
        AppPreferences.defaults.setVolatileDomain(["companionEnabled": true, "mobilePushEnabled": false, "keepMacAwake": false,
                                                   "claudePath": nowhere, "codexPath": nowhere, "codexFolder": root.path,
                                                   "easyCLIProxyEnabled": false, "remoteControlClaudeChats": false,
                                                   // The phone's settings list the PC's models: not from the real PC.
                                                   "pcSSHHost": "chatterbox-test-no-pc.invalid"],
                                                  forName: UserDefaults.argumentDomain)
        runtime = try ConversationRuntime(root: root)
        model = DaemonContext(runtime)
        server = CompanionServer.shared
        server.model = model
        desk = DeskStore.shared
        RuntimeHooks.sourceCheckComplete = { DeskStore.shared.sourceCheckResult($0)?.complete == true }
        desk.sendFirstMessage = { [weak self] session, text in
            guard let self else { return }
            self.sent.append((session.id, text))
            self.sentOn.append("\(session.record.backend.rawValue) \(session.record.backend == .codex ? session.record.codex?.model ?? "" : session.record.model) \(session.record.backend == .codex ? session.record.codex?.effort ?? "" : session.record.effort)")
            _ = session.appendItem(DisplayItem(kind: .user, text: text))
        }
        desk.onChange = { [weak self] in self?.announced.append($0) }
        desk.scoreTask = { [weak self] request, _ in self?.quickScores[request.text] }
        desk.autoStartOverride = false

        // Places: two Studios (and an archived one), a project with a brief, its Sidechat.
        var archery = Studio(name: "USA Archery", folder: try folder("USA Archery"))
        archery.instructions = "Website, print and marketing for USA Archery: banners, flyers, guides and the homepage."
        var playcase = Studio(name: "PlayCase Arcade", folder: try folder("PlayCase Arcade"))
        playcase.instructions = "The PlayCase Arcade iOS games, levels, App Store builds and TestFlight."
        var old = Studio(name: "Old Studio", folder: try folder("Old Studio")); old.archivedAt = Date()
        try runtime.updateStudios([archery, playcase, old])
        self.archery = archery
        self.playcase = playcase
        self.old = old
        var dogearRec = record("Dogear", items: [DisplayItem(kind: .user, text: "Ship it"), DisplayItem(kind: .assistant, text: "Shipped.", phase: .final)])
        dogearRec.projectFolder = try folder("Dogear"); dogearRec.projectNickname = "Dogear"
        dogearRec.brief = "A reading app for iPhone: highlights, bookmarks and the book import."
        self.dogearRecord = dogearRec
        self.dogear = try runtime.insert(dogearRec)
        _ = try model.newSidechat(of: dogear)

        let paired = request("POST", "/v1/pair", try Companion.encoder.encode(Companion.PairRequest(code: server.pairingCode, deviceName: "Desk fixture")), [:])
        try check(paired.status == 200, "a phone pairs")
        token = try Companion.decoder.decode(Companion.PairResponse.self, from: paired.body).token
        auth = [Companion.tokenHeader.lowercased(): token]
    }

    func folder(_ name: String) throws -> String {
        let url = root.appendingPathComponent(name); try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true); return url.path
    }
    func record(_ title: String, studio: Studio? = nil, items: [DisplayItem] = []) -> ConversationRecord {
        var r = ConversationRecord(model: "opus", effort: "medium", personality: .pragmatic)
        r.title = title; r.studioID = studio?.id; r.studioFolder = studio?.folder; r.items = items
        return r
    }
    func reply(_ text: String, daysAgo: Double = 0) -> [DisplayItem] {
        [DisplayItem(kind: .user, text: "Go"), DisplayItem(kind: .assistant, timestamp: Date().addingTimeInterval(-daysAgo * 86_400), text: text, phase: .final)]
    }
    func request(_ method: String, _ path: String, _ body: Data = Data(), _ headers: [String: String], query: [String: String] = [:]) -> HTTPResponse {
        server.respond(to: HTTPRequest(method: method, path: path, query: query, headers: headers, body: body))
    }
    func call(_ method: String, _ path: String, _ body: Data = Data(), query: [String: String] = [:]) -> HTTPResponse { request(method, path, body, auth, query: query) }
    func encode<T: Encodable>(_ value: T) throws -> Data {
        let e = JSONEncoder(); e.outputFormatting = .sortedKeys; e.dateEncodingStrategy = .iso8601; return try e.encode(value)
    }
    func deskOf(_ response: HTTPResponse) throws -> Companion.Desk { try Companion.decoder.decode(Companion.Desk.self, from: response.body) }
    func add(_ text: String, place: String? = nil, note: String? = nil) throws -> HTTPResponse {
        call("POST", "/v1/desk", try encode(Companion.DeskAddRequest(text: text, place: place, note: note)))
    }
    func makeTask(_ chat: ChatSession, _ text: String? = nil) throws -> Companion.Desk {
        let response = call("POST", "/v1/desk/task", try encode(Companion.DeskTaskRequest(chatID: chat.id, text: text)))
        try check(response.status == 200, "make a task answers with the Desk")
        return try deskOf(response)
    }
    func newChat(_ request: Companion.NewChatRequest) throws -> ChatSession {
        let response = call("POST", "/v1/chats", try encode(request))
        try check(response.status == 200, "a new chat answers with its detail")
        let detail = try Companion.decoder.decode(Companion.ChatDetail.self, from: response.body)
        return runtime.session(detail.summary.id)!
    }
    func runDeskCLI(_ args: [String], chat: UUID? = nil) async throws -> (Int32, String, String) {
        let cli = Process(), out = Pipe(), err = Pipe()
        cli.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        cli.arguments = ["-I", FileManager.default.currentDirectoryPath + "/bin/desk"] + args
        cli.environment = ProcessInfo.processInfo.environment.merging(["CHATTERBOX_DATA_DIR": root.path]) { _, new in new }
        if let chat { cli.environment?["CHATTERBOX_CHAT_ID"] = chat.uuidString }
        else { cli.environment?.removeValue(forKey: "CHATTERBOX_CHAT_ID") }
        if let chat, let session = runtime.session(chat), let owner = session.record.agentID {
            cli.environment?["CHATTERBOX_AGENT_ID"] = owner.uuidString
            cli.environment?["CHATTERBOX_AVATAR_KEY"] = session.avatarKey
        }
        cli.standardOutput = out; cli.standardError = err
        try cli.run(); try await wait("desk CLI") { !cli.isRunning }
        return (cli.terminationStatus,
                String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
                String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
    }

    func runAll() async throws {
        try runRateLimitRetry()
        try await runProposalsAndBoard()
        try await runSocketAndSources()
        defer { socket.stop(); ui.stop(); agent.stop() }
        try await runConfidenceAndSocketTasks()
        try await runHoldAndSourceIngest()
        try await runCLITrackAndGoals()
        try await runAgentsAndDone()
        try check(runtime.sessions.allSatisfy { $0.claudeProcess == nil } && !CodexAppServer.shared.isRunning, "still no agent started")
        runtime.waitForSaves()
    }

    func runRateLimitRetry() throws {

    let retryFile = root.appendingPathComponent("retry-attachment.txt")
    try Data("Original attachment".utf8).write(to: retryFile)
    let retryAttachment = Attachment(name: "Notes.txt", path: retryFile.path, mediaType: "text/plain", kind: .text)
    let failedRequest = DisplayItem(kind: .user, text: "Should we roll Arcade into Button Test?", attachments: [retryAttachment], agent: .claude)
    let failure = DisplayItem(kind: .notice, text: "Claude Code reported a problem: API Error: Request rejected (429) · All credentials are cooling down (rate_limit_error)")
    let limitedSession = try runtime.insert(record("Rate-limit fixture", items: [failedRequest, failure]))
    var retryCommands: [(String, JSON)] = []
    limitedSession.remoteCommand = { method, body in
        retryCommands.append((method, body))
        if method == "settings", let backend = body["backend"]?.string.flatMap(Backend.init(rawValue:)) {
            limitedSession.record.activeBackend = backend
        }
    }
    let offer = Companion.RateLimitRetry(requestID: failedRequest.id, backend: "codex")
    let retryPath = "/v1/chats/\(limitedSession.id)/retry-rate-limit"
    let retryDetail = try Companion.decoder.decode(Companion.ChatDetail.self, from: call("GET", "/v1/chats/\(limitedSession.id)").body)
    try check(retryDetail.rateLimitRetry == offer, "Claude's terminal rate limit offers Codex with the original request ID")
    try check(request("POST", retryPath, try encode(offer), [:]).status == 401, "retry requires pairing")
    try check(call("POST", retryPath, Data("{}".utf8)).status == 400, "malformed retry is rejected")
    try check(call("POST", retryPath, try encode(Companion.RateLimitRetry(requestID: failedRequest.id, backend: "claude"))).status == 409
        && retryCommands.isEmpty, "a retry cannot pick the blocked provider")
    limitedSession.isRunning = true
    try check(limitedSession.rateLimitedRequest == nil && call("POST", retryPath, try encode(offer)).status == 409, "a running turn cannot be retried or interrupted")
    limitedSession.isRunning = false
    limitedSession.record.openModel = "fixture-open-model"
    try check(limitedSession.rateLimitedRequest == nil, "open-model failures do not offer a provider switch")
    limitedSession.record.openModel = nil
    limitedSession.record.items[1].text = "Claude Code reported a problem: authentication failed (401)"
    try check(limitedSession.rateLimitedRequest == nil, "authentication failures do not claim a rate limit")
    limitedSession.record.items[1] = DisplayItem(kind: .assistant, text: "Here is an example of a rate_limit_error (429).", phase: .final)
    try check(limitedSession.rateLimitedRequest == nil, "ordinary reply text cannot trigger a retry offer")
    limitedSession.record.items[1] = failure
    limitedSession.record.items.append(DisplayItem(kind: .user, text: "A newer request"))
    try check(call("POST", retryPath, try encode(offer)).status == 409 && retryCommands.isEmpty, "a stale button never retries an older request")
    limitedSession.record.items = [failedRequest, failure]
    try FileManager.default.removeItem(at: retryFile)
    try check(call("POST", retryPath, try encode(offer)).status == 409 && retryCommands.isEmpty, "missing original attachments fail before changing provider")
    try Data("Original attachment".utf8).write(to: retryFile)
    let retryResponse = call("POST", retryPath, try encode(offer))
    try check(retryResponse.status == 200 && retryCommands.map(\.0) == ["settings", "send"], "retry switches provider before resending in one request")
    try check(retryCommands[0].1["backend"]?.string == "codex"
        && retryCommands[1].1["text"]?.string == failedRequest.text, "retry uses Codex and the exact original prompt")
    let retriedAttachments = try JSONDecoder().decode([Attachment].self, from: JSONEncoder().encode(retryCommands[1].1["attachments"]!))
    try check(retriedAttachments == [retryAttachment] && limitedSession.record.items.last?.attachments == [retryAttachment], "retry retains the original attachment without a new upload")
    try check(call("POST", retryPath, try encode(offer)).status == 409 && retryCommands.count == 2, "repeated stale retry cannot send twice")
    limitedSession.record.items = [DisplayItem(kind: .user, text: "Codex request"), DisplayItem(kind: .notice, text: "Codex hit an error: You have hit your ChatGPT usage limit.")]
    let codexRequest = limitedSession.record.items[0]
    try check(limitedSession.rateLimitedRequest?.id == codexRequest.id, "Codex usage limits also expose the failed request")
    let reverse = Companion.RateLimitRetry(requestID: codexRequest.id, backend: "claude")
    try check(call("POST", retryPath, try encode(reverse)).status == 200 && retryCommands[2].1["backend"]?.string == "claude", "Codex failure switches to Claude on request")
    limitedSession.record.items = [failedRequest, failure]
    limitedSession.record.activeBackend = .codex
    try check(limitedSession.rateLimitedRequest == nil, "manually switching away from a failed provider hides the old offer")
    limitedSession.remoteCommand = nil
    try runtime.remove(limitedSession.id)
    }

    func runProposalsAndBoard() async throws {

    try check(request("GET", "/v1/desk", Data(), [:]).status == 401, "the Desk needs a paired token")
    try check(request("POST", "/v1/desk", try encode(Companion.DeskAddRequest(text: "x")), [:]).status == 401 && desk.requests.isEmpty, "adding needs one too")
    let empty = try deskOf(call("GET", "/v1/desk"))
    try check(empty.needsYou.isEmpty && empty.incoming.isEmpty && empty.working.isEmpty, "a healthy Desk is empty")

    // Proposals: the Studio or project the request names (or a distinctive word of its name), nothing when unsure.
    let banner = try add("Banner ideas for the archery fall camp flyers and the homepage")
    let bannerDesk = try deskOf(banner)
    let bannerRequest = bannerDesk.incoming[0]
    try check(banner.status == 200 && bannerRequest.proposed == .init(kind: "studio", id: archery.id, name: "USA Archery", detail: archery.instructions)
              && bannerRequest.source == "you", "a request is proposed for the Studio it fits, from you")
    try check(bannerDesk.revision > empty.revision && announced.last?.revision == bannerDesk.revision, "adding changes the revision and is announced")
    let highlights = try deskOf(add("Fix the Dogear highlights sync, the bookmarks list and the book import")).incoming[0]
    try check(highlights.proposed?.kind == "project" && highlights.proposed?.id == dogear.id && highlights.proposed?.name == "Dogear"
              && highlights.proposed?.detail == dogearRecord.brief, "a request is proposed for the project its brief fits")
    let weather = try deskOf(add("What's the weather tomorrow?")).incoming[0]
    try check(weather.proposed == nil, "nothing clearly fits: no proposal")
    let named = try deskOf(add("Look at this", place: "playcase arcade", note: "It's the game's art")).incoming[0]
    try check(named.proposed?.id == playcase.id && named.note == "It's the game's art", "a named place is proposed, with the note")
    try check(try deskOf(add("Loose thing", place: "loose")).incoming[0].proposed == DeskStore.loose, "loose can be named")
    let unknown = try add("Something", place: "Nowhere")
    try check(unknown.status == 404 && desk.requests.count == 5, "an unknown place is refused, nothing added")
    try check(try add("   ").status == 400 && call("POST", "/v1/desk", Data("{}".utf8)).status == 400, "nothing to do is refused")
    let incoming = try deskOf(call("GET", "/v1/desk")).incoming
    try check(incoming.map(\.text) == ["Loose thing", "Look at this", "What's the weather tomorrow?",
                                       "Fix the Dogear highlights sync, the bookmarks list and the book import",
                                       "Banner ideas for the archery fall camp flyers and the homepage"], "incoming is newest first")

    // Places: open Studios with instructions, the project's own session with its brief, loose last.
    let places = try Companion.decoder.decode([Companion.DeskPlace].self, from: call("GET", "/v1/desk/places").body)
    try check(places.map(\.name) == ["PlayCase Arcade", "USA Archery", "Dogear", "Loose session"]
              && places.map(\.kind) == ["studio", "studio", "project", "loose"], "places: Studios, projects, then loose: \(places.map(\.name))")
    try check(places[1].id == archery.id && places[1].detail == archery.instructions && places[2].id == dogear.id
              && places[2].detail == dogearRecord.brief && places[3].id == nil, "each place says what belongs there")

    // Ignore.
    let ignored = try deskOf(call("POST", "/v1/desk/\(weather.id)/ignore", Data("{}".utf8)))
    try check(!ignored.incoming.contains { $0.id == weather.id } && ignored.incoming.count == 4, "ignore takes it off the Desk")
    try check(call("POST", "/v1/desk/\(weather.id)/ignore").status == 404, "ignoring it again: gone")

    // Kept across a reload: desk.json in the data folder.
    let file = root.appendingPathComponent("desk.json")
    let reloaded = DeskStore(file: file)
    try check(reloaded.requests == desk.requests && reloaded.tasks == desk.tasks && reloaded.revision == desk.revision + 1, "the tasks and revision survive a reload")
    let bad = root.appendingPathComponent("broken.json"); try Data("not json".utf8).write(to: bad)
    try check(DeskStore(file: bad).requests.isEmpty && FileManager.default.fileExists(atPath: root.appendingPathComponent("broken.unreadable.json").path)
              && !FileManager.default.fileExists(atPath: bad.path), "an unreadable desk.json is kept aside, not overwritten")

    // A retried add (the phone's retry envelope) is answered once, not added twice.
    var envelope = auth
    for (key, value) in call("GET", "/v1/addresses").headers { envelope[key.lowercased()] = value }
    envelope[CompanionRetry.operationHeader.lowercased()] = UUID().uuidString
    let once = try encode(Companion.DeskAddRequest(text: "Retry me"))
    let first = request("POST", "/v1/desk", once, envelope), again = request("POST", "/v1/desk", once, envelope)
    try check(first.status == 200 && again.body == first.body && desk.requests.filter { $0.text == "Retry me" }.count == 1, "a retried add replays, once")
    self.retried = desk.requests.first { $0.text == "Retry me" }!

    // Needs you: an approval, a plan, questions, a question in a reply; Working: what's running.
    var deployItem = DisplayItem(kind: .approval, text: "Run deploy.sh", approvalState: .pending)
    deployItem.detail = "./deploy.sh --env production\n--force"
    let approval = try runtime.insert(record("Deploy the site", studio: archery, items: [DisplayItem(kind: .user, text: "Deploy"), deployItem]))
    approval.isRunning = true
    self.plan = try runtime.insert(record("Plan the levels", items: [
        DisplayItem(kind: .user, text: "Plan"), DisplayItem(kind: .approval, text: "Claude has a plan. Start building?", approvalState: .pending, approvalStyle: .plan)]))
    let asking = try runtime.insert(record("Banner sizes", studio: archery, items: [
        DisplayItem(kind: .user, text: "Banners"),
        DisplayItem(kind: .questions, approvalState: .pending, questions: [
            AgentQuestion(id: "size", header: "Size", question: "Which banner size?", options: [.init(label: "Wide", detail: "1920 by 600")], multiSelect: false, isSecret: false),
            AgentQuestion(id: "color", header: "Color", question: "Which color?", options: [.init(label: "Blue", detail: "")], multiSelect: false, isSecret: false)])]))
    let replied = try runtime.insert(record("Ship Dogear", items: [
        DisplayItem(kind: .user, text: "Get it ready"), DisplayItem(kind: .assistant, text: "Done: the build passes.\n\n**Want me to upload it to TestFlight?**", phase: .final)]))
    let oldQuestion = try runtime.insert(record("Old question", items: [
        DisplayItem(kind: .user, text: "Hi"), DisplayItem(kind: .assistant, timestamp: Date().addingTimeInterval(-3 * 86_400), text: "Shall I go on?", phase: .final)]))
    let finished = try runtime.insert(record("Finished", items: [DisplayItem(kind: .user, text: "Hi"), DisplayItem(kind: .assistant, text: "All done. The flyers are in the folder.", phase: .final)]))
    self.busy = try runtime.insert(record("Render the poster", studio: playcase, items: [DisplayItem(kind: .user, text: "Render")]))
    busy.isRunning = true
    let sidechat = try model.newSidechat(of: dogear)
    sidechat.isRunning = true
    // Only sessions on the Desk report to Needs you: without a task, none of them yet; Show on
    // the Desk (follow) puts one on, on every device, and unfollow takes it off again.
    let offDesk = try deskOf(call("GET", "/v1/desk"))
    try check(offDesk.followed == [] && !offDesk.needsYou.contains { [approval.id, plan.id, asking.id, replied.id].contains($0.chatID) },
              "needs you: sessions without a task stay off the Desk until shown on it")
    let offSession = try runtime.insert(record("Not on the Desk", items: [
        DisplayItem(kind: .user, text: "Hi"), DisplayItem(kind: .approval, text: "Run rm -rf build", approvalState: .pending)]))
    try check(deskOf(call("POST", "/v1/desk/follow", try encode(Companion.DeskSessionRequest(chatID: offSession.id)))).needsYou.contains { $0.chatID == offSession.id },
              "Show on the Desk: its approval is in Needs you")
    let unfollowed = try deskOf(call("POST", "/v1/desk/unfollow", try encode(Companion.DeskSessionRequest(chatID: offSession.id))))
    try check(!unfollowed.needsYou.contains { $0.chatID == offSession.id } && unfollowed.followed == [], "off the Desk again: gone from Needs you")
    // The rest of these checks: every session here on the Desk (sidechats and sidequests follow their parent).
    for session in model.sessions where session.id != offSession.id { _ = call("POST", "/v1/desk/follow", try encode(Companion.DeskSessionRequest(chatID: session.id))) }
    let now = try deskOf(call("GET", "/v1/desk"))
    func waiting(_ chat: ChatSession) -> Companion.DeskWaiting? { now.needsYou.first { $0.chatID == chat.id } }
    try check(waiting(approval)?.kind == "approval" && waiting(approval)?.text == "Run deploy.sh" && waiting(approval)?.place == "USA Archery"
              && waiting(approval)?.id == approval.items[1].id, "needs you: a pending approval, with its place and item id")
    try check(waiting(approval)?.detail == "./deploy.sh --env production\n--force", "an approval carries its exact command, lines kept")
    try check(waiting(plan)?.kind == "plan" && waiting(plan)?.place == nil && waiting(plan)?.detail == nil, "needs you: a plan, without a command")
    try check(waiting(asking)?.kind == "questions" && waiting(asking)?.questions?.map(\.id) == ["size", "color"]
              && waiting(asking)?.questions?.first?.options.first?.label == "Wide" && waiting(asking)?.text == "Which banner size? (and 1 more)",
              "needs you: questions, with the questions to answer in place")
    try check(waiting(replied)?.kind == "reply" && waiting(replied)?.text == "Want me to upload it to TestFlight?" && waiting(replied)?.id == replied.id,
              "needs you: a reply that ends on a question")
    try check(now.needsYou.count == 4, "not an old question, a finished reply, or a running session: \(now.needsYou.map(\.title))")
    try check(now.needsYou.allSatisfy { $0.task == nil } && now.working.isEmpty && (now.ready ?? []).isEmpty,
              "threads with no task: only in Needs you (marked as not a task), never Working or Ready")
    // Make this a task: a new task, already linked; then it's on the board by its thread's state.
    _ = try makeTask(busy)
    let tasked = try makeTask(sidechat, "Highlights pass")
    try check(tasked.working.map(\.id).sorted { $0.uuidString < $1.uuidString } == [busy.id, sidechat.id].sorted { $0.uuidString < $1.uuidString }
              && tasked.working.first { $0.id == busy.id }?.place == "PlayCase Arcade" && tasked.working.first { $0.id == sidechat.id }?.place == "Dogear",
              "working: running threads with a task, with their places, not one waiting on you")
    try check(tasked.working.first { $0.id == busy.id }?.taskText == "Render the poster" && tasked.working.first { $0.id == sidechat.id }?.taskText == "Highlights pass"
              && tasked.linked?.contains { $0.chatID == sidechat.id && $0.text == "Highlights pass" } == true && !tasked.incoming.contains { $0.text == "Highlights pass" },
              "a made task is named for its thread (or as given), linked, not to do")
    try check(desk.tasks.first { $0.chatID == busy.id }?.proposed?.id == playcase.id && desk.tasks.first { $0.chatID == sidechat.id }?.proposed?.id == dogear.id,
              "in its thread's place: the Studio, or the project for its Sidechat")
    try check(call("POST", "/v1/desk/task", try encode(Companion.DeskTaskRequest(chatID: busy.id))).status == 409, "one task per thread: a second is refused")
    try check(call("POST", "/v1/desk/task", try encode(Companion.DeskTaskRequest(chatID: UUID()))).status == 404, "a thread that's gone: 404")
    try check(try deskOf(call("GET", "/v1/desk")).revision == tasked.revision, "nothing changed: the same revision")
    sidechat.isRunning = false
    let quieter = try deskOf(call("GET", "/v1/desk"))
    try check(quieter.revision > tasked.revision && quieter.working.map(\.id) == [busy.id] && quieter.ready?.first?.id == sidechat.id
              && quieter.ready?.first?.text == "No reply yet." && announced.last?.revision == quieter.revision,
              "a thread stopping moves its task to Ready; the revision changes, and is announced")
    // Unlink: back to To do; the thread carries on, off Working and Ready.
    let sidechatTask = desk.openTask(for: sidechat.id)!.id
    let unlinked = try deskOf(call("POST", "/v1/desk/\(sidechatTask)/unlink"))
    try check(unlinked.incoming.first { $0.id == sidechatTask }?.text == "Highlights pass" && unlinked.ready?.contains { $0.id == sidechat.id } == false
              && desk.openTask(for: sidechat.id) == nil, "unlink: the task goes back to To do; the thread leaves the board")
    try check(call("POST", "/v1/desk/\(UUID())/unlink").status == 404, "unlinking a task that's gone: 404")
    _ = try desk.ignore(sidechatTask)
    try check(DeskStore.question(in: "Here it is:\n```\nwhy?\n```") == nil && DeskStore.question(in: "All set.") == nil
              && DeskStore.question(in: "1. One\n2. Two\n\nWhich do you want? (A or B)") == nil
              && DeskStore.question(in: "Ready. Should I open v1.2 or v2?") == "Should I open v1.2 or v2?", "a question in a reply, only at its end")

    // Named as the session lists name them: a project's session by its project, its own title
    // under that; a worktree's by its branch; others by their title.
    var buildingRecord = record("Building Chatterbox", items: [
        DisplayItem(kind: .user, text: "Build it"), DisplayItem(kind: .assistant, text: "The build passes. Want me to?", phase: .final)])
    buildingRecord.projectFolder = try folder("Chatterbox"); buildingRecord.projectNickname = "Chatterbox"
    let building = try runtime.insert(buildingRecord)
    var branchRecord = record("Fix the highlight sync")
    branchRecord.projectFolder = try folder("Dogear-highlights"); branchRecord.worktreeOf = dogearRecord.projectFolder
    branchRecord.worktreeBranch = "highlights-sync"; branchRecord.projectNickname = "Dogear"
    let branch = try runtime.insert(branchRecord)
    branch.isRunning = true
    _ = try makeTask(branch)
    _ = call("POST", "/v1/desk/follow", try encode(Companion.DeskSessionRequest(chatID: building.id)))
    let named1 = try deskOf(call("GET", "/v1/desk"))
    let buildingWaiting = named1.needsYou.first { $0.chatID == building.id }
    let list = try Companion.decoder.decode(Companion.ChatList.self, from: call("GET", "/v1/chats").body)
    let listed = list.groups.flatMap(\.chats).first { $0.id == building.id }
    try check(buildingWaiting?.title == "Chatterbox" && buildingWaiting?.subtitle == "Building Chatterbox" && buildingWaiting?.place == "Chatterbox"
              && buildingWaiting?.text == "Want me to?" && buildingWaiting?.title == listed?.project,
              "a project's session: its project's name, as the list has it, and its own title under it: \(String(describing: buildingWaiting))")
    let branchWorking = named1.working.first { $0.id == branch.id }
    try check(branchWorking?.title == "highlights-sync" && branchWorking?.subtitle == "Fix the highlight sync" && branchWorking?.place == "Dogear",
              "a worktree's session: its branch, its own title under it: \(String(describing: branchWorking))")
    let deploy = named1.needsYou.first { $0.chatID == approval.id }
    try check(deploy?.title == "Deploy the site" && deploy?.subtitle == nil && deploy?.place == "USA Archery", "a Studio's session: its title, nothing under it")
    try check(named1.needsYou.first { $0.chatID == replied.id }?.subtitle == nil, "a loose session: its title")
    branch.isRunning = false

    // Silence: off the Desk (and its counts) on every device, still waiting in its session.
    try check(call("POST", "/v1/desk/silence", Data("{}".utf8)).status == 400, "silence needs what to silence")
    let approvalItem = approval.items[1].id
    func silence(_ chat: UUID, _ id: UUID, _ text: String? = nil) throws -> Companion.Desk {
        let response = call("POST", "/v1/desk/silence", try encode(Companion.DeskSilenceRequest(chatID: chat, id: id, text: text)))
        try check(response.status == 200, "silence answers with the Desk")
        return try deskOf(response)
    }
    let beforeSilence = try deskOf(call("GET", "/v1/desk"))
    let quiet = try silence(approval.id, approvalItem, "Run deploy.sh")
    try check(!quiet.needsYou.contains { $0.chatID == approval.id } && quiet.needsYou.count == beforeSilence.needsYou.count - 1,
              "a silenced approval leaves Needs you, and its count")
    try check(quiet.silenced?.map(\.id) == [approvalItem] && approval.items[1].approvalState == .pending && approval.pendingRequests.map(\.id) == [approvalItem],
              "listed as silenced; the approval stays pending in its session")
    try check(approval.isRunning && !quiet.working.contains { $0.id == approval.id }, "waiting on what's silenced: not Working either")
    try check(quiet.revision > beforeSilence.revision && announced.last?.revision == quiet.revision, "silencing changes the revision, and is announced")
    try check(try silence(approval.id, approvalItem).revision == quiet.revision && desk.silences.count == 1, "silencing it again changes nothing")
    // A reply: the question it asks says which one; an old copy of it silences nothing.
    let stale = try silence(replied.id, replied.id, "Want me to upload it somewhere else?")
    try check(stale.needsYou.contains { $0.chatID == replied.id } && desk.silences.count == 1, "a reply that's since changed isn't silenced")
    let quieter2 = try silence(replied.id, replied.id, "Want me to upload it to TestFlight?")
    try check(!quieter2.needsYou.contains { $0.chatID == replied.id } && quieter2.silenced?.contains { $0.chatID == replied.id && $0.kind == "reply" } == true,
              "a silenced reply leaves Needs you")
    try check(try silence(UUID(), UUID()).revision == quieter2.revision, "something not waiting: nothing changes")
    // Unsilence (Undo, and the silenced list): back on the Desk on every device; the same body.
    func unsilence(_ chat: UUID, _ id: UUID, _ text: String? = nil) throws -> Companion.Desk {
        let response = call("POST", "/v1/desk/unsilence", try encode(Companion.DeskSilenceRequest(chatID: chat, id: id, text: text)))
        try check(response.status == 200, "unsilence answers with the Desk")
        return try deskOf(response)
    }
    try check(call("POST", "/v1/desk/unsilence", Data("{}".utf8)).status == 400, "unsilence needs what to unsilence")
    let back = try unsilence(approval.id, approvalItem)
    try check(back.needsYou.first { $0.chatID == approval.id }?.id == approvalItem && back.silenced?.contains { $0.id == approvalItem } == false
              && desk.silences.count == 1, "an unsilenced approval is back in Needs you, off the silenced list")
    try check(back.revision > quieter2.revision && announced.last?.revision == back.revision, "unsilencing changes the revision, and is announced")
    try check(try unsilence(approval.id, approvalItem).revision == back.revision && (try unsilence(UUID(), UUID())).revision == back.revision,
              "unsilencing what isn't silenced changes nothing")
    try check(try unsilence(replied.id, replied.id, "Want me to upload it somewhere else?").silenced?.contains { $0.chatID == replied.id } == true,
              "a reply's unsilence names what it asked")
    // The service socket's "desk" operation (the Mac app) takes the same body.
    let unsilencedViaSocket = try desk.operation(.object(["action": "unsilence", "chatID": .string(replied.id.uuidString), "id": .string(replied.id.uuidString),
                                                "text": "Want me to upload it to TestFlight?"]), agent: false).decode(Companion.Desk.self)
    try check(unsilencedViaSocket.needsYou.contains { $0.chatID == replied.id } && desk.silences.isEmpty && unsilencedViaSocket.silenced?.isEmpty == true,
              "socket: unsilence puts a reply back")
    var refused = false
    do { _ = try desk.operation(.object(["action": "unsilence"]), agent: false) } catch { refused = true }
    try check(refused, "socket: unsilence needs what to unsilence")
    // Silenced again, as before, for what follows.
    _ = try silence(approval.id, approvalItem)
    _ = try desk.operation(.object(["action": "silence", "chatID": .string(replied.id.uuidString), "id": .string(replied.id.uuidString),
                                    "text": "Want me to upload it to TestFlight?"]), agent: false)
    try check(desk.silences.count == 2, "silenced again")
    // Kept across a reload, in desk.json; an older desk.json without silences still loads.
    let kept = DeskStore(file: file)
    try check(kept.silences == desk.silences && kept.silences.count == 2 && !kept.snapshot().needsYou.contains { $0.chatID == approval.id || $0.chatID == replied.id },
              "silences survive a reload")
    let older = root.appendingPathComponent("desk-older.json")
    try Data(#"{"revision":7,"requests":[{"id":"\#(UUID().uuidString)","text":"Old request","source":"you","createdAt":"2026-11-01T10:00:00Z"}]}"#.utf8).write(to: older)
    let olderStore = DeskStore(file: older)
    try check(olderStore.requests.map(\.text) == ["Old request"] && olderStore.silences.isEmpty && olderStore.tasks.map(\.text) == ["Old request"]
              && olderStore.tasks.allSatisfy { $0.chatID == nil && $0.isOpen } && olderStore.revision == 8,
              "a desk.json from before silencing (and the board, and tasks) loads: its requests are tasks to do")
    // Something new from the same session shows again.
    _ = replied.appendItem(DisplayItem(kind: .user, text: "Not yet"))
    _ = replied.appendItem(DisplayItem(kind: .assistant, text: "Fine. Shall I tag the release instead?", phase: .final))
    let newer = try deskOf(call("GET", "/v1/desk"))
    try check(newer.needsYou.first { $0.chatID == replied.id }?.text == "Shall I tag the release instead?", "a newer reply that asks shows again")
    try check(!desk.silences.contains { $0.chatID == replied.id } && newer.silenced?.map(\.id) == [approvalItem], "and the old reply's silence is gone")
    _ = approval.appendItem(DisplayItem(kind: .approval, text: "Run publish.sh", approvalState: .pending))
    let next = try deskOf(call("GET", "/v1/desk"))
    try check(next.needsYou.first { $0.chatID == approval.id }?.text == "Run publish.sh" && next.silenced?.map(\.id) == [approvalItem],
              "a new approval in the same session shows; the silenced one stays silenced")
    // Answered in its session, a silenced approval's silence goes.
    if let index = approval.record.items.firstIndex(where: { $0.id == approvalItem }) { approval.record.items[index].approvalState = .denied }
    let answered = try deskOf(call("GET", "/v1/desk"))
    try check(desk.silences.isEmpty && answered.silenced?.isEmpty == true && answered.needsYou.first { $0.chatID == approval.id }?.text == "Run publish.sh",
              "silences that no longer match anything waiting are pruned")
    try await wait("the pruned silences saved") { DeskStore(file: file).silences.isEmpty }

    // The board (plans/desk-board.md). Working says what each is doing.
    try check(answered.working.first { $0.id == busy.id }?.activity == "Working\u{2026}", "working: what it's doing now")
    // The board's tasks done with for what follows.
    for chat in [busy!, branch] { if let task = desk.openTask(for: chat.id) { try desk.unlink(task.id); try desk.ignore(task.id) } }
    // Review: a thread with a task, idle, asking nothing, however long ago.
    let weekOld = try runtime.insert(record("Last month's flyers", items: reply("Done.", daysAgo: 8)))
    let sixDays = try runtime.insert(record("Camp schedule", studio: archery, items: reply("The schedule is posted.", daysAgo: 6)))
    var questRecord = record("A sidequest", items: reply("Found it.")); questRecord.sidequestOf = finished.id
    let quest = try runtime.insert(questRecord)
    var runRecord = record("Morning run", items: reply("Three priorities.")); runRecord.automationID = UUID()
    let run = try runtime.insert(runRecord)
    var shelvedRecord = record("Shelved", items: reply("Done.")); shelvedRecord.archivedAt = Date()
    let shelved = try runtime.insert(shelvedRecord)
    let stillGoing = try runtime.insert(record("Still going", items: reply("Halfway there.")))
    stillGoing.isRunning = true
    let untasked = try deskOf(call("GET", "/v1/desk"))
    try check(untasked.ready?.isEmpty == true && untasked.working.isEmpty, "finished threads with no task aren't Ready (or Working)")
    for chat in [finished, weekOld, sixDays, stillGoing, dogear!] { _ = try makeTask(chat) }
    try check(call("POST", "/v1/desk/task", try encode(Companion.DeskTaskRequest(chatID: quest.id))).status == 409
              && call("POST", "/v1/desk/task", try encode(Companion.DeskTaskRequest(chatID: run.id))).status == 409
              && call("POST", "/v1/desk/task", try encode(Companion.DeskTaskRequest(chatID: shelved.id))).status == 404,
              "sidequests and automation runs aren't tasks; an archived thread can't be made one")
    let board = try deskOf(call("GET", "/v1/desk"))
    let ready = board.ready ?? []
    func readyItem(_ chat: ChatSession) -> Companion.DeskReady? { ready.first { $0.id == chat.id } }
    try check(readyItem(finished)?.text == "All done." && readyItem(finished)?.title == "Finished" && readyItem(finished)?.place == nil
              && readyItem(finished)?.taskText == "Finished",
              "ready: a finished reply, its first sentence, with its task: \(String(describing: readyItem(finished)))")
    try check(readyItem(sixDays)?.place == "USA Archery" && readyItem(weekOld) != nil && readyItem(dogear)?.title == "Dogear",
              "a task stays Ready however old its reply; named as the lists name it")
    try check([quest, run, shelved, stillGoing, approval, replied, plan, asking, busy, oldQuestion].allSatisfy { readyItem($0) == nil },
              "not a sidequest, an automation run, archived, working, waiting on you, or a thread with no task: \(ready.map(\.title))")
    try check(board.working.map(\.id) == [stillGoing.id], "a working thread with a task is Working")
    try check(ready.map(\.finishedAt) == ready.map(\.finishedAt).sorted(by: >) && ready.last?.id == weekOld.id, "newest first")
    try check(board.done?.isEmpty == true, "nothing done yet")
    // Silencing a ready task hides it until something new happens in its thread.
    let staleReady = try silence(finished.id, finished.id, "Something it no longer says.")
    try check(staleReady.ready?.contains { $0.id == finished.id } == true && desk.silences.isEmpty, "a ready session that's since changed isn't silenced")
    let quietReady = try silence(finished.id, finished.id, "All done.")
    try check(quietReady.ready?.contains { $0.id == finished.id } == false && desk.silences.map(\.kind) == ["ready"]
              && quietReady.silenced?.contains { $0.chatID == finished.id } != true && finished.record.archivedAt == nil,
              "silenced: off Ready, not archived, and not in the waiting silences")
    try check(DeskStore(file: file).silences.map(\.kind) == ["ready"], "kept in desk.json")
    _ = finished.appendItem(DisplayItem(kind: .user, text: "One more thing"))
    _ = finished.appendItem(DisplayItem(kind: .assistant, text: "Added the back page too.", phase: .final))
    let shownAgain = try deskOf(call("GET", "/v1/desk"))
    try check(shownAgain.ready?.first { $0.id == finished.id }?.text == "Added the back page too." && desk.silences.isEmpty,
              "something new shows it again, and the silence goes")
    // Mark complete: archives the thread, its task into Done; refused while working.
    try check(call("POST", "/v1/desk/complete", Data("{}".utf8)).status == 400, "complete needs a session")
    try check(call("POST", "/v1/desk/complete", try encode(Companion.DeskSessionRequest(chatID: UUID()))).status == 404, "a session that's gone: 404")
    try check(call("POST", "/v1/desk/complete", try encode(Companion.DeskSessionRequest(chatID: stillGoing.id))).status == 409 && stillGoing.record.archivedAt == nil,
              "a working session isn't completed (or stopped)")
    let finishedTask = desk.openTask(for: finished.id)!.id
    let completedResponse = call("POST", "/v1/desk/complete", try encode(Companion.DeskSessionRequest(chatID: finished.id)))
    let completed = try deskOf(completedResponse)
    try check(completedResponse.status == 200 && finished.record.archivedAt != nil, "complete archives the thread")
    try check(completed.done?.map(\.id) == [finished.id] && completed.done?.first?.title == "Finished" && completed.done?.first?.task == finishedTask
              && completed.ready?.contains { $0.id == finished.id } == false && completed.linked?.first { $0.id == finishedTask }?.completedAt != nil,
              "and its task moves from Ready to Done")
    try check(completed.revision > shownAgain.revision && announced.last?.revision == completed.revision, "completing changes the revision, and is announced")
    try check(DeskStore(file: file).tasks.first { $0.id == finishedTask }?.completedAt != nil, "completed tasks are kept in desk.json")
    // Done is a week: an older completed task goes.
    let lastWeek = root.appendingPathComponent("desk-last-week.json")
    var aged = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
    aged["tasks"] = (aged["tasks"] as! [[String: Any]]).map { task in
        var task = task
        if task["id"] as? String == finishedTask.uuidString { task["completedAt"] = "2026-01-01T10:00:00Z" }
        return task
    }
    try JSONSerialization.data(withJSONObject: aged).write(to: lastWeek)
    let agedStore = DeskStore(file: lastWeek)
    try check(agedStore.snapshot().done?.isEmpty == true && !agedStore.tasks.contains { $0.id == finishedTask },
              "Done: tasks completed in the last week only; older ones are pruned")
    // Reopen: unarchived, the task out of Done, and ready again.
    let reopened = try deskOf(call("POST", "/v1/desk/reopen", try encode(Companion.DeskSessionRequest(chatID: finished.id))))
    try check(finished.record.archivedAt == nil && reopened.done?.isEmpty == true && reopened.ready?.contains { $0.id == finished.id } == true
              && desk.openTask(for: finished.id)?.id == finishedTask, "reopen unarchives it: the task out of Done, back in Ready")
    try check(call("POST", "/v1/desk/reopen", try encode(Companion.DeskSessionRequest(chatID: UUID()))).status == 404, "reopening a session that's gone: 404")
    // Archived elsewhere (not from the board): its task is done; unarchived elsewhere, open again.
    model.archive(sixDays)
    let elsewhereArchived = try deskOf(call("GET", "/v1/desk"))
    try check(elsewhereArchived.done?.first?.id == sixDays.id && elsewhereArchived.ready?.contains { $0.id == sixDays.id } == false,
              "archived elsewhere: its task goes to Done")
    sixDays.setArchived(false)
    try check(try deskOf(call("GET", "/v1/desk")).ready?.contains { $0.id == sixDays.id } == true && desk.openTask(for: sixDays.id) != nil,
              "unarchived elsewhere: open again, Ready")
    // Deleted: its task goes back to To do.
    let sixDaysTask = desk.openTask(for: sixDays.id)!.id
    try runtime.remove(sixDays.id)
    try check(try deskOf(call("GET", "/v1/desk")).incoming.contains { $0.id == sixDaysTask }, "a deleted thread's task shows in To do at once")
    desk.threadDeleted(sixDays.id)
    try check(desk.tasks.first { $0.id == sixDaysTask }?.chatID == nil && desk.requests.contains { $0.id == sixDaysTask },
              "and its deletion unlinks it for good")
    try desk.ignore(sixDaysTask)
    for chat in [weekOld, dogear!] { if let task = desk.openTask(for: chat.id) { try desk.unlink(task.id); try desk.ignore(task.id) } }
    // Older phones and services: bodies without the board still decode, and older ones ignore it.
    let olderDesk = try Companion.decoder.decode(Companion.Desk.self, from: Data(#"{"revision":3,"needsYou":[],"incoming":[],"working":[{"id":"\#(UUID().uuidString)","title":"Galley","place":null}]}"#.utf8))
    try check(olderDesk.ready == nil && olderDesk.done == nil && olderDesk.working.first?.activity == nil, "a Desk from an older service decodes, without the board's columns")
    struct OlderDesk: Decodable { var revision: Int; var needsYou: [Companion.DeskWaiting]; var incoming: [Companion.DeskRequest]; var working: [Companion.DeskWorking] }
    try check((try? Companion.decoder.decode(OlderDesk.self, from: call("GET", "/v1/desk").body))?.working.isEmpty == false, "an older phone reads the new Desk")
    stillGoing.isRunning = false

    // Start: in its Studio, as the project's Sidechat, or loose; never an agent.
    let started = call("POST", "/v1/desk/\(bannerRequest.id)/start", Data("{}".utf8))
    let detail = try Companion.decoder.decode(Companion.ChatDetail.self, from: started.body)
    let bannerChat = runtime.session(detail.summary.id)
    try check(started.status == 200 && bannerChat?.record.studioID == archery.id && bannerChat?.record.studioFolder == archery.folder,
              "start: a new session in the proposed Studio")
    try check(detail.summary.title == "Banner ideas for the archery fall camp flyers\u{2026}" && sent.last?.chat == detail.summary.id
              && sent.last?.text == bannerRequest.text && detail.items.contains { $0.kind == .user && $0.text == bannerRequest.text },
              "named from the request, which is its first message: \(detail.summary.title)")
    let afterStart = try deskOf(call("GET", "/v1/desk"))
    try check(!desk.requests.contains { $0.id == bannerRequest.id } && !afterStart.incoming.contains { $0.id == bannerRequest.id },
              "and the request leaves To do")
    try check(desk.openTask(for: detail.summary.id)?.id == bannerRequest.id && afterStart.linked?.contains { $0.id == bannerRequest.id && $0.chatID == detail.summary.id } == true
              && afterStart.ready?.first { $0.id == detail.summary.id }?.task == bannerRequest.id,
              "it stays a task, linked to the session it started, and moves with it (Ready: it isn't working)")
    try check(call("POST", "/v1/desk/\(bannerRequest.id)/start", Data("{}".utf8)).status == 404, "starting it again: gone")
    let side = try Companion.decoder.decode(Companion.ChatDetail.self, from: call("POST", "/v1/desk/\(highlights.id)/start", Data("{}".utf8)).body)
    let sideChat = runtime.session(side.summary.id)
    try check(sideChat?.record.sidechatOf == dogear.id && side.summary.sidechatOf == dogear.id && sideChat?.record.projectFolder == nil
              && side.summary.title.hasPrefix("Fix the Dogear highlights sync"), "start: a project's work is a new Sidechat of it")
    try check(sideChat?.record.workOf == dogear.id && side.summary.workOf == dogear.id && sideChat?.record.parentContext == nil
              && sideChat?.record.pendingHandoff?.contains("<work_thread>") == true && sideChat?.record.pendingHandoff?.contains("Ship it") != true,
              "…a work thread of the project's session, framed as one, without its transcript")
    try check(dogear.items.last?.kind == .notice && dogear.items.last?.sidequest == side.summary.id && desk.openTask(for: side.summary.id)?.id == highlights.id,
              "the project's session hears it started, with a way to open it; the task is linked to it")
    try check(call("POST", "/v1/desk/\(retried.id)/start", Data("{}".utf8)).status == 400 && desk.requests.contains { $0.id == retried.id },
              "no place proposed or chosen: refused, and kept")
    let loose = Companion.DeskStartRequest(place: DeskStore.loose, agent: "codex")
    let looseDetail = try Companion.decoder.decode(Companion.ChatDetail.self, from: call("POST", "/v1/desk/\(named.id)/start", try encode(loose)).body)
    let looseChat = runtime.session(looseDetail.summary.id)
    try check(looseChat?.record.studioID == nil && looseChat?.record.sidechatOf == nil && looseChat?.record.projectFolder == nil
              && looseChat?.record.backend == .codex, "start: another place (loose) and agent chosen instead")
    try check(sent.last?.text == "Look at this\n\n---\nNote from Shelby with this request: It's the game's art", "the note goes along, labelled")
    try check(call("POST", "/v1/desk/\(retried.id)/start", try encode(Companion.DeskStartRequest(place: .init(kind: "studio", id: old.id, name: "Old Studio")))).status == 404
              && desk.requests.contains { $0.id == retried.id }, "a Studio that's gone: refused, and kept")
    try check(call("POST", "/v1/desk/\(retried.id)/start", try encode(Companion.DeskStartRequest(place: .init(kind: "project", id: busy.id, name: "Render")))).status == 404,
              "a chat that isn't a project isn't one")
    // New chats from the phone start the same way (CompanionServer.newSession).
    let phoneSide = try Companion.decoder.decode(Companion.ChatDetail.self, from: call("POST", "/v1/chats", try encode(Companion.NewChatRequest(project: dogear.id, title: "From the phone"))).body)
    try check(phoneSide.summary.sidechatOf == dogear.id && phoneSide.summary.title == "From the phone", "the phone's new chat in a project is still a Sidechat")
    let gone = call("POST", "/v1/chats", try encode(Companion.NewChatRequest(studio: old.id)))
    try check(gone.status == 404 && (try? Companion.decoder.decode(Companion.ErrorResponse.self, from: gone.body))?.error == "That Studio is gone.", "and a Studio that's gone is still refused")
    try check(runtime.sessions.allSatisfy { $0.claudeProcess == nil } && !CodexAppServer.shared.isRunning, "no agent started")

    // Threads: sessions already in the place doing the same work, to continue instead.
    let elsewhereSync = try runtime.insert(record("Fix the highlight sync", studio: archery, items: [DisplayItem(kind: .user, text: "Fix the highlight sync")]))
    var archivedSync = record("Fix the highlights sync and the bookmarks"); archivedSync.sidechatOf = dogear.id; archivedSync.archivedAt = Date()
    _ = try runtime.insert(archivedSync)
    let followUp = try deskOf(add("Fix the Dogear highlights sync followUp: bookmarks vanish after the book import")).incoming[0]
    try check(followUp.proposed?.id == dogear.id, "a follow-up is proposed for the same project")
    func threadsOf(_ response: HTTPResponse) throws -> [Companion.DeskThread] { try Companion.decoder.decode([Companion.DeskThread].self, from: response.body) }
    let threads = try threadsOf(call("GET", "/v1/desk/\(followUp.id)/threads"))
    // That session carries the highlights task, so it's listed first but never pre-selected:
    // continuing it would send that task back to To do (Shelby, 2026-11-07).
    try check(threads.first?.id == side.summary.id && threads.first?.match == "possible" && threads.first?.task != nil && threads.first?.title == side.summary.title,
              "threads: the session doing the same work first, but not clear while it carries another task: \(threads.map { "\($0.title) \($0.match)" })")
    try desk.unlink(highlights.id)
    let freed = try threadsOf(call("GET", "/v1/desk/\(followUp.id)/threads"))
    try check(freed.first?.id == side.summary.id && freed.first?.match == "clear", "once it carries no task, it's the clear match again")
    try desk.link(highlights.id, .init(chatID: side.summary.id))
    try check(threads.contains { $0.id == branch.id && $0.match == "possible" } && threads.count <= DeskStore.threadLimit,
              "and the project's worktree doing similar work, as possible")
    try check(!threads.contains { $0.id == elsewhereSync.id } && !threads.contains { $0.title == archivedSync.title } && !threads.contains { $0.id == phoneSide.summary.id },
              "only the place's own open sessions that share the work: not another Studio's, an archived one, or an unrelated Sidechat")
    try check(threads.first?.settings?.isEmpty == false && threads.first?.isRunning == false, "each says its agent and whether it's working")
    let inArchery = try threadsOf(call("GET", "/v1/desk/\(followUp.id)/threads", query: ["place": archery.id.uuidString]))
    try check(inArchery.map(\.id) == [elsewhereSync.id], "threads in another place chosen: that place's own")
    try check(call("GET", "/v1/desk/\(followUp.id)/threads", query: ["place": UUID().uuidString]).status == 404 && call("GET", "/v1/desk/\(UUID())/threads").status == 404,
              "an unknown place or request: 404")
    try check(try threadsOf(call("GET", "/v1/desk/\(followUp.id)/threads", query: ["place": "loose"])).allSatisfy { runtime.session($0.id)?.record.studioID == nil && runtime.session($0.id)?.record.sidechatOf == nil },
              "loose threads are loose sessions")
    let close = try deskOf(add("Fix the highlight sync", place: "Dogear")).incoming[0]
    let closeThreads = try threadsOf(call("GET", "/v1/desk/\(close.id)/threads"))
    try check(closeThreads.count >= 2 && closeThreads.allSatisfy { $0.match == "possible" }, "two as likely: neither is a clear match: \(closeThreads.map { "\($0.title) \($0.match)" })")
    self.unrelated = try deskOf(add("Buy coffee filters", place: "Dogear")).incoming[0]
    try check(try threadsOf(call("GET", "/v1/desk/\(unrelated.id)/threads")).isEmpty, "nothing like it: no threads")
    try check(threads.first?.task == highlights.text && threads.first { $0.id == branch.id }?.task == nil, "a thread carrying an open task says which")
    // Link a thread (from a To do card): every thread in the place, best matches first.
    let everything = try threadsOf(call("GET", "/v1/desk/\(unrelated.id)/threads", query: ["all": "1"]))
    try check(everything.contains { $0.id == dogear.id } && everything.contains { $0.id == phoneSide.summary.id } && everything.allSatisfy { $0.match == "other" },
              "all=1: every open thread in the place, even with nothing in common")
    let followUpAll = try threadsOf(call("GET", "/v1/desk/\(close.id)/threads", query: ["all": "1"]))
    try check(followUpAll.count > closeThreads.count && Array(followUpAll.prefix(closeThreads.count)).map(\.id) == closeThreads.map(\.id)
              && followUpAll.dropFirst(closeThreads.count).allSatisfy { $0.match == "other" }, "matches first, then the rest")
    func link(_ task: UUID, _ chat: UUID, replace: Bool? = nil) throws -> HTTPResponse {
        call("POST", "/v1/desk/\(task)/link", try encode(Companion.DeskLinkRequest(chatID: chat, replace: replace)))
    }
    let linkedDesk = try deskOf(try link(unrelated.id, phoneSide.summary.id))
    try check(desk.openTask(for: phoneSide.summary.id)?.id == unrelated.id && !linkedDesk.incoming.contains { $0.id == unrelated.id }
              && linkedDesk.ready?.first { $0.id == phoneSide.summary.id }?.taskText == unrelated.text, "link: the task leaves To do, on the board by its thread")
    try check(try link(unrelated.id, phoneSide.summary.id).status == 200, "linking it again changes nothing")
    let plants = try deskOf(add("Water the plants", place: "Dogear")).incoming[0]
    let asks = try link(plants.id, phoneSide.summary.id)
    try check(asks.status == 409 && desk.openTask(for: phoneSide.summary.id)?.id == unrelated.id, "one task per thread: linking a thread that carries one asks first")
    _ = try deskOf(try link(plants.id, phoneSide.summary.id, replace: true))
    try check(desk.openTask(for: phoneSide.summary.id)?.id == plants.id && desk.requests.contains { $0.id == unrelated.id },
              "linked anyway: the old task goes back to To do")
    try check(try link(UUID(), phoneSide.summary.id).status == 404 && (try link(plants.id, UUID())).status == 404, "a task or thread that's gone: 404")
    try desk.unlink(plants.id); try desk.ignore(plants.id)

    // Continue: the request is that session's next message (queued while it works); nothing new starts.
    let sideSession = runtime.session(side.summary.id)!
    sideSession.isRunning = true
    let before = runtime.sessions.count
    let carrying = call("POST", "/v1/desk/\(followUp.id)/start", try encode(Companion.DeskStartRequest(continueChat: side.summary.id)))
    try check(carrying.status == 409 && (try? Companion.decoder.decode(Companion.ErrorResponse.self, from: carrying.body))?.error.contains("already carries a task") == true
              && desk.requests.contains { $0.id == followUp.id } && sent.last?.chat != side.summary.id,
              "one task per thread: continuing a thread that carries another open task asks first")
    let continued = call("POST", "/v1/desk/\(followUp.id)/start", try encode(Companion.DeskStartRequest(continueChat: side.summary.id, replace: true)))
    let continuedDetail = try Companion.decoder.decode(Companion.ChatDetail.self, from: continued.body)
    try check(continued.status == 200 && continuedDetail.summary.id == side.summary.id && runtime.sessions.count == before,
              "continue: that session's ChatDetail, and no new session")
    try check(sent.last?.chat == side.summary.id && sent.last?.text == followUp.text && sideSession.items.last?.text == followUp.text,
              "the request goes to it as its next message, while it works")
    try check(!desk.requests.contains { $0.id == followUp.id } && sideSession.record.title == side.summary.title, "it leaves To do; the session keeps its name")
    try check(desk.openTask(for: side.summary.id)?.id == followUp.id && desk.requests.contains { $0.id == highlights.id },
              "linked to that thread; the task it carried goes back to To do")
    sideSession.isRunning = false
    try check(sentOn.last == "claude opus medium" && sideSession.record.model == "opus", "continuing without a model: on its own")

    // Continue on another model: the step shows what the session would run on, untouched; Continue
    // switches it (as Session Settings would) before the request is sent.
    let exporting = try runtime.insert(record("Highlights export", items: [DisplayItem(kind: .user, text: "Export them"), DisplayItem(kind: .assistant, text: "Exported.", phase: .final)]))
    func optionsQuery(_ query: [String: String]) throws -> Companion.ChatOptions {
        try Companion.decoder.decode(Companion.ChatOptions.self, from: call("GET", "/v1/new-chat-options", query: query).body)
    }
    let own = try optionsQuery(["chat": exporting.id.uuidString])
    try check(own.backend == "claude" && own.model == "opus" && own.effort == "medium", "options for a session: its own model (\(own.model) \(own.effort))")
    let wouldRun = try optionsQuery(["chat": exporting.id.uuidString, "model": "sonnet", "effort": "high"])
    try check(wouldRun.model == "sonnet" && wouldRun.effort == "high" && exporting.record.model == "opus" && exporting.record.effort == "medium" && exporting.items.count == 2,
              "with picks: what it would run on; the session isn't changed")
    let wouldSwitch = try optionsQuery(["chat": exporting.id.uuidString, "backend": "codex", "model": "gpt-6.1-sol"])
    try check(wouldSwitch.backend == "codex" && wouldSwitch.model == "gpt-6.1-sol" && exporting.record.backend == .claude && exporting.record.pendingHandoff == nil,
              "another agent's model: as switched, the session still on its own")
    try check(call("GET", "/v1/new-chat-options", query: ["chat": UUID().uuidString]).status == 404, "options for a session that's gone: 404")
    try check(try desk.options(for: DeskStore.loose, picks: .init(effort: "low"), chat: exporting.id).effort == "low", "the Desk's options for a session take the picks")
    let exportTask = try deskOf(add("Tighten the highlights export", place: "loose")).incoming[0]
    exporting.isRunning = true
    let busyAgent = call("POST", "/v1/desk/\(exportTask.id)/start", try encode(Companion.DeskStartRequest(agent: "codex", model: "gpt-6.1-sol", continueChat: exporting.id)))
    try check(busyAgent.status == 409 && exporting.record.backend == .claude && desk.requests.contains { $0.id == exportTask.id } && sent.last?.chat != exporting.id,
              "working: another agent waits (409), nothing changes or is sent")
    let switched = call("POST", "/v1/desk/\(exportTask.id)/start", try encode(Companion.DeskStartRequest(agent: "claude", model: "sonnet", effort: "high", continueChat: exporting.id)))
    try check(switched.status == 200 && exporting.record.model == "sonnet" && exporting.record.effort == "high" && sent.last?.chat == exporting.id && sentOn.last == "claude sonnet high",
              "continue with a model: the session switches to it before the request is sent (\(sentOn.last ?? ""))")
    try check(desk.openTask(for: exporting.id)?.id == exportTask.id && runtime.sessions.count == before + 1, "linked to it; nothing new starts")
    exporting.isRunning = false
    try desk.unlink(exportTask.id); try desk.ignore(exportTask.id)
    let idle = try runtime.insert(record("Highlights import", items: [DisplayItem(kind: .user, text: "Import them"), DisplayItem(kind: .assistant, text: "Imported.", phase: .final)]))
    let importTask = try deskOf(add("Speed up the highlights import", place: "loose")).incoming[0]
    let toCodex = call("POST", "/v1/desk/\(importTask.id)/start", try encode(Companion.DeskStartRequest(agent: "codex", model: "gpt-6.1-sol", continueChat: idle.id)))
    try check(toCodex.status == 200 && idle.record.backend == .codex && idle.record.codex?.model == "gpt-6.1-sol" && sentOn.last == "codex gpt-6.1-sol "
              && idle.record.pendingHandoff != nil, "between replies, another agent: switched (caught up), then sent (\(sentOn.last ?? ""))")
    try desk.unlink(importTask.id); try desk.ignore(importTask.id)
    let sessionCount = runtime.sessions.count
    try check(call("POST", "/v1/desk/\(close.id)/start", try encode(Companion.DeskStartRequest(continueChat: UUID()))).status == 404
              && desk.requests.contains { $0.id == close.id } && runtime.sessions.count == sessionCount, "continuing a session that's gone: refused, and kept")
    // The model chosen: applied before the first message.
    let picked = call("POST", "/v1/desk/\(close.id)/start", try encode(Companion.DeskStartRequest(place: DeskStore.loose, agent: "claude", model: "sonnet", effort: "high")))
    let pickedChat = runtime.session(try Companion.decoder.decode(Companion.ChatDetail.self, from: picked.body).summary.id)
    try check(picked.status == 200 && pickedChat?.record.backend == .claude && pickedChat?.record.model == "sonnet" && pickedChat?.record.effort == "high",
              "start with a model: the new session runs it, at the effort chosen")
    let codexPick = try deskOf(add("Rename the export menu", place: "loose")).incoming[0]
    let codexChat = runtime.session(try Companion.decoder.decode(Companion.ChatDetail.self, from: call("POST", "/v1/desk/\(codexPick.id)/start",
        try encode(Companion.DeskStartRequest(agent: "codex", model: "gpt-6.1-sol"))).body).summary.id)
    try check(codexChat?.record.backend == .codex && codexChat?.record.codex?.model == "gpt-6.1-sol", "and Codex's model for a Codex session")
    // An older phone's body, without the new fields, still starts where proposed.
    let oldBody = try deskOf(add("Plan the archery banner print run", place: "USA Archery")).incoming[0]
    let oldStart = call("POST", "/v1/desk/\(oldBody.id)/start", Data(#"{"agent":"claude"}"#.utf8))
    try check(oldStart.status == 200 && runtime.session(try Companion.decoder.decode(Companion.ChatDetail.self, from: oldStart.body).summary.id)?.record.studioID == archery.id,
              "a start without the new fields is unchanged")
    // New chat options for a project's Sidechat, as the start step shows them.
    let projectOptions = try Companion.decoder.decode(Companion.ChatOptions.self, from: call("GET", "/v1/new-chat-options", query: ["project": dogear.id.uuidString]).body)
    try check(projectOptions.backend == dogear.record.backend.rawValue, "new chat options for a project: its Sidechat's agent")
    try check(try desk.options(for: .init(kind: "project", id: dogear.id, name: "Dogear"), picks: .init(backend: "codex")).backend == "codex", "the Desk's options take the picks")
    try check(runtime.sessions.allSatisfy { $0.claudeProcess == nil } && !CodexAppServer.shared.isRunning, "no agent started by continuing or picking a model")

    // Claude's connector: propose_work puts work on the Desk from Claude.
    let (proposed, failed) = await ConnectorTools.call("propose_work", arguments: ["text": "Draft the archery fall camp flyers, banners and homepage copy", "note": "Camp starts in October"], token: token)
    try check(!failed && proposed.contains("Studio USA Archery") && desk.requests.first?.source == "claude" && desk.requests.first?.note == "Camp starts in October",
              "propose_work: on the Desk from Claude, with the place it fits: \(proposed)")
    let (nowhereText, nowhereFailed) = await ConnectorTools.call("propose_work", arguments: ["text": "Something", "place": "Nowhere"], token: token)
    try check(nowhereFailed && nowhereText.contains("Places:") && nowhereText.contains("Project Dogear"), "propose_work to an unknown place lists the real ones")
    }

    func runSocketAndSources() async throws {
    // The service socket: the app does everything, an agent looks and proposes; desk.changed.
    self.socketTodo = try desk.add(.init(text: "Print the camp email", place: "loose"))
    self.wrapUpLater = try runtime.insert(record("Camp email", items: [DisplayItem(kind: .user, text: "Write it"), DisplayItem(kind: .assistant, text: "Written.", phase: .final)]))
    self.socket = RuntimeServer(runtime: runtime)
    try socket.start()
    desk.onChange = { [weak self] in self?.runtime.publishUIRequest("desk.changed", payload: (try? JSON.value($0)) ?? .null) }
    self.ui = RuntimeClient(socketName: "daemon.sock")
    self.agent = RuntimeClient(socketName: "daemon.sock")
    self.changes = []
    ui.onEvent = { [weak self] event in if event.kind == "desk.changed", let desk = try? event.payload?.decode(Companion.Desk.self) { self?.changes.append(desk) } }
    ui.start(role: "ui"); agent.start(role: "agent")
    try await wait("both connect") { ui.connected && agent.connected }
    let got = try await agent.request("desk", body: ["action": "get"]).decode(Companion.Desk.self)
    try check(got.revision == desk.revision && got.incoming == desk.requests, "socket get: the Desk")
    let socketPlaces = try await agent.request("desk", body: ["action": "places"]).decode([Companion.DeskPlace].self)
    try check(socketPlaces == desk.places(), "socket places")
    let socketThreads = try await agent.request("desk", body: ["action": "threads", "id": .string(unrelated.id.uuidString),
                                                               "place": try .value(Companion.DeskPlace(kind: "studio", id: archery.id, name: "USA Archery"))])
    try check((try socketThreads.decode([Companion.DeskThread].self)) == (try desk.threads(for: unrelated.id, place: .init(kind: "studio", id: archery.id, name: "USA Archery"))),
              "socket threads, in the place given (an agent may look)")
    let socketOptions = try await ui.request("desk", body: ["action": "options", "place": try .value(DeskStore.loose), "picks": ["backend": "codex"]]).decode(Companion.ChatOptions.self)
    try check(socketOptions.backend == "codex", "socket options: a new session's, with the picks")
    let socketChatOptions = try await ui.request("desk", body: ["action": "options", "place": try .value(DeskStore.loose), "chat": .string(dogear.id.uuidString),
                                                                "picks": ["effort": "high"]]).decode(Companion.ChatOptions.self)
    try check(socketChatOptions.model == dogear.record.model && socketChatOptions.effort == "high" && dogear.record.effort == "medium",
              "socket options with chat: as that session would run, untouched")
    let fromAgent = try await agent.request("desk", body: ["action": "add", "text": "Tidy the PlayCase Arcade level list for TestFlight", "source": "you"]).decode(Companion.Desk.self)
    try check(fromAgent.incoming[0].source == "claude" && fromAgent.incoming[0].proposed?.id == playcase.id, "an agent's add is from Claude, never from you")
    try await wait("desk.changed after the add") { changes.contains { $0.incoming.first?.id == fromAgent.incoming[0].id } }
    try check(true, "the app hears desk.changed, with the Desk")
    for action in ["start", "ignore"] {
        do { _ = try await agent.request("desk", body: ["action": .string(action), "id": .string(fromAgent.incoming[0].id.uuidString)]); try check(false, "an agent may not \(action)") }
        catch { try check(error.localizedDescription == "permission_denied", "an agent may not \(action)") }
    }
    let addID = UUID().uuidString
    let note: JSON = ["action": "add", "text": "Write the camp email", "place": "USA Archery", "note": "Shelby asked"]
    let uiAdd = try await ui.request("desk", body: note, id: addID).decode(Companion.Desk.self)
    let uiAgain = try await ui.request("desk", body: note, id: addID).decode(Companion.Desk.self)
    try check(uiAdd.incoming[0].source == "you" && uiAgain.incoming == uiAdd.incoming && desk.requests.filter { $0.text == "Write the camp email" }.count == 1,
              "the app's add is from you; a retried request ID is answered once")
    let viaSocket = try await ui.request("desk", body: ["action": "start", "id": .string(fromAgent.incoming[0].id.uuidString)]).decode(Companion.ChatDetail.self)
    try check(runtime.session(viaSocket.summary.id)?.record.studioID == playcase.id && sent.last?.chat == viaSocket.summary.id, "socket start: a ChatDetail of the new session")
    let elsewhere = try await ui.request("desk", body: ["action": "start", "id": .string(uiAdd.incoming[0].id.uuidString),
                                                         "place": try .value(Companion.DeskPlace(kind: "project", id: dogear.id, name: "Dogear"))]).decode(Companion.ChatDetail.self)
    try check(runtime.session(elsewhere.summary.id)?.record.sidechatOf == dogear.id, "socket start with another place")
    // Renamed as it starts: the task and its new thread take the name.
    let renameMe = try await ui.request("desk", body: ["action": "add", "text": "A very long wordy request about the banner", "place": "USA Archery"]).decode(Companion.Desk.self)
    let renameID = renameMe.incoming.first { $0.text == "A very long wordy request about the banner" }!.id
    let renamed = try await ui.request("desk", body: ["action": "start", "id": .string(renameID.uuidString), "title": "Banner resize"]).decode(Companion.ChatDetail.self)
    try check(desk.tasks.first { $0.id == renameID }?.text == "Banner resize" && runtime.session(renamed.summary.id)?.title == "Banner resize",
              "a name given at Start renames the task and its new thread")
    let afterIgnore = try await ui.request("desk", body: ["action": "ignore", "id": .string(retried.id.uuidString)]).decode(Companion.Desk.self)
    try check(!afterIgnore.incoming.contains { $0.id == retried.id }, "socket ignore")
    do { _ = try await ui.request("desk", body: ["action": "ignore", "id": .string(retried.id.uuidString)]); try check(false, "ignoring a gone request fails") }
    catch { try check(error.localizedDescription == "That request is gone.", "ignoring a gone request says so") }
    // Review: what a finished reply made or points to (files that exist, images, web links), at most six.
    let reviewFolder = NSTemporaryDirectory() + "desk-review-\(UUID().uuidString)"
    try FileManager.default.createDirectory(atPath: reviewFolder, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: reviewFolder + "/banner.png", contents: Data([0x89, 0x50, 0x4E, 0x47]))
    FileManager.default.createFile(atPath: reviewFolder + "/notes.pdf", contents: Data("%PDF".utf8))
    var reviewReply = DisplayItem(kind: .assistant, text: "Done: `\(reviewFolder)/banner.png` and `\(reviewFolder)/notes.pdf`, published at https://snippets.shelbyklein.com/x/page.html; task https://app.clickup.com/t/86abc. Missing `\(reviewFolder)/gone.txt`.")
    reviewReply.phase = .final
    let reviewAssets = DeskStore.assets(of: reviewReply, folder: reviewFolder)
    try check(reviewAssets.map(\.kind) == ["image", "file", "link", "link"] && reviewAssets[0].title == "banner.png" && reviewAssets[3].url == "https://app.clickup.com/t/86abc"
              && !reviewAssets.contains { $0.title == "gone.txt" },
              "Review: a reply's images, files and links, in order; a missing file left out (\(reviewAssets.map(\.title)))")
    // Sources (plans/source-linked-tasks.md): ClickUp and email tasks know where they came from;
    // an agent reports what the source says; the card warns where the board disagrees.
    try check(DeskOriginRules.parse("clickup:86abc")?.id == "86abc" && DeskOriginRules.parse("https://app.clickup.com/t/9011/CAMP-12")?.id == "CAMP-12"
              && DeskOriginRules.parse("email:<m1@x>")?.kind == "email" && DeskOriginRules.parse("slack:1") == nil, "source references parse")
    let fromClickUp = try await agent.request("desk", body: ["action": "add", "text": "Update the camp schedule", "origin": "clickup:86camp", "originTitle": "Camp schedule"]).decode(Companion.Desk.self)
    let clickTask = fromClickUp.incoming.first { $0.text == "Update the camp schedule" }!
    try check(clickTask.origin?.kind == "clickup" && clickTask.origin?.id == "86camp" && clickTask.origin?.title == "Camp schedule" && clickTask.check == nil,
              "an agent adds a ClickUp task with its source; nothing reported yet, no warning")
    let noted = try await agent.request("desk", body: ["action": "add", "text": "Fix the footer", "note": "From https://app.clickup.com/t/86foot today"]).decode(Companion.Desk.self)
    try check(noted.incoming.first { $0.text == "Fix the footer" }?.origin?.id == "86foot", "a ClickUp link in the note is its source")
    let closedThere = try await agent.request("desk", body: ["action": "origin", "ref": "clickup:86CAMP", "status": "complete"]).decode(Companion.Desk.self)
    let warned = closedThere.incoming.first { $0.id == clickTask.id }
    try check(warned?.origin?.status == "complete" && warned?.check?.warning == "ClickUp says Complete" && warned?.check?.match == "done" && warned?.check?.writeBack == nil,
              "ClickUp closed while ours is to do: warns, offers moving to match (\(warned?.check?.warning ?? "none"))")
    do { _ = try await agent.request("desk", body: ["action": "origin", "ref": "clickup:nope", "status": "complete"]); try check(false, "an unknown source is refused") }
    catch { try check(error.localizedDescription.contains("No task"), "a source no task has is refused") }
    let doneHere = try await ui.request("desk", body: ["action": "markDone", "id": .string(clickTask.id.uuidString)]).decode(Companion.Desk.self)
    try check(doneHere.done?.first { $0.task == clickTask.id }?.check == nil, "marked done to match: the warning goes")
    _ = try await agent.request("desk", body: ["action": "origin", "ref": "clickup:86camp", "status": "in progress"])
    let doneDisagrees = DeskStore.shared.snapshot().done?.first { $0.task == clickTask.id }?.check
    try check(doneDisagrees?.warning == "ClickUp still says In progress" && doneDisagrees?.writeBack == "Mark the ClickUp task complete",
              "ours Done, ClickUp in progress: warns and offers to mark it complete there")
    // Write-back: only Shelby's tap (the app), never an agent; it asks an agent in a new session
    // (the task has no open thread) to make the change with its connector, naming the task.
    do { _ = try await agent.request("desk", body: ["action": "writeBack", "id": .string(clickTask.id.uuidString)]); try check(false, "an agent can't write back") }
    catch { try check(error.localizedDescription.contains("permission_denied"), "an agent can't ask for a write-back") }
    let sentBefore = sent.count
    let wrote = try await ui.request("desk", body: ["action": "writeBack", "id": .string(clickTask.id.uuidString)]).decode(Companion.ChatDetail.self)
    try check(sent.count == sentBefore + 1 && sent.last?.chat == wrote.summary.id && sent.last?.text.hasPrefix("Mark the ClickUp task complete") == true
              && sent.last?.text.contains("desk source clickup:86camp") == true && wrote.summary.title == "Mark the ClickUp task complete",
              "write-back: a new session asks an agent to mark the ClickUp task complete, and to report it")
    _ = try await agent.request("desk", body: ["action": "origin", "ref": "clickup:86camp", "status": "complete"])
    do { _ = try await ui.request("desk", body: ["action": "writeBack", "id": .string(clickTask.id.uuidString)]); try check(false, "nothing to write back") }
    catch { try check(error.localizedDescription.contains("agrees"), "once the source agrees, there's nothing to write back") }
    // Per-task Sync: only Shelby's tap (UI), never an agent; checks ClickUp and Outlook (including
    // Sent Items) just for that task, read-only, into its active thread or a fresh Sync session.
    do { _ = try await agent.request("desk", body: ["action": "sync", "id": .string(clickTask.id.uuidString)]); try check(false, "an agent can't trigger task sync") }
    catch { try check(error.localizedDescription.contains("permission_denied"), "an agent can't trigger per-task sync") }
    let syncBefore = sent.count
    let syncedUnlinked = try await ui.request("desk", body: ["action": "sync", "id": .string(clickTask.id.uuidString)]).decode(Companion.ChatDetail.self)
    try check(sent.count == syncBefore + 1 && sent.last?.chat == syncedUnlinked.summary.id
              && syncedUnlinked.summary.title.hasPrefix("Sync:")
              && sent.last?.text.contains("Check ONLY this task") == true
              && sent.last?.text.contains("Sent Items") == true
              && sent.last?.text.contains("clickup:86camp") == true
              && sent.last?.text.contains(clickTask.id.uuidString) == true,
              "sync on an unlinked task opens a focused read-only ClickUp/Outlook check naming the task and source")
    let heldSyncDesk = try await agent.request("desk", body: ["action": "add", "text": "Check Pan Am Jerseys approval", "note": "Waiting on Allison"]).decode(Companion.Desk.self)
    let heldSyncTask = heldSyncDesk.incoming.first { $0.text == "Check Pan Am Jerseys approval" }!
    let heldSyncSession = try await ui.request("desk", body: ["action": "start", "id": .string(heldSyncTask.id.uuidString), "place": ["kind": "loose", "name": "Loose session"]]).decode(Companion.ChatDetail.self)
    _ = try await ui.request("desk", body: ["action": "hold", "id": .string(heldSyncTask.id.uuidString), "reason": "response"])
    let syncedHeld = try await ui.request("desk", body: ["action": "sync", "id": .string(heldSyncTask.id.uuidString)]).decode(Companion.ChatDetail.self)
    try check(syncedHeld.summary.id == heldSyncSession.summary.id
              && sent.last?.chat == heldSyncSession.summary.id
              && sent.last?.text.contains("Waiting for response") == true
              && sent.last?.text.contains("--resume") == true,
              "sync on a linked held task runs directly in its thread with --resume guidance")
    _ = try await ui.request("desk", body: ["action": "resume", "id": .string(heldSyncTask.id.uuidString)])
    _ = try await ui.request("desk", body: ["action": "complete", "chatID": .string(heldSyncSession.summary.id.uuidString)])
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let open = Companion.DeskOrigin(kind: "clickup", id: "1", status: "to do")
    try check(DeskOriginRules.check(open, column: .working, since: t0)?.writeBack == "Set ClickUp to In progress"
              && DeskOriginRules.check(open, column: .todo, since: t0) == nil, "working while ClickUp says To do: offers In progress; to do agrees")
    var mail = Companion.DeskOrigin(kind: "email", id: "m1", status: "new reply", replyFrom: "Lauren", replyAt: t0 + 60)
    try check(DeskOriginRules.check(mail, column: .review, since: t0)?.warning == "New reply from Lauren since this was ready for review"
              && DeskOriginRules.check(mail, column: .review, since: t0)?.writeBack == "Draft the reply to Lauren", "an email reply after Review: warns, offers a draft")
    try check(DeskOriginRules.check(mail, column: .review, since: t0 + 120) == nil, "a reply from before it reached Review isn't news")
    mail.status = "answered"
    try check(DeskOriginRules.check(mail, column: .done, since: t0) == nil, "answered: no warning")
    let mailURL = "https://outlook.office.com/mail/deeplink/read/verified-message"
    let mailAdd = try await agent.request("desk", body: ["action": "add", "text": "Answer Lauren about the clinic", "origin": "email:<abc@mail>", "originURL": .string(mailURL), "originTitle": "Clinic dates"]).decode(Companion.Desk.self)
    let mailTask = mailAdd.incoming.first { $0.text == "Answer Lauren about the clinic" }!
    try check(mailTask.origin?.url == mailURL && mailTask.origin?.title == "Clinic dates", "email import preserves its original link and subject for Mac and phone cards")
    for badURL in ["file:///etc/hosts", "javascript:alert(1)", "https://user:password@example.com/message"] {
        do { _ = try await agent.request("desk", body: ["action": "origin", "ref": "email:<abc@mail>", "status": "checked", "url": .string(badURL)]); try check(false, "unsafe source link is refused") }
        catch { try check(error.localizedDescription.contains("http or https"), "unsafe source link is refused") }
    }
    let legacyMail = try await agent.request("desk", body: ["action": "add", "text": "Imported email missing its source", "confidence": "no", "reason": "Needs source details"]).decode(Companion.Desk.self)
    let legacyID = legacyMail.incoming.first { $0.text == "Imported email missing its source" }!.id
    _ = try await agent.request("desk", body: ["action": "origin", "ref": "email:<abc@mail>", "task": .string(legacyID.uuidString), "status": "checked", "url": "https://outlook.office.com/mail/deeplink/read/recovered-message"])
    let linkedMail = DeskStore.shared.snapshot().incoming
    try check(linkedMail.first { $0.id == legacyID }?.origin?.url?.hasSuffix("recovered-message") == true
              && linkedMail.first { $0.id == mailTask.id }?.origin?.url == mailURL,
              "recovering one task's source link leaves other tasks with the same source unchanged")
    _ = try await ui.request("desk", body: ["action": "ignore", "id": .string(legacyID.uuidString)])
    _ = try await agent.request("desk", body: ["action": "origin", "ref": "email:<abc@mail>", "status": "new reply", "replyFrom": "Lauren"])
    let mailCard = DeskStore.shared.snapshot().incoming.first { $0.id == mailTask.id }
    try check(mailCard?.origin?.replyFrom == "Lauren" && mailCard?.check?.warning == "New reply from Lauren", "an email task: a new reply warns on its card")
    _ = try await ui.request("desk", body: ["action": "reopen", "chatID": .string(clickTask.id.uuidString)])
    for id in [clickTask.id, mailTask.id, noted.incoming.first { $0.text == "Fix the footer" }!.id] { _ = try await ui.request("desk", body: ["action": "ignore", "id": .string(id.uuidString)]) }
    // Intake identity is enforced against stored tasks, including cards outside visible limits.
    let dedupFile = root.appendingPathComponent("dedup.json")
    var stored: [DeskStore.TaskRecord] = []
    for (index, state) in ["todo", "working", "needsYou", "review", "silenced", "done", "hiddenReview"].enumerated() {
        let origin = Companion.DeskOrigin(kind: "clickup", id: "86dedup\(index)")
        var task = DeskStore.TaskRecord(.init(id: UUID(), text: "Original \(state)", source: "codex", createdAt: Date(), proposed: DeskStore.loose,
                                             note: "Keep this note", origin: origin,
                                             confidence: .init(canRunAlone: false, reason: "Needs Shelby", by: "codex", at: Date())))
        if state != "todo" {
            var r = record("Intake \(state)", items: reply(state == "needsYou" ? "Which version should I use?" : "Finished.", daysAgo: state == "hiddenReview" ? 8 : 0))
            if state == "done" { r.archivedAt = Date() }
            let chat = try runtime.insert(r)
            if state == "working" { chat.isRunning = true }
            task.chatID = chat.id; task.linkedAt = Date()
            if state == "done" { task.completedAt = Date() }
        }
        stored.append(task)
    }
    // Fill Review past its display limit; the older task still belongs to the inventory.
    for index in 0...DeskStore.readyLimit {
        let chat = try runtime.insert(record("Review filler \(index)", items: reply("Done.")))
        var task = DeskStore.TaskRecord(.init(id: UUID(), text: "Filler \(index)", source: "codex", createdAt: Date(), proposed: DeskStore.loose))
        task.chatID = chat.id
        stored.append(task)
    }
    let oldest = try runtime.insert(record("ClickUp comment", items: reply("```draft\nPlease review.\n```", daysAgo: 20)))
    var oldDraft = DeskStore.TaskRecord(.init(id: UUID(), text: "Draft", source: "codex", createdAt: Date(), proposed: DeskStore.loose))
    oldDraft.chatID = oldest.id
    stored.append(oldDraft)
    let silencedTask = stored[4]
    let quietChat = runtime.session(silencedTask.chatID!)!
    let silence = DeskStore.Silence(chatID: quietChat.id, itemID: quietChat.record.items.last!.id, kind: "ready", text: "Finished.", silencedAt: Date())
    let savedInventory: JSON = ["revision": 10, "requests": [], "tasks": try .value(stored), "silences": try .value([silence])]
    try savedInventory.encoded().write(to: dedupFile)
    let inventoryStore = DeskStore(file: dedupFile)
    inventoryStore.autoStartOverride = false
    var scoreCalls = 0
    inventoryStore.scoreTask = { _, _ in scoreCalls += 1; return nil }
    let beforeInventory = inventoryStore.snapshot()
    try check(beforeInventory.ready?.contains { $0.task == oldDraft.id && $0.draftTitle != nil } == true,
              "a draft waiting for review remains visible beyond the usual Ready limit")
    let beforeRecords = inventoryStore.tasks
    try check(beforeInventory.working.contains { $0.task == stored[1].id }
              && beforeInventory.needsYou.contains { $0.task == stored[2].id }
              && beforeInventory.done?.contains { $0.task == stored[5].id } == true
              && beforeInventory.ready?.contains { $0.task == stored[4].id || $0.task == stored[6].id } == false,
              "dedup fixture covers working, needs-you, done, silenced and capped-out Review")
    for (index, task) in stored.prefix(7).enumerated() {
        let reused = try inventoryStore.add(.init(text: "Changed title \(index)", place: "USA Archery", origin: "https://app.clickup.com/t/86DEDUP\(index)",
                                                  confidence: "yes", reason: "New import must not rescore"))
        try check(reused.id == task.id && reused.text == task.text, "intake reuses \(index) across lifecycle states despite changed title/place/confidence")
    }
    try check(inventoryStore.tasks == beforeRecords && inventoryStore.snapshot().revision == beforeInventory.revision && scoreCalls == 0,
              "duplicate imports preserve every record, board state and revision without scoring or auto-start")
    let inventoryJSON = try inventoryStore.operation(["action": "get"], agent: true)
    try check(inventoryJSON["tasks"]?.array?.count == stored.count && inventoryJSON["tasks"]?.array?.contains { $0["origin"]?["id"]?.string == "86dedup6" } == true,
              "agent inventory includes Review tasks omitted from visible board")
    let reloadedInventory = DeskStore(file: dedupFile)
    reloadedInventory.autoStartOverride = false
    try check(try reloadedInventory.add(.init(text: "Reimport after reload", origin: "clickup:86dedup6")).id == stored[6].id,
              "identity prevention survives a saved inventory reload")
    let distinct = try inventoryStore.add(.init(text: stored[0].text, place: "loose", origin: "email:DifferentMessage", confidence: "no", reason: "Needs Shelby"))
    try check(distinct.id != stored[0].id, "identical titles from different sources remain separate")
    let mailRepeat = try inventoryStore.add(.init(text: "Changed mail title", origin: "outlook:DifferentMessage"))
    let caseSensitive = try inventoryStore.add(.init(text: "Other message", origin: "email:differentmessage", confidence: "no", reason: "Needs Shelby"))
    try check(mailRepeat.id == distinct.id && caseSensitive.id != distinct.id, "email aliases reuse opaque exact IDs without conflating case-sensitive message IDs")
    let legacy = try inventoryStore.add(.init(text: "Legacy   work", place: "loose", note: "Sender subject date", confidence: "no", reason: "Needs Shelby"))
    try check(try inventoryStore.add(.init(text: " legacy work ", place: "loose", note: "Sender subject date")).id == legacy.id,
              "source-less legacy work uses normalized exact text and matching context")
    try check(try inventoryStore.add(.init(text: "Legacy work", place: "USA Archery", note: "Sender subject date", confidence: "no", reason: "Needs Shelby")).id != legacy.id,
              "same legacy title in a different place stays separate")
    try check(try inventoryStore.add(.init(text: "Legacy work", place: "loose", note: "Different sender/date", confidence: "no", reason: "Needs Shelby")).id != legacy.id,
              "same legacy title with different provenance stays separate")
    let reusedReply = try await agent.request("desk", body: ["action": "add", "text": "Socket repeated source", "origin": "email:socket-dedup", "confidence": "no", "reason": "Needs Shelby"])
    let secondReply = try await agent.request("desk", body: ["action": "add", "text": "Reworded socket source", "origin": "email:socket-dedup"])
    try check(reusedReply["addition"]?["created"]?.bool == true && secondReply["addition"]?["created"]?.bool == false
              && reusedReply["addition"]?["id"] == secondReply["addition"]?["id"], "socket reports created versus reused with the same task ID")
    try desk.ignore(UUID(uuidString: secondReply["addition"]!["id"]!.string!)!)
    }

    func runConfidenceAndSocketTasks() async throws {
    // Confidence (plans/desk-confidence.md): scored Yes/No with a reason when added; Yes with a
    // place starts by itself, two at a time; No, no place, or a disagreeing source waits.
    let parsed = DeskStore.parseScore("Sure: {\"canRunAlone\": false, \"reason\": \"Needs your pick between the two marks\"}", at: Date())
    try check(parsed?.canRunAlone == false && parsed?.reason == "Needs your pick between the two marks" && parsed?.by == "quick pass"
              && DeskStore.parseScore("no json", at: Date()) == nil, "the quick pass's JSON answer is read; anything else is no score")
    do { _ = try await agent.request("desk", body: ["action": "add", "text": "Resize the proofs", "confidence": "yes"]); try check(false, "a score needs a reason") }
    catch { try check(error.localizedDescription.contains("reason"), "a confidence without a reason is refused") }
    let sentBeforeAuto = sent.count
    let scoredNo = try await agent.request("desk", body: ["action": "add", "text": "Pick the camp logo direction", "place": "USA Archery",
                                                         "confidence": "no", "reason": "Needs your pick between the two directions"]).decode(Companion.Desk.self)
    let noTask = scoredNo.incoming.first { $0.text == "Pick the camp logo direction" }!
    try check(noTask.confidence == .init(canRunAlone: false, reason: "Needs your pick between the two directions", by: "claude", at: noTask.confidence?.at),
              "an agent's No, with its reason, shows on the card")
    desk.autoStartOverride = true
    let yesBody: JSON = ["action": "add", "text": "Resize the 12 banner proofs to 1080 square", "place": "USA Archery", "confidence": "yes",
                         "reason": "Files are in the Studio folder; nothing leaves the Mac"]
    _ = try await agent.request("desk", body: yesBody)
    let autoTask = desk.tasks.first { $0.text == "Resize the 12 banner proofs to 1080 square" }!
    try check(autoTask.autoStarted == true && autoTask.chatID != nil && sent.count == sentBeforeAuto + 1
              && sent.last?.text.hasPrefix("[Started automatically from the Desk") == true && sent.last?.text.contains("stop and ask") == true,
              "Yes with a place: started by itself, told to stop and ask at anything the rubric names")
    try check(desk.tasks.first { $0.id == noTask.id }?.chatID == nil, "No waits in To do")
    try check(DeskStore.shared.snapshot().working.contains { $0.task == autoTask.id && $0.autoStarted == true }
              || DeskStore.shared.snapshot().ready?.contains { $0.task == autoTask.id && $0.autoStarted == true } == true,
              "its card says it started automatically")
    _ = try await agent.request("desk", body: ["action": "add", "text": "Rename the proof files", "confidence": "yes", "reason": "Plain renames", "place": "loose"])
    let looseTask = desk.tasks.first { $0.text == "Rename the proof files" }!
    try check(looseTask.autoStarted == true, "a loose session counts as a place")
    // A third waits for a slot: two auto-started ones are working.
    for id in [autoTask.chatID!, looseTask.chatID!] { runtime.session(id)?.isRunning = true }
    _ = try await agent.request("desk", body: ["action": "add", "text": "Export the proofs as PDF", "place": "USA Archery", "confidence": "yes", "reason": "One export in the Studio"])
    let third = desk.tasks.first { $0.text == "Export the proofs as PDF" }!
    try check(third.chatID == nil, "a third Yes waits while two auto-started tasks work")
    for id in [autoTask.chatID!, looseTask.chatID!] { runtime.session(id)?.isRunning = false }
    desk.autoStartWaiting()
    try check(desk.tasks.first { $0.id == third.id }?.autoStarted == true, "and starts once a slot frees")
    // The quick pass scores what nobody scored; its Yes starts it too.
    quickScores["Tidy the proof folder names"] = .init(canRunAlone: true, reason: "Plain renames inside the Studio", by: "quick pass")
    _ = try await ui.request("desk", body: ["action": "add", "text": "Tidy the proof folder names", "place": "USA Archery"])
    try await wait("the quick pass scored it") { desk.tasks.first { $0.text == "Tidy the proof folder names" }?.confidence != nil }
    try check(desk.tasks.first { $0.text == "Tidy the proof folder names" }?.confidence?.by == "quick pass", "your own task gets the quick pass's score")
    // No place, or auto-start off: scored, but nothing starts.
    _ = try await agent.request("desk", body: ["action": "add", "text": "Something with nowhere to go", "confidence": "yes", "reason": "Simple"])
    try check(desk.tasks.first { $0.text == "Something with nowhere to go" }?.chatID == nil, "a Yes with no place waits")
    desk.autoStartOverride = false
    _ = try await agent.request("desk", body: ["action": "add", "text": "Compress the hero images", "place": "USA Archery", "confidence": "yes", "reason": "Local files only"])
    try check(desk.tasks.first { $0.text == "Compress the hero images" }?.chatID == nil, "with auto-start off, scores show and nothing starts")
    for text in ["Pick the camp logo direction", "Something with nowhere to go", "Compress the hero images"] {
        if let id = desk.tasks.first(where: { $0.text == text })?.id { _ = try await ui.request("desk", body: ["action": "ignore", "id": .string(id.uuidString)]) }
    }
    for text in ["Resize the 12 banner proofs to 1080 square", "Rename the proof files", "Export the proofs as PDF", "Tidy the proof folder names"] {
        if let id = desk.tasks.first(where: { $0.text == text })?.id {
            _ = try await ui.request("desk", body: ["action": "unlink", "id": .string(id.uuidString)])
            _ = try await ui.request("desk", body: ["action": "ignore", "id": .string(id.uuidString)])
        }
    }
    // Confidence is about preparation. The fixture scorer stands in for the quick model;
    // the outbound approval must survive through the actual auto-started first message.
    let prepareTitle = "Prepare the supplied website policy correction"
    let approvalNote = "Replacement copy is supplied. Publication and follow-up require Shelby's approval."
    quickScores[prepareTitle] = .init(canRunAlone: true, reason: "The source copy and place are clear; prepare the correction for review", by: "quick pass")
    desk.autoStartOverride = true
    _ = try await ui.request("desk", body: ["action": "add", "text": .string(prepareTitle), "place": "USA Archery", "note": .string(approvalNote)])
    try await wait("clear preparation is scored and starts") { desk.tasks.first { $0.text == prepareTitle }?.autoStarted == true }
    let preparation = desk.tasks.first { $0.text == prepareTitle }!
    let preparationMessage = sent.first { $0.chat == preparation.chatID }?.text ?? ""
    try check(preparation.confidence?.canRunAlone == true && preparationMessage.contains(approvalNote),
              "clear preparation can auto-start while preserving its final publication approval requirement")
    try check(preparationMessage.contains("Prepare a useful, reviewable result first")
              && preparationMessage.contains("before sending, publishing, changing ClickUp or any other outbound action, stop and ask for approval")
              && preparationMessage.contains("High confidence is not authorization"),
              "automatic preparation produces reviewable work and explicitly stops before outbound execution")
    let missingTitle = "Prepare a policy correction without its replacement copy"
    quickScores[missingTitle] = .init(canRunAlone: false, reason: "The replacement policy is missing; preparation cannot proceed", by: "quick pass")
    _ = try await ui.request("desk", body: ["action": "add", "text": .string(missingTitle), "place": "USA Archery"])
    try await wait("missing preparation input is scored") { desk.tasks.first { $0.text == missingTitle }?.confidence != nil }
    try check(desk.tasks.first { $0.text == missingTitle }?.chatID == nil,
              "a real blocker to preparation still waits even when final approval is a separate gate")
    desk.autoStartOverride = false
    _ = try await ui.request("desk", body: ["action": "unlink", "id": .string(preparation.id.uuidString)])
    _ = try await ui.request("desk", body: ["action": "ignore", "id": .string(preparation.id.uuidString)])
    if let missing = desk.tasks.first(where: { $0.text == missingTitle }) {
        _ = try await ui.request("desk", body: ["action": "ignore", "id": .string(missing.id.uuidString)])
    }
    // Mark done: done outside Chatterbox, straight to Done with no thread; an agent may not; Reopen sends it back.
    let doneLater = try await ui.request("desk", body: ["action": "add", "text": "Call the venue about parking"]).decode(Companion.Desk.self)
    let doneTask = doneLater.incoming.first { $0.text == "Call the venue about parking" }!
    do { _ = try await agent.request("desk", body: ["action": "markDone", "id": .string(doneTask.id.uuidString)]); try check(false, "an agent can't mark a task done") }
    catch { try check(error.localizedDescription.contains("permission_denied"), "an agent can't mark a task done") }
    let afterDone = try await ui.request("desk", body: ["action": "markDone", "id": .string(doneTask.id.uuidString)]).decode(Companion.Desk.self)
    try check(!afterDone.incoming.contains { $0.id == doneTask.id } && afterDone.done?.contains { $0.id == doneTask.id && $0.task == doneTask.id && $0.title == "Call the venue about parking" } == true,
              "mark done: off To do, into Done without a thread")
    let backToDo = try await ui.request("desk", body: ["action": "reopen", "chatID": .string(doneTask.id.uuidString)]).decode(Companion.Desk.self)
    try check(backToDo.incoming.contains { $0.id == doneTask.id } && backToDo.done?.contains { $0.id == doneTask.id } != true, "reopen: back to To do")
    _ = try await ui.request("desk", body: ["action": "ignore", "id": .string(doneTask.id.uuidString)])
    // Tasks over the socket: the app may make, link and unlink them; an agent may not.
    let taskBody: JSON = ["action": "makeTask", "chatID": .string(wrapUpLater.id.uuidString), "text": "Wrap the camp email"]
    for body in [taskBody, ["action": "link", "id": .string(socketTodo.id.uuidString), "chatID": .string(wrapUpLater.id.uuidString)] as JSON,
                 ["action": "unlink", "id": .string(socketTodo.id.uuidString)] as JSON] {
        do { _ = try await agent.request("desk", body: body); try check(false, "an agent may not \(body["action"]?.string ?? "")") }
        catch { try check(error.localizedDescription == "permission_denied", "an agent may not \(body["action"]?.string ?? "")") }
    }
    let socketTask = try await ui.request("desk", body: taskBody).decode(Companion.Desk.self)
    try check(socketTask.linked?.contains { $0.chatID == wrapUpLater.id && $0.text == "Wrap the camp email" } == true, "socket makeTask")
    do { _ = try await ui.request("desk", body: ["action": "link", "id": .string(socketTodo.id.uuidString), "chatID": .string(wrapUpLater.id.uuidString)]); try check(false, "linking a carrying thread asks") }
    catch { try check(error.localizedDescription.contains("already carries a task"), "socket link: a thread that carries a task asks first") }
    let socketLinked = try await ui.request("desk", body: ["action": "link", "id": .string(socketTodo.id.uuidString), "chatID": .string(wrapUpLater.id.uuidString),
                                                         "replace": true]).decode(Companion.Desk.self)
    try check(socketLinked.linked?.first { $0.chatID == wrapUpLater.id }?.id == socketTodo.id && socketLinked.incoming.contains { $0.text == "Wrap the camp email" },
              "socket link with replace: linked, the old task back to To do")
    let socketUnlinked = try await ui.request("desk", body: ["action": "unlink", "id": .string(socketTodo.id.uuidString)]).decode(Companion.Desk.self)
    try check(socketUnlinked.incoming.contains { $0.id == socketTodo.id } && desk.openTask(for: wrapUpLater.id) == nil, "socket unlink")
    // Silence over the socket: the app may, an agent may not; desk.changed says so.
    let planItem = plan.pendingRequests[0].id
    let silenceBody: JSON = ["action": "silence", "chatID": .string(plan.id.uuidString), "id": .string(planItem.uuidString)]
    do { _ = try await agent.request("desk", body: silenceBody); try check(false, "an agent may not silence") }
    catch { try check(error.localizedDescription == "permission_denied", "an agent may not silence") }
    let heard = changes.count
    let socketQuiet = try await ui.request("desk", body: silenceBody).decode(Companion.Desk.self)
    try check(!socketQuiet.needsYou.contains { $0.chatID == plan.id } && socketQuiet.silenced?.contains { $0.id == planItem } == true
              && plan.pendingRequests.map(\.id) == [planItem], "socket silence: off the Desk, still pending")
    try await wait("desk.changed after silencing") { changes.count > heard && changes.last?.silenced?.contains { $0.id == planItem } == true }
    try check(true, "the app hears the silence")
    // Unsilence over the socket: the same; the app's Undo.
    let unsilenceBody: JSON = ["action": "unsilence", "chatID": .string(plan.id.uuidString), "id": .string(planItem.uuidString)]
    do { _ = try await agent.request("desk", body: unsilenceBody); try check(false, "an agent may not unsilence") }
    catch { try check(error.localizedDescription == "permission_denied", "an agent may not unsilence") }
    let undone = try await ui.request("desk", body: unsilenceBody).decode(Companion.Desk.self)
    try check(undone.needsYou.contains { $0.id == planItem } && undone.silenced?.contains { $0.id == planItem } == false, "socket unsilence: back on the Desk")
    try await wait("desk.changed after unsilencing") { changes.last?.needsYou.contains { $0.id == planItem } == true }
    _ = try await ui.request("desk", body: silenceBody)
    // Mark complete and Reopen over the socket: the app may, an agent may not.
    let wrapUp = try runtime.insert(record("Wrap up the camp email", items: [DisplayItem(kind: .user, text: "Wrap up"), DisplayItem(kind: .assistant, text: "Sent.", phase: .final)]))
    let completeBody: JSON = ["action": "complete", "chatID": .string(wrapUp.id.uuidString)]
    for body in [completeBody, ["action": "reopen", "chatID": .string(wrapUp.id.uuidString)] as JSON] {
        do { _ = try await agent.request("desk", body: body); try check(false, "an agent may not \(body["action"]?.string ?? "")") }
        catch { try check(error.localizedDescription == "permission_denied" && wrapUp.record.archivedAt == nil, "an agent may not \(body["action"]?.string ?? "")") }
    }
    _ = try desk.makeTask(.init(chatID: wrapUp.id))
    let heardBefore = changes.count
    let socketDone = try await ui.request("desk", body: completeBody).decode(Companion.Desk.self)
    try check(wrapUp.record.archivedAt != nil && socketDone.done?.first?.id == wrapUp.id && socketDone.ready?.contains { $0.id == wrapUp.id } == false,
              "socket complete: archived, in Done")
    try await wait("desk.changed after completing") { changes.count > heardBefore && changes.last?.done?.first?.id == wrapUp.id }
    try check(true, "the app hears the completion")
    let socketReopened = try await ui.request("desk", body: ["action": "reopen", "chatID": .string(wrapUp.id.uuidString)]).decode(Companion.Desk.self)
    try check(wrapUp.record.archivedAt == nil && socketReopened.done?.contains { $0.id == wrapUp.id } == false && socketReopened.ready?.contains { $0.id == wrapUp.id } == true,
              "socket reopen: unarchived, Ready again")
    do { _ = try await ui.request("desk", body: ["action": "complete"]); try check(false, "complete without a session fails") }
    catch { try check(error.localizedDescription == "Say which session.", "complete without a session says so") }
    // A session starting work changes Working: announced without anyone asking.
    busy.isRunning = true
    _ = try desk.makeTask(.init(chatID: busy.id))
    try await wait("desk.changed with the busy task") { changes.last?.working.contains { $0.id == busy.id } == true }
    let seen = changes.count
    busy.isRunning = false; busy.onChange?(busy)
    try await wait("desk.changed when a session stops") { changes.count > seen && changes.last?.working.contains { $0.id == busy.id } == false }
    try check(true, "a session's change to Working is announced")
    // Put on the Desk as a thread is made (New Chat's toggle): a task linked to it, in its
    // place, named from its first message and then with the thread.
    let fresh = try newChat(.init(studio: archery.id, desk: true))
    let freshTask = desk.openTask(for: fresh.id)
    try check(freshTask?.followsThread == true && freshTask?.proposed?.id == archery.id && freshTask?.source == "you",
              "new chat with desk: a task linked to it, in its Studio")
    try check(desk.snapshot().linked?.contains { $0.chatID == fresh.id } == true, "the new chat's task is on the board")
    _ = fresh.appendItem(DisplayItem(kind: .user, text: "Make the fall banner set\nthree sizes, by Friday"))
    fresh.setTitleIfNeeded(UserMessage(text: "Make the fall banner set\nthree sizes, by Friday", attachments: []))
    _ = desk.snapshot()
    try check(desk.openTask(for: fresh.id)?.text == "Make the fall banner set", "named from its first message: \(desk.openTask(for: fresh.id)?.text ?? "")")
    fresh.setTitle("Fall banners")
    _ = desk.snapshot()
    try check(desk.openTask(for: fresh.id)?.text == "Fall banners", "renaming the thread renames its task")
    let plainNew = try newChat(.init(studio: archery.id))
    try check(desk.openTask(for: plainNew.id) == nil, "without desk: no task, as before")
    let deskSide = try newChat(.init(project: dogear.id, desk: true))
    try check(deskSide.record.sidechatOf == dogear.id && desk.openTask(for: deskSide.id)?.proposed?.id == dogear.id, "a project's new session on the Desk: in the project")
    _ = deskSide.appendItem(DisplayItem(kind: .user, text: "Tighten the highlight export"))
    _ = desk.snapshot()
    try check(desk.openTask(for: deskSide.id)?.text == "Tighten the highlight export", "a Sidechat's task is named from its first message, not \u{201C}Sidechat\u{201D}")
    let deskNamed = try newChat(.init(studio: playcase.id, title: "Level pack 3", desk: true))
    try check(desk.openTask(for: deskNamed.id)?.text == "Level pack 3", "named in the sheet: the task has that name")
    // The Mac's way: the session first, then the socket's makeTask with follow.
    let macNew = try runtime.insert(record("New chat", studio: playcase))
    let macBoard = try await ui.request("desk", body: ["action": "makeTask", "chatID": .string(macNew.id.uuidString), "follow": true, "text": "Icons"]).decode(Companion.Desk.self)
    try check(macBoard.linked?.contains { $0.chatID == macNew.id && $0.text == "Icons" } == true && desk.openTask(for: macNew.id)?.followsThread == true,
              "socket makeTask with follow: linked, named as given")
    macNew.setTitle("App icons")
    _ = desk.snapshot()
    try check(desk.openTask(for: macNew.id)?.text == "App icons", "and it follows the thread's name")
    }

    func runHoldAndSourceIngest() async throws {
    // On hold preserves task identity, links and completed preparation through refresh/restart.
    let heldSession = try runtime.insert(record("Prepared budget", studio: archery, items: [
        DisplayItem(kind: .user, text: "Prepare the budget"),
        DisplayItem(kind: .assistant, text: "The review packet is ready.", phase: .final)]))
    let heldTask = try desk.add(.init(text: "Review the prepared budget", origin: "email:held-budget", confidence: "no", reason: "Wait for the meeting"))
    try desk.link(heldTask.id, .init(chatID: heldSession.id))
    let heldItemsBefore = heldSession.record.items
    let paused = call("POST", "/v1/desk/\(heldTask.id)/hold", Data("{}".utf8))
    try check(paused.status == 200, "phone hold route accepts an idle open task")
    let pausedBoard = try deskOf(paused)
    try check(pausedBoard.onHold?.contains { $0.id == heldTask.id && $0.chatID == heldSession.id } == true
        && pausedBoard.ready?.contains { $0.task == heldTask.id } == false
        && !pausedBoard.needsYou.contains { $0.task == heldTask.id }
        && !pausedBoard.working.contains { $0.task == heldTask.id }
        && !pausedBoard.incoming.contains { $0.id == heldTask.id }, "held task occupies exactly one lane and keeps its thread")
    let holdDate = desk.tasks.first { $0.id == heldTask.id }?.heldAt
    try desk.hold(heldTask.id)
    // Waiting for response: a reason on the hold. Holding again only changes the reason; a
    // plain hold has none; an unknown reason is dropped; resume clears it (checked below).
    try check(pausedBoard.onHold?.first { $0.id == heldTask.id }?.reason == nil, "a plain hold has no reason")
    let waitingBoard = try deskOf(call("POST", "/v1/desk/\(heldTask.id)/hold", Data(#"{"reason":"response"}"#.utf8)))
    let waitingItem = waitingBoard.onHold?.first { $0.id == heldTask.id }
    try check(waitingItem?.reason == "response" && waitingItem?.label == "Waiting for response"
        && desk.tasks.first { $0.id == heldTask.id }?.heldAt == holdDate, "waiting for response: a reason on the same hold")
    try desk.hold(heldTask.id, reason: "nonsense")
    try check(desk.tasks.first { $0.id == heldTask.id }?.heldReason == nil, "an unknown reason is a plain hold")
    try desk.hold(heldTask.id, reason: "response")
    let repeatHeld = try desk.add(.init(text: "New intake title", origin: "email:held-budget", confidence: "yes", reason: "New pass"))
    try check(repeatHeld.id == heldTask.id && desk.tasks.first { $0.id == heldTask.id }?.heldAt == holdDate,
              "repeated hold and source reimport preserve hold and stable identity")
    _ = try desk.reportOrigin(.init(ref: "email:held-budget", status: "new reply"))
    let heldReload = DeskStore(file: root.appendingPathComponent("desk.json"))
    try check(heldReload.tasks.first { $0.id == heldTask.id }?.heldAt == holdDate && heldSession.record.items == heldItemsBefore,
              "hold survives source refresh and disk reload without changing the prepared conversation")
    try check(heldReload.tasks.first { $0.id == heldTask.id }?.heldReason == "response", "and so does waiting for response")
    let resumed = try await ui.request("desk", body: ["action": "resume", "id": .string(heldTask.id.uuidString)]).decode(Companion.Desk.self)
    try check(resumed.onHold?.contains { $0.id == heldTask.id } == false && resumed.ready?.contains { $0.task == heldTask.id } == true,
              "socket resume restores Review without restarting or unlinking")
    try check(desk.tasks.first { $0.id == heldTask.id }?.heldReason == nil, "resume clears the reason")
    heldSession.isRunning = true
    try check(call("POST", "/v1/desk/\(heldTask.id)/hold").status == 409 && desk.tasks.first { $0.id == heldTask.id }?.heldAt == nil,
              "hold refuses a live reply instead of stopping or hiding it")
    heldSession.isRunning = false
    do { _ = try await agent.request("desk", body: ["action": "hold", "id": .string(heldTask.id.uuidString)]); try check(false, "agent must not hold tasks") }
    catch { try check(error.localizedDescription == "permission_denied", "agent intake cannot change Shelby's hold choice") }
    try desk.complete(heldSession.id)
    try check(call("POST", "/v1/desk/\(heldTask.id)/hold").status == 404, "completed tasks cannot be put on hold")

    let holdQueueFile = root.appendingPathComponent("hold-queue.json")
    let holdQueue = DeskStore(file: holdQueueFile)
    holdQueue.autoStartOverride = false
    holdQueue.scoreTask = { _, _ in nil }
    var queueStarts = 0
    holdQueue.sendFirstMessage = { _, _ in queueStarts += 1 }
    let heldYes = try holdQueue.add(.init(text: "Pause otherwise automatic preparation", place: archery.name,
                                        confidence: "yes", reason: "Everything supplied"))
    try holdQueue.hold(heldYes.id)
    holdQueue.autoStartOverride = true; holdQueue.autoStartWaiting()
    try check(queueStarts == 0 && holdQueue.requests.isEmpty && holdQueue.tasks.first?.heldAt != nil,
              "Yes-confidence task remains held through auto-start checks")
    do { _ = try holdQueue.start(heldYes.id); try check(false, "held task must not start") }
    catch { try check(queueStarts == 0, "explicit start also refuses a held task") }
    try holdQueue.resume(heldYes.id)
    try check(holdQueue.requests.first?.id == heldYes.id, "unlinked held task resumes to To do with the same ID")
    let oldHoldWire = try Companion.decoder.decode(Companion.Desk.self, from: Data("{\"revision\":1,\"incoming\":[],\"working\":[],\"needsYou\":[]}".utf8))
    try check(oldHoldWire.onHold == nil, "older Desk payloads decode without hold capability")

    // Manual source checks deliver individual findings, not a report for another agent.
    let reporting = try runtime.insert(record("Source reporting chat"))
    func checkRun(_ name: String) throws -> ChatSession {
        var r = record(name, items: [DisplayItem(kind: .user, text: "Check the configured sources"),
                                   DisplayItem(kind: .assistant, text: "Findings submitted.", phase: .final)])
        r.automationID = UUID(); r.deskSourceCheck = true; r.sidequestOf = reporting.id
        let run = try runtime.insert(r); run.isRunning = true; return run
    }
    let sourceRun = try checkRun("Structured source check")
    let review = try runtime.insert(record("Prepared source request", items: [DisplayItem(kind: .assistant, text: "Packet ready.", phase: .final)]))
    let reviewTask = try desk.add(.init(text: "Prepared source request", origin: "clickup:ingest-review", confidence: "no", reason: "Prepared"))
    try desk.link(reviewTask.id, .init(chatID: review.id))
    let held = try desk.add(.init(text: "Waiting for next season", origin: "email:ingest-held", confidence: "no", reason: "On hold"))
    try desk.hold(held.id)
    let heldBefore = desk.tasks.first { $0.id == held.id }!
    let manifest = Companion.DeskIngestion(items: [
        .init(text: "Prepare the spring event banner", place: archery.name, origin: "email:ingest-banner", confidence: "no", reason: "Fixture"),
        .init(text: "Check the event page copy", place: archery.name, origin: "clickup:ingest-page", confidence: "no", reason: "Fixture"),
        .init(text: "Do not recreate this held request", origin: "email:ingest-held", confidence: "yes", reason: "New scan")],
        updates: [.init(ref: "clickup:ingest-review", status: "in progress"), .init(ref: "email:ingest-held", status: "waiting"),
                  .init(ref: "email:held-budget", status: "complete")], unavailable: [])
    let result = try await agent.request("deskIngest", body: ["chatID": .string(sourceRun.id.uuidString), "manifest": try .value(manifest)]).decode(Companion.DeskIngestResult.self)
    try check(result.complete && result.added.count == 2 && Set(result.updated) == [reviewTask.id, held.id, heldTask.id],
              "ingestion creates two individual requests and updates three existing source identities")
    let heldAfter = desk.tasks.first { $0.id == held.id }!
    try check(heldAfter.heldAt == heldBefore.heldAt && heldAfter.confidence == heldBefore.confidence
        && desk.tasks.first { $0.id == reviewTask.id }?.chatID == review.id
        && desk.tasks.first { $0.id == heldTask.id }?.completedAt != nil,
        "ingestion preserves Review links, On hold confidence and Done progress")
    // A resolved held card (ClickUp complete/reply, or Shelby's sent email) comes off On hold
    // back to Review / To do when the update passes resume: true — with or without a source ID.
    let resolveRun = try checkRun("Resolve waiting cards")
    let heldWithOriginChat = try runtime.insert(record("Lanyard mockup", items: [DisplayItem(kind: .assistant, text: "Mockup ready.", phase: .final)]))
    let heldWithOrigin = try desk.add(.init(text: "Prepare lanyard mockup", origin: "clickup:resolve-held-1", confidence: "no", reason: "Waiting on vendor"))
    try desk.link(heldWithOrigin.id, .init(chatID: heldWithOriginChat.id))
    try desk.hold(heldWithOrigin.id, reason: "response")
    let heldNoOrigin = try desk.add(.init(text: "2027 Outdoor Magazine", place: archery.name, confidence: "yes", reason: "Waiting on reply"))
    try desk.hold(heldNoOrigin.id)
    let resolveAutoBefore = desk.autoStartOverride
    desk.autoStartOverride = true
    let resolveResult = try desk.ingest(.init(items: [], updates: [
        .init(ref: "clickup:resolve-held-1", status: "complete", resume: true),
        .init(task: heldNoOrigin.id, status: "Sent reply Dec 1", resume: true),
    ], unavailable: []), in: resolveRun)
    desk.autoStartOverride = resolveAutoBefore
    let resolvedLinked = desk.tasks.first { $0.id == heldWithOrigin.id }!
    let resolvedUnlinked = desk.tasks.first { $0.id == heldNoOrigin.id }!
    let resolvedBoard = desk.snapshot()
    try check(resolveResult.complete && Set(resolveResult.updated) == [heldWithOrigin.id, heldNoOrigin.id]
        && resolvedLinked.heldAt == nil && resolvedLinked.heldReason == nil && resolvedLinked.origin?.status == "complete"
        && resolvedBoard.ready?.contains { $0.task == heldWithOrigin.id } == true
        && resolvedUnlinked.heldAt == nil && resolvedUnlinked.note?.contains("Sent reply Dec 1") == true
        && resolvedUnlinked.suggested == true && resolvedUnlinked.chatID == nil
        && resolvedBoard.incoming.contains { $0.id == heldNoOrigin.id },
        "resolved On hold cards (with or without a source ID) resume to Review / To do without auto-starting")
    resolveRun.isRunning = false; resolveRun.returnSidequest(to: reporting)
    let receiptReload = DeskStore(file: root.appendingPathComponent("desk.json"))
    try check(receiptReload.sourceCheckResult(sourceRun.id) == result && result.added.allSatisfy { id in receiptReload.tasks.contains { $0.id == id } },
              "receipt and all individual task writes persist together")
    let beforeReplay = desk.revision
    let replay = try desk.ingest(manifest, in: sourceRun)
    try check(replay == result && desk.revision == beforeReplay, "replaying a completed manifest returns its original receipt without duplicates")
    do { _ = try desk.ingest(.init(items: [], updates: [], unavailable: []), in: sourceRun); throw RuntimeFailure("changed manifest accepted after completion") }
    catch let error as DeskStore.Failure { try check(error.status == 409 && desk.revision == beforeReplay, "a completed check cannot silently accept a different manifest") }
    let parentItems = reporting.record.items
    sourceRun.isRunning = false; sourceRun.returnSidequest(to: reporting)
    try check(sourceRun.record.archivedAt != nil && sourceRun.record.sidequestReturned != nil && reporting.record.items == parentItems && !reporting.isRunning,
              "successful check dismisses its own thread without a second reporting reply")

    let partialRun = try checkRun("Partial source check")
    let partial = Companion.DeskIngestion(items: [.init(text: "Prepare the accessible request", origin: "email:ingest-partial", confidence: "no", reason: "Fixture")], updates: [], unavailable: ["Outlook archive unavailable"])
    let partialResult = try desk.ingest(partial, in: partialRun)
    partialRun.isRunning = false; partialRun.returnSidequest(to: reporting)
    try check(!partialResult.complete && partialResult.added.count == 1 && partialRun.record.archivedAt == nil && reporting.record.items == parentItems,
              "partial findings persist without dismissing the check or advancing to a reporting reply")
    partialRun.isRunning = true
    var recovered = partial; recovered.unavailable = []
    let recovery = try desk.ingest(recovered, in: partialRun)
    try check(recovery.complete && recovery.added == partialResult.added && desk.tasks.filter { $0.origin?.id == "ingest-partial" }.count == 1,
              "retry after source recovery keeps the original created IDs and does not duplicate work")
    partialRun.isRunning = false; partialRun.returnSidequest(to: reporting)
    // Findings wait for Shelby's approval on the Desk (Shelby, November 24): a Yes with a place
    // is marked Suggested and doesn't start by itself.
    let suggestRun = try checkRun("Suggesting source check")
    let autoBefore = desk.autoStartOverride
    desk.autoStartOverride = true
    let suggestion = try desk.ingest(.init(items: [.init(text: "Prepare the Board website brief", place: archery.name, origin: "email:ingest-suggested",
                                                         confidence: "yes", reason: "Bounded comparison")], updates: [], unavailable: []), in: suggestRun)
    let suggested = desk.tasks.first { $0.origin?.id == "ingest-suggested" }
    try check(suggestion.added.count == 1 && suggested?.suggested == true && suggested?.chatID == nil
              && desk.requests.first { $0.id == suggested?.id }?.suggested == true,
              "a Desk check's new card is Suggested and waits for Start, even scored Yes")
    desk.autoStartOverride = autoBefore
    suggestRun.isRunning = false; suggestRun.returnSidequest(to: reporting)
    try check(partialRun.record.archivedAt != nil, "recovered check dismisses after its complete receipt")

    let invalidRun = try checkRun("Invalid source check")
    let tasksBeforeInvalid = desk.tasks
    let invalid = Companion.DeskIngestion(items: [.init(text: "Must roll back", origin: "email:invalid-first", confidence: "no", reason: "Fixture"),
                                                 .init(text: "Invalid second item", confidence: "yes")], updates: [], unavailable: [])
    do { _ = try desk.ingest(invalid, in: invalidRun); throw RuntimeFailure("invalid manifest accepted") }
    catch let error as DeskStore.Failure { try check(error.status == 400 && desk.tasks == tasksBeforeInvalid && desk.sourceCheckResult(invalidRun.id) == nil, "invalid later item rolls back the entire manifest, with no success receipt") }
    invalidRun.record.deskSourceCheckIncludeNew = false
    do { _ = try desk.ingest(.init(items: [partial.items[0]], updates: [], unavailable: []), in: invalidRun) }
    catch { throw RuntimeFailure("existing-only check rejected an already-present request") }
    let existingOnlyRun = try checkRun("Existing only")
    existingOnlyRun.record.deskSourceCheckIncludeNew = false
    do { _ = try desk.ingest(.init(items: [invalid.items[0]], updates: [], unavailable: []), in: existingOnlyRun); throw RuntimeFailure("existing-only added a task") }
    catch let error as DeskStore.Failure { try check(error.status == 409 && desk.tasks == tasksBeforeInvalid && desk.sourceCheckResult(existingOnlyRun.id) == nil, "existing-only check cannot create new tasks") }
    let missing = try checkRun("Prose only check")
    missing.isRunning = false; missing.returnSidequest(to: reporting)
    try check(missing.record.archivedAt == nil && reporting.record.items == parentItems, "prose alone never completes intake or starts another chat")
    let zero = try checkRun("Nothing changed")
    let zeroResult = try desk.ingest(.init(items: [], updates: [], unavailable: []), in: zero)
    zero.isRunning = false; zero.returnSidequest(to: reporting)
    try check(zeroResult.complete && zeroResult.added.isEmpty && zeroResult.updated.isEmpty && zero.record.archivedAt != nil,
              "verified zero-change check finishes quietly")
    let unwritable = root.appendingPathComponent("ingest-unwritable")
    try FileManager.default.createDirectory(at: unwritable, withIntermediateDirectories: true)
    let broken = DeskStore(file: unwritable); broken.autoStartOverride = false
    let brokenRun = try checkRun("Save failure")
    do { _ = try broken.ingest(.init(items: [invalid.items[0]], updates: [], unavailable: []), in: brokenRun); throw RuntimeFailure("save failure ignored") }
    catch { try check(broken.tasks.isEmpty && broken.sourceCheckResult(brokenRun.id) == nil, "failed persistence rolls back findings and never records success") }
    do { _ = try await agent.request("deskIngest", body: ["chatID": .string(reporting.id.uuidString), "manifest": try .value(manifest)]); throw RuntimeFailure("ordinary chat ingested") }
    catch { try check(error.localizedDescription == "permission_denied", "ordinary chats cannot complete a source check") }

    // The real CLI talks to this isolated service and submits the exact manifest.
    sourceRun.isRunning = true; sourceRun.setArchived(false)
    func runIngestCLI(_ value: Companion.DeskIngestion, chat: UUID, explicit: Bool = false) async throws -> (Int32, Companion.DeskIngestResult) {
        let manifestFile = root.appendingPathComponent("ingest.json")
        try Companion.encoder.encode(value).write(to: manifestFile)
        let cli = Process(), out = Pipe(), err = Pipe()
        cli.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        cli.arguments = ["-I", FileManager.default.currentDirectoryPath + "/bin/desk", "ingest", manifestFile.path]
        cli.environment = ProcessInfo.processInfo.environment.merging(["CHATTERBOX_DATA_DIR": root.path]) { _, new in new }
        if explicit { cli.environment?.removeValue(forKey: "CHATTERBOX_CHAT_ID"); cli.arguments! += ["--chat", chat.uuidString] }
        else { cli.environment?["CHATTERBOX_CHAT_ID"] = chat.uuidString }
        cli.standardOutput = out; cli.standardError = err
        try cli.run(); try await wait("CLI ingestion") { !cli.isRunning }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        if data.isEmpty { throw RuntimeFailure("CLI returned no receipt: " + String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)) }
        return (cli.terminationStatus, try Companion.decoder.decode(Companion.DeskIngestResult.self, from: data))
    }
    let beforeCLI = Set(desk.tasks.map(\.id))
    let (cliStatus, cliReceipt) = try await runIngestCLI(manifest, chat: sourceRun.id)
    try check(cliStatus == 0 && cliReceipt == result && Set(desk.tasks.map(\.id)) == beforeCLI,
              "desk ingest CLI returns the saved receipt through the service")
    let partialCLI = try checkRun("Partial CLI check")
    let (partialStatus, partialCLIReceipt) = try await runIngestCLI(partial, chat: partialCLI.id, explicit: true)
    try check(partialStatus == 2 && !partialCLIReceipt.complete && partialCLI.record.archivedAt == nil,
              "CLI reports partial ingestion distinctly and supports an explicit run ID for either agent")
    partialCLI.isRunning = false
    sourceRun.isRunning = false
    invalidRun.isRunning = false; existingOnlyRun.isRunning = false; brokenRun.isRunning = false
    }

    func runCLITrackAndGoals() async throws {
    // Tracking an existing running session on the Desk via `desk track` or `desk add --this-thread`
    // links that session directly and never auto-starts a duplicate thread.
    let adsSession = try runtime.insert(record("Playcase ads", studio: playcase))
    let (idleTrackStatus, _, idleTrackErr) = try await runDeskCLI(["track", "Ad review"], chat: adsSession.id)
    try check(idleTrackStatus != 0 && idleTrackErr.contains("only add to the Desk"),
              "desk track on an idle session is refused by the service")
    adsSession.isRunning = true
    let sessionsBeforeTrack = runtime.sessions.count
    let sentBeforeTrack = sent.count
    let autoBeforeTrack = desk.autoStartOverride
    desk.autoStartOverride = true
    let (trackStatus, trackOut, trackErr) = try await runDeskCLI(
        ["track", "PlayCase Holiday 2026 Sales Ads", "--note", "Draft campaign in Meta Ads Manager"],
        chat: adsSession.id
    )
    try check(trackStatus == 0 && trackOut.contains("linked to this session") && trackOut.contains("no new thread started"),
              "desk track succeeds for a running session (status=\(trackStatus), out=\(trackOut), err=\(trackErr))")
    let trackedTask = desk.openTask(for: adsSession.id)
    try check(trackedTask?.text == "PlayCase Holiday 2026 Sales Ads"
              && trackedTask?.note == "Draft campaign in Meta Ads Manager"
              && trackedTask?.proposed?.id == playcase.id
              && trackedTask?.autoStarted == nil
              && runtime.sessions.count == sessionsBeforeTrack
              && sent.count == sentBeforeTrack,
              "desk track links the existing session under its Studio with its note and never spawns a new thread")
    let thisThreadSession = try runtime.insert(record("Loose ad helper"))
    thisThreadSession.isRunning = true
    let sessionsBeforeThisThread = runtime.sessions.count
    let (thisThreadStatus, thisThreadOut, thisThreadErr) = try await runDeskCLI(
        ["add", "Track ad follow-ups", "--this-thread", "--place", "PlayCase Arcade", "--note", "Waiting on approval"],
        chat: thisThreadSession.id
    )
    try check(thisThreadStatus == 0 && thisThreadOut.contains("linked to this session"),
              "desk add --this-thread links the running session (status=\(thisThreadStatus), err=\(thisThreadErr))")
    let thisThreadTask = desk.openTask(for: thisThreadSession.id)
    try check(thisThreadTask?.text == "Track ad follow-ups"
              && thisThreadTask?.proposed?.id == playcase.id
              && thisThreadTask?.note == "Waiting on approval"
              && runtime.sessions.count == sessionsBeforeThisThread
              && sent.count == sentBeforeTrack,
              "desk add --this-thread tags the task and never spawns a duplicate thread")
    desk.autoStartOverride = autoBeforeTrack
    adsSession.isRunning = false; thisThreadSession.isRunning = false

    // Combined goals: tasks added with a goal wait in To do (never auto-starting without Shelby),
    // carry their goal into started threads and all board lanes, and can be edited via API or CLI.
    let goalText = "Finalize carousel creative together, verify Meta draft, and publish live"
    quickScores[goalTitle] = .init(canRunAlone: true, reason: "Would have auto-started without a combined goal", by: "quick pass")
    desk.autoStartOverride = true
    let goalAddedResp = call("POST", "/v1/desk", try encode(Companion.DeskAddRequest(text: goalTitle, place: "PlayCase Arcade", goal: goalText)))
    try check(goalAddedResp.status == 200, "POST /v1/desk accepts a combined goal")
    try await Task.sleep(for: .milliseconds(250))
    let goalTask = desk.tasks.first { $0.text == goalTitle }
    try check(goalTask?.goal == goalText && goalTask?.chatID == nil && goalTask?.autoStarted == nil && goalTask?.confidence == nil,
              "task added with a combined goal stays in To do and never auto-starts without Shelby")
    let updatedGoalText = "Ship final Holiday 2026 carousel + Snake Ad 01 live in Meta Ads Manager"
    let goalUpdateResp = call("POST", "/v1/desk/\(goalTask!.id)/goal", try encode(Companion.DeskGoalRequest(goal: updatedGoalText)))
    try check(goalUpdateResp.status == 200 && (try deskOf(goalUpdateResp)).incoming.first { $0.id == goalTask!.id }?.goal == updatedGoalText,
              "POST /v1/desk/<id>/goal updates the combined goal")
    let sentBeforeGoalStart = sent.count
    let goalStartedSession = try desk.start(goalTask!.id)
    try check(sent.count == sentBeforeGoalStart + 1 && sent.last?.text.contains("Goal (what we're aiming for together): \(updatedGoalText)") == true,
              "manually starting a task with a combined goal hands the goal to the thread")
    goalStartedSession.isRunning = true
    try check(desk.snapshot().working.first { $0.id == goalStartedSession.id }?.goal == updatedGoalText,
              "Working card shows the combined goal")
    goalStartedSession.isRunning = false
    try check(desk.snapshot().ready?.first { $0.id == goalStartedSession.id }?.goal == updatedGoalText
              && desk.snapshot().linked?.first { $0.chatID == goalStartedSession.id }?.goal == updatedGoalText,
              "Review card and linked task carry the combined goal")
    // CLI `desk track --goal` and `desk goal` update the running session's combined goal.
    let goalTrackedSession = try runtime.insert(record("Facebook ads review", studio: playcase))
    goalTrackedSession.isRunning = true
    let (trackGoalStatus, _, trackGoalErr) = try await runDeskCLI(
        ["track", "Facebook ads review", "--goal", "Review proofs together before publishing"],
        chat: goalTrackedSession.id
    )
    try check(trackGoalStatus == 0 && desk.openTask(for: goalTrackedSession.id)?.goal == "Review proofs together before publishing",
              "desk track --goal saves the combined goal (err=\(trackGoalErr))")
    let (cliGoalStatus, _, cliGoalErr) = try await runDeskCLI(
        ["goal", "Approve proofs and schedule Meta campaign"],
        chat: goalTrackedSession.id
    )
    try check(cliGoalStatus == 0 && desk.openTask(for: goalTrackedSession.id)?.goal == "Approve proofs and schedule Meta campaign",
              "desk goal updates the running session's combined goal (err=\(cliGoalErr))")
    goalTrackedSession.isRunning = false
    // New chat with Put on the Desk + combined goal carries the goal immediately.
    let newGoalChat = try newChat(.init(studio: playcase.id, title: "Ad launch", desk: true, deskGoal: "Launch ads cleanly by Friday"))
    try check(desk.openTask(for: newGoalChat.id)?.goal == "Launch ads cleanly by Friday",
              "NewChatRequest deskGoal attaches the combined goal when putting a new chat on the Desk")
    desk.autoStartOverride = autoBeforeTrack
    try check(Prompts.agentInstructions(.neutral, workThreads: false).contains("desk track")
              && Prompts.instructionsUpdate(from: 25, workThreads: false).contains("desk track")
              && Prompts.agentInstructions(.neutral, workThreads: false).contains("--goal"),
              "Studio and loose sessions receive Desk tracking and combined goal instructions")
    }

    func verifyOwnAvatar(_ owner: Companion.DeskAgent, other: Companion.DeskAgent) async throws {
        let session = runtime.session(owner.sessionID)!
        let tab = session.id.uuidString
        let agentID = owner.id.uuidString
        let photo = root.appendingPathComponent("test avatar.png")
        let png = Data(base64Encoded:"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        try png.write(to: photo)
        let body: [String:JSON] = ["action":"setOwnAvatar", "chatID":.string(tab),
                                   "agentID":.string(agentID), "avatarKey":.string(session.avatarKey),
                                   "data":.string(png.base64EncodedString())]
        func denied(_ overrides: [String:JSON], _ reason: String) async throws {
            do { _ = try await agent.request("desk",body:.object(body.merging(overrides){_,new in new})) }
            catch { try check(error.localizedDescription.contains("own active chat") ||
                              error.localizedDescription.contains("permission_denied") ||
                              error.localizedDescription.contains("valid image"), reason); return }
            throw RuntimeFailure("Unexpectedly allowed: \(reason)")
        }
        try await denied([:], "Idle agent cannot change its picture")
        session.isRunning = true
        defer { session.isRunning = false }
        try await denied(["agentID":.string(other.id.uuidString)], "No cross-agent avatar updates")
        try await denied(["avatarKey":.string("wrong")], "Agent IDs alone are insufficient")
        try await denied(["id":.string(other.id.uuidString)], "No target override")
        for action in ["setAgentAvatar", "setAssistantAvatar"] {
            var redirected = false
            do {
                _ = try await agent.request("desk", body: ["action":.string(action), "id":.string(agentID),
                                                         "data":.string(png.base64EncodedString())])
            } catch {
                let reason = error.localizedDescription
                redirected = reason.contains("permission_denied") && reason.contains("desk avatar ") &&
                             !reason.contains(session.avatarKey)
            }
            try check(redirected, "App-only avatar action denies the raw request and explains the scoped command")
        }
        try await denied(["action":"deleteAgentAvatar"], "UI removal stays locked")
        try await denied(["data":"YWJj"], "Reject malformed images")
        session.record.sidechatOf = other.sessionID
        try await denied([:], "Sidechat may not update an avatar")
        session.record.sidechatOf = nil
        session.record.automationID = UUID()
        try await denied([:], "Scheduled work may not update an avatar")
        session.record.automationID = nil
        try check(try desk.agentAvatar(owner.id) == nil && desk.agentAvatar(other.id) == nil, "No picture changed on rejection")
        let applied = try await runDeskCLI(["avatar", photo.path], chat: session.id)
        try check(applied.0 == 0 && applied.1.contains("Updated") && (try desk.agentAvatar(owner.id)) != nil,
                  "Agent avatar through desk CLI and daemon: \(applied.2)")
        let stamp = DeskMemory.forAgent(owner.id).avatarUpdatedAt!
        let undo = try await runDeskCLI(["avatar","--restore"],chat:session.id)
        try check(undo.0 == 0 && (try desk.agentAvatar(owner.id)) == nil, "Undo restores default icon")
        let previous = Data([1,2,3])
        try desk.setAgentAvatar(owner.id,data:previous)
        _ = try await agent.request("desk",body:.object(body))
        try check(DeskMemory.forAgent(owner.id).avatarUpdatedAt! > stamp, "Quick changes invalidate cached images")
        _ = try await agent.request("desk",body:.object(body.merging(["action":"restoreOwnAvatar"]){_,new in new}))
        try check(try desk.agentAvatar(owner.id) == previous, "Undo restores previous bytes")
        _ = try await agent.request("desk",body:.object(body))
        try desk.setAgentAvatar(owner.id,data:previous)
        var blocked = false
        do { _ = try await agent.request("desk",body:.object(body.merging(["action":"restoreOwnAvatar"]){_,new in new})) }
        catch { blocked = error.localizedDescription.contains("no matching") }
        try check(blocked && (try desk.agentAvatar(owner.id)) == previous, "An intervening user edit cancels undo")
        try desk.deleteAgentAvatar(owner.id)
    }

    func checkDraftReview(_ scoped: Companion.DeskAgent, _ other: Companion.DeskAgent, _ studio: Studio) async throws {
        let chat = try runtime.insert(record("Jersey email", studio: studio, items: [
            DisplayItem(kind: .user, text: "Draft my reply"),
            DisplayItem(kind: .assistant, text: "Saved an Outlook draft: Re: Jerseys\nReopened it in Drafts and verified the contents.", phase: .final)
        ]))
        let task = try desk.makeTask(.init(chatID: chat.id))
        func card() -> Companion.DeskReady? { desk.snapshot().ready?.first { $0.task == task } }
        func working() -> Bool { desk.snapshot().working.contains { $0.task == task } }
        try check(card()?.draftTitle == "Draft ready to review" && card()?.text == "Re: Jerseys" && !working(), "Outlook handoff includes subject")
        let verified = chat.record.items.removeLast()
        chat.record.items.append(DisplayItem(kind: .assistant,text:"Outlook draft saved. The reopened draft was blank.",phase:.final))
        try check(working() && card() == nil,"blank Outlook draft stays Working")
        chat.record.items.removeLast()
        chat.record.items.append(verified)
        try check(card()?.draftTitle != nil,"verified Outlook save restores Ready")
        let before = chat.items.count
        func mark(_ ready: Bool, from caller: UUID, as aid: UUID? = nil) async throws -> JSON {
            var body: [String: JSON] = ["action": "updateTask", "id": .string(task.uuidString), "chatID": .string(caller.uuidString),
                                      "ready": .bool(ready), "agentNote": "Re: Pan Am and Parapan Am Jerseys"]
            if let aid { body["agentID"] = .string(aid.uuidString) }
            return try await agent.request("desk", body: .object(body))
        }
        do {
            _ = try await mark(false, from: other.sessionID, as: other.id)
            try check(false, "out-of-scope review was accepted")
        } catch { try check(card() != nil, "out-of-scope update preserved the card") }
        let (exitCode, _, _) = try await runDeskCLI(["update", task.uuidString, "--working"], chat: scoped.sessionID)
        try check(exitCode == 0, "Desk Agent sets Working via the CLI")
        try check(card() == nil && working(), "manual Working overrides a previous save")
        let (code, message, _) = try await runDeskCLI(["update", task.uuidString, "--ready", "--summary", "Re: Pan Am and Parapan Am Jerseys"], chat: scoped.sessionID)
        try check(code == 0 && message.contains("Ready") && card()?.text == "Re: Pan Am and Parapan Am Jerseys" && chat.items.count == before,
                  "scoped handoff never sends a message")
        try check(DeskStore(file: root.appendingPathComponent("desk.json")).openTask(for: chat.id)?.draftReview?.ready == true, "handoff survives restart")
        chat.record.items.append(DisplayItem(kind: .user, text: "Change the last line"))
        try check(working() && card() == nil, "new user message invalidates draft immediately")
        chat.isRunning = true
        let (wrong, _, _) = try await runDeskCLI(["update", task.uuidString, "--ready"], chat: dogear.id)
        try check(wrong != 0, "a different session cannot publish this handoff")
        let (restricted, _, _) = try await runDeskCLI(["update", task.uuidString, "--ready", "--title", "Changed"], chat: chat.id)
        try check(restricted != 0, "linked handoffs cannot rewrite task fields")
        let ok = try await mark(true, from: chat.id)
        try check(ok["draftReady"]?.bool == true && working(), "thread may mark its own card during a turn")
        chat.isRunning = false
        try check(card() != nil && !working(), "linked handoff published at idle")
        chat.record.items.append(DisplayItem(kind: .user, text: "Try again"))
        chat.record.items.append(DisplayItem(kind: .assistant, text: "I couldn't save a draft.", phase: .final))
        try check(working() && card() == nil, "no stale draft after failed save")
        var save = DisplayItem(kind: .tool, text: "Save draft")
        save.tool = "mcp:outlook/create_draft"
        save.toolState = .failed
        chat.record.items.append(save)
        try check(working(), "failed save tool is not a handoff")
        chat.record.items[chat.record.items.count - 1].toolState = .done
        try check(working() && card() == nil, "Outlook create alone cannot prove persistence")
        var verification = DisplayItem(kind:.tool,text:"Reopened saved draft")
        verification.tool = "mcp:agent-browser/browser_verify_outlook_draft"
        verification.toolState = .done
        chat.record.items.append(verification)
        try check(card()?.draftTitle != nil, "successful readback is a handoff")
        chat.record.items.append(DisplayItem(kind: .user, text: "Make it a comment"))
        chat.record.items.append(DisplayItem(kind: .assistant, text: "Here it is.\n```draft\nThe jerseys are ready.\n```\nShould I post it?", phase: .final))
        try check(card()?.draftTitle != nil && !desk.snapshot().needsYou.contains { $0.task == task }, "draft block appears once even with a review question")
        let prompt = DisplayItem(kind: .approval, text: "Approve action", requestID: ["id": "draft-approval"], approvalState: .pending)
        chat.record.items.append(prompt)
        try check(card() == nil && desk.snapshot().needsYou.contains { $0.id == prompt.id }, "real approval remains actionable")
        chat.record.items.removeLast()
        func waitingForResponse() -> Bool {
            let snapshot = desk.snapshot()
            return snapshot.onHold?.filter { $0.id == task && $0.chatID == chat.id && $0.reason == "response" }.count == 1
                && snapshot.ready?.contains { $0.task == task } != true
                && !snapshot.working.contains { $0.task == task } && chat.record.archivedAt == nil
        }
        func freshDraft() throws {
            chat.record.items.append(DisplayItem(kind: .user, text: "Draft a follow-up"))
            chat.record.items.append(DisplayItem(kind: .assistant, text: "Saved an Outlook draft: Re: Jerseys\nReopened it in Drafts and verified the contents.", phase: .final))
            try check(card()?.draftTitle != nil, "fresh draft available for another handoff")
        }
        try desk.hold(task, reason: "response")
        try check(waitingForResponse(), "manual Waiting keeps the link and clears the badge")
        try desk.resume(task)
        try check(card()?.draftTitle == nil && !waitingForResponse(), "resume does not show the sent draft again")
        // A running linked thread can move its own open Desk card to Waiting (with or without explicit task ID) and resume it,
        // while staying blocked from touching other cards or editing arbitrary fields.
        chat.isRunning = true
        let (otherWaitCode, _, _) = try await runDeskCLI(["update", task.uuidString, "--waiting"], chat: dogear.id)
        try check(otherWaitCode != 0 && !waitingForResponse(), "a different thread cannot move another card to Waiting")
        let (titleWaitCode, _, _) = try await runDeskCLI(["update", task.uuidString, "--waiting", "--title", "Changed"], chat: chat.id)
        try check(titleWaitCode != 0 && !waitingForResponse(), "linked Waiting cannot rewrite task title")
        let (waitCode, waitOut, waitErr) = try await runDeskCLI(["update", "--waiting"], chat: chat.id)
        try check(waitCode == 0 && waitOut.contains("Waiting for response") && waitingForResponse(),
                  "linked thread moves its own card to Waiting via CLI (code=\(waitCode), err=\(waitErr))")
        chat.isRunning = false
        try check(waitingForResponse(), "linked thread card stays in Waiting after turn finishes")
        chat.isRunning = true
        let (resumeCode, resumeOut, resumeErr) = try await runDeskCLI(["update", "--resume"], chat: chat.id)
        try check(resumeCode == 0 && resumeOut.contains("resumed") && !waitingForResponse(),
                  "linked thread resumes its own card from Waiting via CLI (code=\(resumeCode), err=\(resumeErr))")
        chat.isRunning = false
        // Forwarded MacBook requests enforce requireChatID on Studio so a thread can only touch its own card.
        var wrongChatRejected = false
        do { try desk.updateTask(task, .init(hold: true, holdReason: "response"), requireChatID: dogear.id) }
        catch { wrongChatRejected = true }
        try check(wrongChatRejected && !waitingForResponse(), "requireChatID blocks updating another thread's card")
        try desk.updateTask(task, .init(hold: true, holdReason: "response"), requireChatID: chat.id)
        try check(waitingForResponse(), "requireChatID allows moving the thread's own card to Waiting")
        try desk.updateTask(task, .init(resume: true), requireChatID: chat.id)
        try check(!waitingForResponse(), "requireChatID allows resuming the thread's own card")
        try freshDraft()
        chat.record.items.append(DisplayItem(kind: .user, text: "I sent it."))
        chat.isRunning = true
        _ = desk.snapshot()
        chat.record.items.append(DisplayItem(kind: .assistant, text: "Thanks!", phase: .final))
        chat.isRunning = false
        try check(waitingForResponse(), "Shelby confirmed a manual send, no matching tool needed")
        try await wait("sent draft stays Waiting after restart") {
            let persisted = DeskStore(file: self.root.appendingPathComponent("desk.json"))
            return persisted.openTask(for: chat.id)?.heldReason == "response" && persisted.openTask(for: chat.id)?.draftReview == nil
        }
        try desk.resume(task)
        try check(!waitingForResponse(), "resume does not replay the same send")
        try freshDraft()
        chat.record.items.append(DisplayItem(kind: .user, text: "Send it"))
        var send = DisplayItem(kind: .tool, text: "Send email")
        send.tool = "mcp:outlook/send_draft"
        send.toolState = .failed
        chat.record.items.append(send)
        chat.record.items.append(DisplayItem(kind: .assistant, text: "I couldn't send it.", phase: .final))
        try check(working() && !waitingForResponse(), "request to send and failed tool are not confirmation")
        send = DisplayItem(kind: .tool, text: "Send email")
        send.tool = "mcp:outlook/send_draft"
        send.toolState = .done
        chat.record.items.append(send)
        try check(waitingForResponse(), "successful Outlook send moves the draft into Waiting")
        try desk.resume(task)
        try freshDraft()
        var comment = DisplayItem(kind: .tool, text: "Comment")
        comment.tool = "mcp:clickup/create_task_comment"
        comment.toolState = .done
        chat.record.items.append(comment)
        try check(waitingForResponse(), "confirmed ClickUp post moves the draft into Waiting")
        try desk.resume(task)
        try freshDraft()
        let sync = DeskStore.syncMessage(title: "Jersey reply", taskID: task, review: desk.openTask(for: chat.id)?.draftReview)
        try check(sync.contains("--status sent") && sync.contains("Re: Jerseys"), "check the matching draft against Sent Items")
        chat.record.items.append(DisplayItem(kind: .user, text: sync))
        chat.record.items.append(DisplayItem(kind: .assistant, text: "No sent message found.", phase: .final))
        try check(card()?.draftTitle != nil, "a source check without confirmation keeps the draft ready")
        let (status, _, _) = try await runDeskCLI(["source", "--task", task.uuidString, "--status", "sent"], chat: scoped.sessionID)
        try check(status == 0 && waitingForResponse(), "Sent Items check without a source ID can confirm a draft")
        let since = desk.openTask(for: chat.id)?.heldAt
        _ = try desk.reportOrigin(.init(task: task, status: "sent", resume: true))
        try check(waitingForResponse() && desk.openTask(for: chat.id)?.heldAt == since, "duplicate Sent Items check never resumes its own wait")
        _ = try desk.reportOrigin(.init(task: task, status: "new reply", resume: true))
        try check(!waitingForResponse() && card()?.draftTitle == nil, "recipient reply can resume without rediscovering the draft")
        try freshDraft()
        var discard = DisplayItem(kind: .tool, text: "Delete draft")
        discard.tool = "mcp:gmail/delete_draft"
        discard.toolState = .done
        chat.record.items.append(discard)
        try check(!waitingForResponse() && card()?.draftTitle == nil, "discarding a draft is not sending it")
        chat.record.items.append(DisplayItem(kind: .user, text: "I sent it"))
        try check(!waitingForResponse(), "ordinary tasks never auto-wait for an unrelated message")
        try freshDraft()
        chat.record.items.append(DisplayItem(kind: .user, text: "Please send the reply"))
        chat.record.items.append(DisplayItem(kind: .assistant, text: "Sent the reply.", phase: .final))
        try check(waitingForResponse(), "final confirmation from the linked chat starts Waiting")
        try desk.resume(task)
        try desk.unlink(task)
        try desk.ignore(task)
    }

    private func testHubDelegation() throws {
        let base = try folder("hub-delegation")
        let admin = base + "/admin"
        try FileManager.default.createDirectory(atPath: admin, withIntermediateDirectories: true)
        let hub = Hub(name:"Events Hub",folder:base)
        try runtime.updateHubs(runtime.hubs + [hub])
        let names = RuntimePaths.data.appendingPathComponent("SpaceNames.json")
        try JSONEncoder().encode(["project:"+admin:"Administration"]).write(to:names)
        let agent = try desk.createAgent(.init(name:"Event agent",scopeKind:"hub",scopeID:hub.id.uuidString,scopeLabel:hub.name))
        var mail = Companion.DeskAgentWatcher.defaultOutlookEmail()
        mail.useOutlookSweep()
        let assigned = Companion.DeskAgentWatcher.defaultAssignedThreads()
        try desk.updateAgent(agent.id, .init(watchers:[assigned]))
        let receive = DeskStore.MailHandoff(agentID:agent.id, watcherID:mail.id, studio:true, watcher:mail)
        try check(desk.automaticWatcherAgents(studio:true,assignment:nil).isEmpty, "Studio stays idle without a mailbox assignment")
        let directory = RuntimePaths.data.appendingPathComponent("Desk")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let pending = directory.appendingPathComponent("outlook-handoff.json")
        try Companion.encoder.encode(receive).write(to: pending)
        try check((try? desk.prepareMailHandoff(studio: false)) == nil && desk.agent(id: agent.id)?.watchers?.count == 1, "wrong host cannot activate mail")
        try check(try desk.prepareMailHandoff(studio: true)?.watcherID == mail.id, "handoff accepted")
        try check(!FileManager.default.fileExists(atPath: pending.path), "handoff consumed")
        try check(try desk.prepareMailHandoff(studio: true)?.agentID == agent.id, "assignment survives restart")
        try desk.applyMailHandoff(receive, studio: true)
        try check(desk.agent(id: agent.id)?.watchers?.count == 2, "repeated handoff is idempotent")
        try check(desk.automaticWatcherAgents(studio:true,assignment:receive).first?.watchers?.map(\.id) == [mail.id], "Studio runs only the explicitly transferred email watcher")
        try check(desk.automaticWatcherAgents(studio:true,assignment:nil,studioOwnsDesk:true).first(where: { $0.id == agent.id })?.watchers?.count == 2,
                  "Studio-owned Desk runs all enabled agent watchers on Studio")
        try check(desk.automaticWatcherAgents(studio:false,assignment:nil,studioOwnsDesk:true).isEmpty,
                  "MacBook stays idle when Studio owns the Desk")
        let remoteChat = UUID()
        let remoteTask = try desk.makeTask(.init(chatID: remoteChat, text: "MacBook tracked thread", place: "Events Hub", chatHost: "MacBook"), source: "claude")
        let remoteSnap = desk.snapshot()
        try check(!remoteSnap.incoming.contains { $0.id == remoteTask }
                  && remoteSnap.linked?.contains { $0.id == remoteTask && $0.chatID == remoteChat && $0.chatHost == "MacBook" } == true
                  && remoteSnap.ready?.contains { $0.id == remoteChat && $0.subtitle == "On MacBook" } == true,
                  "forwarded MacBook makeTask stays linked on Studio Desk without reverting to To do")
        try check(desk.silence(.init(chatID: remoteChat, id: remoteChat, text: "Tracked from MacBook")),
                  "remote peer-hosted Ready card can be silenced")
        try check(desk.snapshot().ready?.contains { $0.id == remoteChat } != true,
                  "silenced remote peer-hosted Ready card leaves Ready")
        try check(desk.unsilence(.init(chatID: remoteChat, id: remoteChat, text: "Tracked from MacBook")),
                  "remote peer-hosted Ready card can be unsilenced")
        try desk.suggestDone(remoteTask, reason: "Holiday card sent", agentID: nil)
        try desk.complete(remoteChat)
        let remoteDone = desk.snapshot()
        try check(remoteDone.ready?.contains { $0.id == remoteChat } != true
                  && remoteDone.done?.contains { $0.id == remoteChat && $0.task == remoteTask && $0.subtitle == "On MacBook" } == true,
                  "completing a remote peer-hosted task moves it from Ready to Done without a local session")
        try desk.complete(remoteChat)
        try desk.reopen(remoteChat)
        let remoteReopened = desk.snapshot()
        try check(remoteReopened.done?.contains { $0.id == remoteChat } != true
                  && remoteReopened.ready?.contains { $0.id == remoteChat && $0.suggestedDoneReason == nil } == true,
                  "reopening a remote peer-hosted task returns it to Ready and clears suggestedDoneReason")
        try desk.hold(remoteTask, reason: "response")
        try desk.complete(remoteChat)
        try check(desk.snapshot().onHold?.contains { $0.id == remoteTask } != true
                  && desk.snapshot().done?.contains { $0.id == remoteChat } == true,
                  "completing a held remote peer-hosted task moves it to Done")
        try desk.reopen(remoteChat)
        try desk.unlink(remoteTask)
        try check(desk.tasks.first(where: { $0.id == remoteTask })?.chatHost == nil,
                  "unlinking a remote task clears chatHost")
        try desk.hold(remoteTask)
        try desk.markDone(remoteTask)
        try check(desk.snapshot().onHold?.contains { $0.id == remoteTask } != true
                  && desk.snapshot().done?.contains { $0.id == remoteTask } == true,
                  "marking an unlinked held task Done moves it straight to Done")
        try desk.dismissDone(remoteTask)
        try desk.applyMailHandoff(.init(agentID:agent.id,watcherID:mail.id,studio:false,watcher:nil),studio:false)
        try check(desk.agent(id:agent.id)?.watchers?.map(\.id) == [assigned.id], "source keeps Assigned Threads with no duplicate email watcher")
        guard let sender = runtime.session(agent.sessionID) else { throw RuntimeFailure("No agent") }
        let work = try desk.startWork(from:sender,.init(place:"Administration",title:"Posters",brief:"Prepare brief."),source:"test")
        try check(work.workingFolder == admin && work.record.hubID == hub.id && work.record.workOf == nil &&
                  work.record.pendingHandoff == nil && work.record.studioWorkingFolder == admin &&
                  desk.workThreads(of:sender).isEmpty,
                  "named Space sets folder and Hub as an independent thread with no workOf or agent work list")
        try check(work.record.sidechatOf == nil && model.sidechats(of: sender).isEmpty &&
                  model.chats(in: hub).contains { $0.id == work.id }, "agent-started thread lives independently at its own destination")
        try check(CompanionMapper.detail(sender, model:model).work == nil &&
                  CompanionMapper.detail(work, model:model).workOfTitle == nil,
                  "mobile agent and delegated thread have no attached Work strip or parent banner")
        var denied = false
        do { _ = try desk.resolveWorkPlace("../Other",from:sender) } catch { denied = true }
        try check(denied,"work placement refuses non-catalog paths")
        let legacy = try model.newChat()
        legacy.record.sidechatOf = work.id
        try check(desk.sessionMatchesAgent(legacy,agent:agent),"indirectly linked child inherits Hub")
        let unrelated = try model.newChat()
        unrelated.record.projectFolder = base + "-other"
        unrelated.setArchived(true)
        do { try sender.tell(unrelated,"Should fail",reopen:true) } catch {}
        try check(unrelated.record.archivedAt != nil,"out-of-scope archived chat stays archived")
    }

    func checkAgentProfile(_ owner: Companion.DeskAgent, _ other: Companion.DeskAgent) throws {
        guard let record = runtime.sessions.first(where: { $0.id == owner.sessionID })?.record,
              let otherRecord = runtime.sessions.first(where: { $0.id == other.sessionID })?.record else {
            throw RuntimeFailure("Missing Agent chat")
        }
        let memory = DeskMemory.forAgent(owner.id)
        let original = memory.read("instructions.md")
        defer { memory.writeInstructions(original) }
        memory.writeInstructions("Track the archery schedule.")
        let chat = ChatSession(record: record)
        chat.record.personality = .pragmatic
        for backend in [Backend.claude, .codex, .gemini] {
            chat.record.activeBackend = backend
            let note = chat.takeAgentProfileUpdate() ?? ""
            try check(note.contains(owner.name) && note.contains(owner.allScopesLabel) &&
                      note.contains("Pragmatic") && note.contains("Track the archery schedule."),
                      "\(backend) receives Agent identity, scope, personality and standing instructions")
            try check(chat.takeAgentProfileUpdate() == nil, "Unchanged profile is supplied once per provider")
        }
        try check(ChatSession(record: otherRecord).takeAgentProfileUpdate()?.contains("archery schedule") == false,
                  "A different Agent only receives its own instructions")
        memory.writeInstructions("Track the competition calendar.")
        let blocks = chat.geminiContent(for: UserMessage(text: "What's next?"), images: [])
        let prompt = blocks.compactMap { $0["text"]?.string }
        try check(prompt.last == "What's next?" && prompt.filter { $0.contains("Track the competition calendar.") }.count == 1,
                  "A live edit arrives once before the Gemini user message")
        try check(ChatSession(record: chat.record).takeAgentProfileUpdate()?.contains("competition calendar") == true,
                  "Reattached Agent chat reloads standing instructions")
        memory.writeInstructions("")
        try check(chat.takeAgentProfileUpdate()?.contains("no additional standing instructions") == true,
                  "Clearing the file supersedes stale rules")
        var run = record
        run.automationID = UUID()
        try check(ChatSession(record: run).takeAgentProfileUpdate() == nil, "Automation memory is not duplicated")
        let work = ChatSession.workThreadRecord(of: chat, anchor: chat, title: "Independent")
        try check(ChatSession(record: work).takeAgentProfileUpdate() == nil, "Work threads do not receive the Agent profile")
        var unrelated = otherRecord
        unrelated.agentID = owner.id
        try check(ChatSession(record: unrelated).takeAgentProfileUpdate() == nil, "A copied Agent ID does not transfer the profile")
    }

    func runAgentsAndDone() async throws {
    let autoBeforeTrack = desk.autoStartOverride
    // Desk Agents: scoped isolation, isolated memory, never auto-start, updateTask, suggestDone, quiet no-op runs.
    let archeryStudio = Studio(name: "USA Archery", folder: try folder("usa-archery"))
    try runtime.updateStudios(runtime.studios + [archeryStudio])
    let archeryAgent = try desk.createAgent(.init(name: "USA Archery Agent", scopeKind: "studio", scopeID: archeryStudio.id.uuidString, scopeLabel: "USA Archery"))
    let playcaseAgent = try desk.createAgent(.init(name: "PlayCase Agent", scopeKind: "studio", scopeID: playcase.id.uuidString, scopeLabel: "PlayCase Arcade"))
    try check(desk.snapshot().agents?.count == 2, "both scoped Desk Agents appear in Desk snapshot")
    try checkAgentProfile(archeryAgent, playcaseAgent)
    try await checkDraftReview(archeryAgent, playcaseAgent, archeryStudio)
    let archeryMem = DeskMemory.forAgent(archeryAgent.id)
    try check(FileManager.default.fileExists(atPath: archeryMem.directory.appendingPathComponent("instructions.md").path),
              "creating a Desk Agent seeds its isolated memory instructions.md")
    try check(FileManager.default.fileExists(atPath: archeryMem.directory.appendingPathComponent("projects.md").path),
              "creating a Desk Agent seeds projects.md for current and past projects")
    try check(archeryMem.promptText().contains("--- projects.md ---") && archeryMem.promptText().contains("## Current Projects") && archeryMem.promptText().contains("## Past Projects"),
              "DeskMemory.promptText injects projects.md into every Agent run")
    let runPrompt = ProjectAutomations.agentRunInstructions("Check ClickUp and Outlook.", title: "Daily sweep", agent: archeryAgent, memory: archeryMem, manual: false)
    try check(runPrompt.contains("projects.md") && runPrompt.contains("tell \"<CHAT_ID>\""),
              "Agent run instructions guide projects.md updates and thread delegation")
    try check(Prompts.fullInstructions(.neutral, backend: .claude, projectFolder: nil, agentID: archeryAgent.id).contains("projects.md"),
              "Agent persistent chat system instructions include its projects.md memory folder")
    try check(runtime.sessions.first { $0.id == archeryAgent.sessionID }?.record.agentID == archeryAgent.id,
              "Agent session carries agentID for env injection and Agents category")
    // Agents are their own top-level category: never in Projects, Studios, or Chats.
    let agentChatIDs: Set<UUID> = [archeryAgent.sessionID, playcaseAgent.sessionID]
    try check(!model.sidebarProjects.contains { agentChatIDs.contains($0.id) },
              "Agent sessions do not appear in sidebarProjects")
    try check(!model.chats(in: archeryStudio).contains { agentChatIDs.contains($0.id) } && !model.chats(in: playcase).contains { agentChatIDs.contains($0.id) },
              "Studio-scoped Agent sessions do not appear in their Studio's session list")
    try check(!model.sidebarChats.contains { agentChatIDs.contains($0.id) },
              "Agent sessions do not appear in sidebarChats")
    try check(agentChatIDs.isSubset(of: Set(model.sidebarAgents.map(\.id))),
              "Agent sessions appear in sidebarAgents")
    let chatList = CompanionMapper.chatList(model)
    try check(!chatList.groups.filter { $0.kind != .agents }.flatMap(\.chats).contains { agentChatIDs.contains($0.id) },
              "CompanionMapper.chatList excludes Agent sessions from Projects, Studios, and Chats groups")
    try check(chatList.groups.filter { $0.kind == .agents }.flatMap(\.chats).contains { $0.id == archeryAgent.sessionID },
              "CompanionMapper.chatList puts Agent sessions in the dedicated .agents group")
    // Agent memory read/write & path traversal protection.
    let memInitial = try desk.agentMemory(archeryAgent.id)
    try check(memInitial.files.map(\.path).prefix(2) == ["projects.md", "instructions.md"],
              "agentMemory returns core memory files starting with projects.md and instructions.md")
    let memUpdated = try desk.writeAgentMemory(archeryAgent.id, path: "projects.md", content: "# Projects (USA Archery)\n\n## Current Projects\n- Club of the Year Banner\n")
    try check(memUpdated.files.first(where: { $0.path == "projects.md" })?.content.contains("Club of the Year Banner") == true,
              "writeAgentMemory persists updated projects.md content")
    var traversalBlocked = false
    do { _ = try desk.writeAgentMemory(archeryAgent.id, path: "../escape.md", content: "nope") }
    catch { traversalBlocked = true }
    try check(traversalBlocked, "writeAgentMemory blocks path traversal outside the Agent memory directory")
    // Backward compatibility: legacy Desk/Assistants/<id>, legacy desk.json, legacy ProjectAutomation, legacy ConversationRecord.
    let legacyAgentID = UUID()
    let legacyDir = RuntimePaths.data.appendingPathComponent("Desk/Assistants/\(legacyAgentID.uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
    try Data("# Legacy memory\n".utf8).write(to: legacyDir.appendingPathComponent("projects.md"))
    try check(DeskMemory.forAgent(legacyAgentID).directory.path == legacyDir.path && DeskMemory.forAgent(legacyAgentID).read("projects.md").contains("Legacy memory"),
              "DeskMemory.forAgent transparently reads existing Desk/Assistants/<id> directories")
    let legacyDeskFile = RuntimePaths.data.appendingPathComponent("legacy-desk.json")
    let legacyDeskJSON = """
    {"revision":3,"requests":[],"tasks":[{"id":"\(UUID().uuidString)","text":"Legacy card","source":"claude","createdAt":"2026-12-08T12:00:00Z","assistantID":"\(legacyAgentID.uuidString)","lastAssistantNote":"Legacy note"}],"assistants":[{"id":"\(legacyAgentID.uuidString)","name":"Archie","scopeKind":"studio","scopeLabel":"USA Archery","sessionID":"\(UUID().uuidString)","enabled":true,"createdAt":"2026-12-08T12:00:00Z"}]}
    """
    try Data(legacyDeskJSON.utf8).write(to: legacyDeskFile)
    let loadedLegacyDesk = DeskStore(file: legacyDeskFile)
    try check(loadedLegacyDesk.agents.first?.id == legacyAgentID && loadedLegacyDesk.tasks.first?.agentID == legacyAgentID && loadedLegacyDesk.tasks.first?.lastAgentNote == "Legacy note",
              "DeskStore decodes legacy desk.json assistants and task assistantID fields")
    let legacyAutoJSON = Data("""
    {"id":"\(UUID().uuidString)","reportSessionID":"\(UUID().uuidString)","assistantID":"\(legacyAgentID.uuidString)","title":"USAA Updates","template":"custom","instructions":"Check."}
    """.utf8)
    let decodedAuto = try JSONDecoder().decode(ProjectAutomation.self, from: legacyAutoJSON)
    try check(decodedAuto.agentID == legacyAgentID, "ProjectAutomation decodes legacy assistantID key")
    let legacyGroupJSON = Data("""
    {"id":"assistants","kind":"assistants","title":"Assistants","chats":[]}
    """.utf8)
    let decodedGroup = try Companion.decoder.decode(Companion.ChatGroup.self, from: legacyGroupJSON)
    try check(decodedGroup.kind == .agents, "Companion.ChatGroup.Kind decodes legacy assistants kind as .agents")
    // Agent profile picture: set, snapshot timestamp, read, and delete.
    let tinyPNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    try desk.setAgentAvatar(archeryAgent.id, data: tinyPNG)
    try check(desk.snapshot().agents?.first { $0.id == archeryAgent.id }?.avatarUpdatedAt != nil,
              "setAgentAvatar stamps avatarUpdatedAt in Desk snapshot")
    try check((try desk.agentAvatar(archeryAgent.id))?.isEmpty == false,
              "agentAvatar returns saved image bytes")
    try desk.deleteAgentAvatar(archeryAgent.id)
    try check(desk.snapshot().agents?.first { $0.id == archeryAgent.id }?.avatarUpdatedAt == nil
              && (try desk.agentAvatar(archeryAgent.id)) == nil,
              "deleteAgentAvatar clears avatar file and snapshot timestamp")
    try await verifyOwnAvatar(archeryAgent, other: playcaseAgent)

    // Card added by an Agent auto-tags its scope, carries provenance, and NEVER auto-starts even with confidence=yes.
    desk.autoStartOverride = true
    let agentCard = try desk.add(.init(text: "Review 2026 JOAD handbook proof", note: "Samantha uploaded v2", confidence: "yes", reason: "Clear edit pass", agentID: archeryAgent.id), source: "claude")
    try check(agentCard.proposed?.name == "USA Archery" && agentCard.suggested == true && agentCard.agentName == "USA Archery Agent",
              "Agent-added card auto-tags its Studio, marks suggested, and stamps provenance")
    try check(desk.tasks.first { $0.id == agentCard.id }?.chatID == nil,
              "Agent-added card stays in To do and never auto-starts")
    // Scope isolation: PlayCase Agent cannot mutate USA Archery's card.
    var crossScopeBlocked = false
    do {
        try desk.updateTask(agentCard.id, .init(appendNote: "Wrong scope edit", agentID: playcaseAgent.id))
    } catch { crossScopeBlocked = true }
    try check(crossScopeBlocked, "cross-scope Agent updateTask is rejected (403)")
    // Same-scope update & suggest-done succeed without duplicating cards.
    try desk.updateTask(agentCard.id, .init(appendNote: "Due Friday", hold: true, holdReason: "response", agentID: archeryAgent.id))
    try check(desk.snapshot().onHold?.contains { $0.id == agentCard.id && $0.agentName == "USA Archery Agent" } == true,
              "Agent updateTask updates note and holds card in scope")
    try desk.suggestDone(agentCard.id, reason: "ClickUp task marked complete", agentID: archeryAgent.id)
    let afterSuggest = desk.snapshot().incoming.first { $0.id == agentCard.id }
    try check(afterSuggest?.suggestedDoneReason == "ClickUp task marked complete",
              "suggestDone flags card with reason and brings it back from On hold for one-tap Mark Done")
    // Quiet no-op run vs changed run reporting.
    let hadChanges = desk.recordAgentRunEnded(agentID: archeryAgent.id, runSessionID: UUID(), summary: "Updated 1 card")
    try check(hadChanges && desk.agent(id: archeryAgent.id)?.lastSummary?.contains("update") == true,
              "recordAgentRunEnded reports updates when cards changed")
    let quietRun = desk.recordAgentRunEnded(agentID: playcaseAgent.id, runSessionID: UUID(), summary: "No changes.")
    try check(!quietRun && desk.agent(id: playcaseAgent.id)?.lastSummary == "No changes",
              "recordAgentRunEnded stays quiet when nothing changed")
    // --mine scope filter returns only that Agent's scope, plus active & archived threads in scope.
    let archeryActive = try model.newChat(in: archeryStudio)
    archeryActive.setTitle("2026 JOAD Handbook")
    let archeryArchived = try model.newChat(in: archeryStudio)
    archeryArchived.setTitle("2025 Outdoor Nationals")
    archeryArchived.setArchived(true)
    let playcaseActive = try model.newChat(in: playcase)
    playcaseActive.setTitle("PlayCase Packaging")
    let mineJSON = try desk.operation(["action": "get", "mine": true, "agentID": .string(archeryAgent.id.uuidString)], agent: true)
    let mineTasks = (try? mineJSON["tasks"]?.decode([DeskStore.TaskRecord].self)) ?? []
    let mineThreads = (try? mineJSON["threads"]?.decode([DeskStore.ScopeThread].self)) ?? []
    try check(mineTasks.contains { $0.id == agentCard.id } && !mineTasks.contains { $0.text == goalTitle },
              "desk list --mine filters inventory strictly to the Agent's scope")
    try check(mineThreads.contains { $0.id == archeryActive.id && !$0.archived }
              && mineThreads.contains { $0.id == archeryArchived.id && $0.archived }
              && !mineThreads.contains { $0.id == playcaseActive.id }
              && !mineThreads.contains { $0.id == archeryAgent.sessionID },
              "desk list --mine includes active and archived threads in scope and excludes out-of-scope or self sessions")
    // Agent delegation via tell: validates scope, attributes sender to the persistent Agent,
    // allows >3 delegations per sweep, blocks out-of-scope/archived targets, and records in summary.
    let prevAgentTell = RuntimeHooks.agentTell
    RuntimeHooks.agentTell = { [desk] in try desk.prepareAgentDelegation(agentID: $0, to: $1) }
    defer { RuntimeHooks.agentTell = prevAgentTell }
    let archeryRun = try model.newChat(in: archeryStudio)
    archeryRun.record.agentID = archeryAgent.id
    archeryRun.record.automationID = UUID()
    archeryRun.setTitle("Automation · USAA Updates")
    // Mark target busy so sendAutomatic queues the <session_message> cleanly without spawning Claude.
    archeryActive.isRunning = true
    defer { archeryActive.isRunning = false }
    try archeryRun.tell(archeryActive, "Samantha sent v3 proof feedback for JOAD handbook.")
    let delegatedMsg = archeryActive.record.pendingAutomaticMessages?.last
    try check(delegatedMsg?.detail == "From \u{201C}USA Archery Agent\u{201D}"
              && delegatedMsg?.text.contains("from=\"USA Archery Agent\"") == true
              && delegatedMsg?.text.contains("session=\"\(archeryAgent.sessionID.uuidString)\"") == true,
              "delegated message attributes sender to persistent Agent name and live chat ID")
    // Out-of-scope delegation is rejected (403).
    var crossDelegateBlocked = false
    do { try archeryRun.tell(playcaseActive, "Wrong scope update") } catch { crossDelegateBlocked = true }
    try check(crossDelegateBlocked, "scoped Agent cannot delegate messages to threads outside its scope")
    // Delegating to archived thread is rejected.
    var archivedDelegateBlocked = false
    do { try archeryRun.tell(archeryArchived, "Old project update") } catch { archivedDelegateBlocked = true }
    try check(archivedDelegateBlocked, "Agent cannot delegate to an archived thread")
    // Delegating more than 3 times in a single sweep succeeds up to agentTellLimitPerTurn.
    try archeryRun.tell(archeryActive, "Second update in same sweep")
    try archeryRun.tell(archeryActive, "Third update in same sweep")
    try archeryRun.tell(archeryActive, "Fourth update in same sweep")
    let hadDelegations = desk.recordAgentRunEnded(agentID: archeryAgent.id, runSessionID: archeryRun.id, summary: "No changes.")
    try check(hadDelegations && desk.agent(id: archeryAgent.id)?.lastSummary == "4 delegated",
              "recordAgentRunEnded reports delegation count even when no Desk cards changed")

    archeryArchived.isRunning = true
    try archeryRun.tell(archeryArchived, "Follow up", reopen: true)
    try check(archeryArchived.record.archivedAt == nil && archeryArchived.record.pendingAutomaticMessages?.count == 1,
              "explicit reopen delivers to a scoped archived thread")
    archeryArchived.isRunning = false
    archeryArchived.setArchived(true)
    try testHubDelegation()

    // Multi-scope Agent: assign multiple Studios and Projects to one Agent.
    let multiProjectDir = FileManager.default.temporaryDirectory.appendingPathComponent("multi-scope-proj-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: multiProjectDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: multiProjectDir) }
    let multiProjectChat = try model.newChat()
    multiProjectChat.record.projectFolder = multiProjectDir.path
    multiProjectChat.setTitle("Website Redesign")
    let multiAgent = try desk.createAgent(.init(
        name: "Multi Agent",
        scopes: [
            .init(kind: "studio", scopeID: archeryStudio.id.uuidString, label: archeryStudio.name),
            .init(kind: "project", scopeID: multiProjectDir.path, label: multiProjectChat.projectName)
        ]
    ))
    try check(multiAgent.effectiveScopes.count == 2
              && multiAgent.displayScopeLabel == "\(archeryStudio.name) · +1"
              && multiAgent.primaryScope?.scopeID == archeryStudio.id.uuidString,
              "multi-scope Agent stores all assigned scopes with primary first and compact display label")
    try check(desk.sessionMatchesAgent(archeryActive, agent: multiAgent)
              && desk.sessionMatchesAgent(multiProjectChat, agent: multiAgent)
              && !desk.sessionMatchesAgent(playcaseActive, agent: multiAgent),
              "multi-scope Agent matches threads across all assigned Studios and Projects while excluding unassigned ones")
    let multiToolParents = ToolScopes.agentParentScopes(for: multiAgent)
    try check(multiToolParents == [.chatterbox, .studio(archeryStudio.id), .project(multiProjectDir.path)],
              "ToolScopes.agentParentScopes inherits from every assigned Studio and Project")
    let multiFilter = Companion.DeskTagFilter.forAgent(multiAgent)
    try check(multiFilter.matches(archeryStudio.name)
              && multiFilter.matches(multiProjectChat.projectName)
              && !multiFilter.matches(playcase.name),
              "DeskTagFilter.forAgent matches all assigned scopes for a multi-scope Agent")
    // Updating multi-scope Agent to include PlayCase lets it match playcaseActive; empty scopes switches to General.
    try desk.updateAgent(multiAgent.id, .init(scopes: [
        .init(kind: "studio", scopeID: playcase.id.uuidString, label: playcase.name),
        .init(kind: "project", scopeID: multiProjectDir.path, label: multiProjectChat.projectName)
    ]))
    if let updatedMulti = desk.agent(id: multiAgent.id) {
        try check(desk.sessionMatchesAgent(playcaseActive, agent: updatedMulti)
                  && desk.sessionMatchesAgent(multiProjectChat, agent: updatedMulti)
                  && !desk.sessionMatchesAgent(archeryActive, agent: updatedMulti),
                  "updateAgent replaces assigned scopes cleanly")
    }
    try desk.updateAgent(multiAgent.id, .init(scopes: []))
    if let generalMulti = desk.agent(id: multiAgent.id) {
        try check(generalMulti.isGeneralScope && generalMulti.scopeKind == "general" && generalMulti.displayScopeLabel == "General",
                  "updateAgent with empty scopes switches Agent cleanly to General")
    }

    // Approval-gated Agent scope requests: nothing changes until Shelby taps Allow.
    let prevApplyScope = RuntimeHooks.applyScopeApproval
    RuntimeHooks.applyScopeApproval = { [desk] in try desk.applyApprovedScopeChange($0) }
    defer { RuntimeHooks.applyScopeApproval = prevApplyScope }
    try desk.updateAgent(multiAgent.id, .init(scopes: [
        .init(kind: "studio", scopeID: archeryStudio.id.uuidString, label: archeryStudio.name)
    ]))
    let multiSession = model.sessions.first { $0.id == multiAgent.sessionID }!
    // Cannot request switching to General or removing the last scope.
    var generalRefused = false
    do { _ = try desk.requestAgentScopeChange(agentID: multiAgent.id, operation: "add", place: "General", reason: nil) } catch { generalRefused = true }
    try check(generalRefused, "requestAgentScopeChange refuses switching to General via prompt")
    var removeLastRefused = false
    do { _ = try desk.requestAgentScopeChange(agentID: multiAgent.id, operation: "remove", place: archeryStudio.name, reason: nil) } catch { removeLastRefused = true }
    try check(removeLastRefused, "requestAgentScopeChange refuses removing the Agent's last remaining scope")
    // Request adding PlayCase: creates pending .scope approval card; scopes unchanged until Allow.
    let addReq = try desk.requestAgentScopeChange(agentID: multiAgent.id, operation: "add", place: playcase.name, reason: "Shelby asked to watch PlayCase here too")
    let addItemID = UUID(uuidString: addReq["itemID"]?.string ?? "")!
    try check(desk.agent(id: multiAgent.id)?.effectiveScopes.count == 1,
              "pending scope request does not change Agent scopes before Allow")
    // Turn-end expiration must NOT expire Chatterbox-owned scope approvals.
    multiSession.expirePendingApprovals()
    try check(multiSession.record.items.first(where: { $0.id == addItemID })?.approvalState == .pending,
              "scope approval card stays pending across turn-end expirePendingApprovals")
    // Denying leaves scopes unchanged.
    multiSession.resolveApproval(addItemID, .denied)
    try check(desk.agent(id: multiAgent.id)?.effectiveScopes.count == 1
              && multiSession.record.items.first(where: { $0.id == addItemID })?.approvalState == .denied,
              "denying a scope approval card leaves Agent scopes unchanged")
    // Re-requesting and tapping Allow adds the scope.
    let addReq2 = try desk.requestAgentScopeChange(agentID: multiAgent.id, operation: "add", place: playcase.name, reason: "Approved")
    let addItemID2 = UUID(uuidString: addReq2["itemID"]?.string ?? "")!
    multiSession.resolveApproval(addItemID2, .approved)
    try check(desk.agent(id: multiAgent.id)?.effectiveScopes.count == 2
              && desk.agent(id: multiAgent.id)?.matchesPlaceName(playcase.name) == true
              && multiSession.record.items.first(where: { $0.id == addItemID2 })?.approvalState == .approved,
              "allowing a scope approval card adds the requested Studio to the Agent's scopes")
    // Requesting removal and tapping Allow removes PlayCase cleanly.
    let rmReq = try desk.requestAgentScopeChange(agentID: multiAgent.id, operation: "remove", place: playcase.name, reason: "No longer needed")
    let rmItemID = UUID(uuidString: rmReq["itemID"]?.string ?? "")!
    multiSession.resolveApproval(rmItemID, .approved)
    try check(desk.agent(id: multiAgent.id)?.effectiveScopes.count == 1
              && desk.agent(id: multiAgent.id)?.matchesPlaceName(playcase.name) == false,
              "allowing a remove scope approval card removes the Studio cleanly")
    let scopesInfo = try desk.operation(["action": "agentScopes", "agentID": .string(multiAgent.id.uuidString)], agent: true)
    try check((scopesInfo["available"]?.array ?? []).count >= 2,
              "agentScopes read-only action returns current scopes and available Studios/Projects")

    try desk.deleteAgent(multiAgent.id)
    desk.autoStartOverride = autoBeforeTrack

    // Dismissing individual Done cards and clearing the Done column (keeps archived sessions and source dedup).
    let dismissTaskA = try desk.add(.init(text: "Dismissable ClickUp card", origin: "clickup:dismiss_abc123"), source: "you")
    let dismissTaskB = try desk.add(.init(text: "Second completed card"), source: "you")
    let dismissTaskC = try desk.add(.init(text: "Third completed card"), source: "you")
    try desk.markDone(dismissTaskA.id)
    try desk.markDone(dismissTaskB.id)
    try desk.markDone(dismissTaskC.id)
    let doneBeforeDismiss = desk.snapshot().done ?? []
    try check(doneBeforeDismiss.contains { $0.id == dismissTaskA.id } && doneBeforeDismiss.contains { $0.id == dismissTaskB.id } && doneBeforeDismiss.contains { $0.id == dismissTaskC.id },
              "completed tasks appear in Done before dismissal")
    let afterDismissA = try deskOf(call("POST", "/v1/desk/dismiss-done", try encode(Companion.DeskSessionRequest(chatID: dismissTaskA.id))))
    try check(!(afterDismissA.done ?? []).contains { $0.id == dismissTaskA.id } && (afterDismissA.done ?? []).contains { $0.id == dismissTaskB.id },
              "POST /v1/desk/dismiss-done hides only the dismissed card from Done")
    try check(call("POST", "/v1/desk/dismiss-done", try encode(Companion.DeskSessionRequest(chatID: dismissTaskA.id))).status == 404,
              "dismissing an already-dismissed card returns 404")
    // Source dedup still prevents re-importing the dismissed ClickUp task during the 7-day window.
    let reimported = try desk.add(.init(text: "Dismissable ClickUp card", origin: "clickup:dismiss_abc123"), source: "claude")
    try check(reimported.id == dismissTaskA.id && !desk.snapshot().incoming.contains { $0.id == dismissTaskA.id } && !(desk.snapshot().done ?? []).contains { $0.id == dismissTaskA.id },
              "dismissed source-linked card is not re-imported to To do or Done")
    // Filtered clear-done dismisses only the specified IDs; unfiltered clear-done clears the rest.
    let afterFilteredClear = try deskOf(call("POST", "/v1/desk/clear-done", try encode(Companion.DeskClearDoneRequest(ids: [dismissTaskB.id]))))
    try check(!(afterFilteredClear.done ?? []).contains { $0.id == dismissTaskB.id } && (afterFilteredClear.done ?? []).contains { $0.id == dismissTaskC.id },
              "POST /v1/desk/clear-done with ids dismisses only the matching Done cards")
    let afterClearAll = try deskOf(call("POST", "/v1/desk/clear-done", Data("{}".utf8)))
    try check((afterClearAll.done ?? []).isEmpty, "POST /v1/desk/clear-done clears all remaining Done cards")
    // Socket dismissDone on an archived session keeps the session archived; unarchiving clears dismissedAt.
    let dismissChatTask = try desk.add(.init(text: "Archived session dismiss test"), source: "you")
    let dismissChat = try desk.start(dismissChatTask.id, .init(place: DeskStore.loose))
    dismissChat.isRunning = false
    try desk.complete(dismissChat.id)
    try check((desk.snapshot().done ?? []).contains { $0.id == dismissChat.id }, "completed session enters Done")
    let sockDismissed = try desk.operation(["action": "dismissDone", "id": .string(dismissChat.id.uuidString)], agent: false).decode(Companion.Desk.self)
    try check(!(sockDismissed.done ?? []).contains { $0.id == dismissChat.id } && dismissChat.record.archivedAt != nil,
              "socket dismissDone hides the card while leaving its session archived")
    dismissChat.setArchived(false)
    _ = desk.snapshot()
    try check(desk.tasks.first { $0.id == dismissChatTask.id }?.dismissedAt == nil,
              "unarchiving a dismissed task's session clears dismissedAt")

    // Permanent Desk Agent sessions (Archie, SKD, etc.) belong in Agents, never as Desk task cards.
    var permAgentRec = record("Archie", studio: archery, items: [DisplayItem(kind: .user, text: "Check inbox"), DisplayItem(kind: .assistant, text: "All clear.", phase: .final)])
    permAgentRec.agentID = archeryAgent.id
    let permAgentSession = try runtime.insert(permAgentRec)
    _ = try makeTask(permAgentSession, "Archie")
    let snapWithAgent = try deskOf(call("GET", "/v1/desk"))
    try check(!snapWithAgent.needsYou.contains { $0.chatID == permAgentSession.id }
              && !snapWithAgent.working.contains { $0.id == permAgentSession.id }
              && !(snapWithAgent.ready ?? []).contains { $0.id == permAgentSession.id },
              "permanent Agent sessions never appear as Desk task cards")

    // Starting or linking a Desk task never offers or accepts a Hub Agent session.
    let hubTask = try desk.add(.init(text: "Check inbox with Archie", place: archery.name, placeID: archery.id, placeKind: "studio"))
    let offeredAll = try desk.threads(for: hubTask.id, place: .init(kind: "studio", id: archery.id, name: archery.name, detail: nil), all: true)
    try check(!offeredAll.contains { $0.id == permAgentSession.id || $0.id == archeryAgent.sessionID },
              "Desk Start/Link thread picker excludes Hub Agent sessions")
    let startOnAgent = call("POST", "/v1/desk/\(hubTask.id)/start", try encode(Companion.DeskStartRequest(continueChat: permAgentSession.id)))
    try check(startOnAgent.status == 409, "starting a Desk task on a Hub Agent is refused (409)")
    var linkOnAgentRefused = false
    do { try desk.link(hubTask.id, .init(chatID: permAgentSession.id)) } catch let e as DeskStore.Failure where e.status == 409 { linkOnAgentRefused = true }
    try check(linkOnAgentRefused, "linking a Desk task onto a Hub Agent is refused (409)")
    try desk.ignore(hubTask.id)
    }
}
Task { @MainActor in
    do { try await DeskSuite().runAll(); exit(0) } catch { print("FAIL: \(error.localizedDescription)"); exit(1) }
}
RunLoop.main.run()
