@testable import Chatterbox
import AppKit

// Gemini (Antigravity CLI, `agy acp`) as a chat's agent, through the real ChatterboxHost and a
// fake agy (fake-agy.py) shaped like the real one's traffic (plans/gemini-agent.md):
// older records decode unchanged; a reply streams; an edit asks and the approval goes back;
// Bypass approves by itself; Stop cancels; a message sent mid-reply goes next; a new process
// resumes the same session without replaying it; a gone session starts a new one caught up;
// model, effort and mode reach agy; pictures go as image blocks.

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
setbuf(stdout, nil)

func check(_ ok: @autoclosure () throws -> Bool, _ text: String) throws {
    guard try ok() else { throw RuntimeFailure("FAIL: " + text) }
    print("PASS: \(text)")
}

@MainActor func wait(_ what: String, seconds: Double = 15, until done: () -> Bool) async throws {
    let until = Date().addingTimeInterval(seconds)
    while !done() {
        if Date() > until { throw RuntimeFailure("Timed out: \(what)") }
        try await Task.sleep(for: .milliseconds(30))
    }
}

// The usage check runs unattended: a sign-in it starts must not open a browser tab (2026-12-04,
// dozens of "Choose an account" tabs overnight). Chats keep the real `open`.
@MainActor func checkUnattendedAgyOpensNoBrowser(root: URL) throws {
    func jsonLines(_ name: String) -> [JSON] {
        ((try? String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)) ?? "")
            .split(separator: "\n").compactMap { try? JSON.parse(Data($0.utf8)) }
    }
    let usageOpen = jsonLines("agy-print-runs.jsonl").first?["open"]?.string ?? ""
    try check(usageOpen.hasSuffix("/chatterbox-agy-no-browser/open"), "the usage check finds Chatterbox's do-nothing `open` first (\(usageOpen))")
    let openRun = Process()
    openRun.executableURL = URL(fileURLWithPath: usageOpen)
    openRun.arguments = ["https://accounts.google.com/o/oauth2/auth"]
    try openRun.run(); openRun.waitUntilExit()
    try check(openRun.terminationStatus == 0, "that `open` does nothing and succeeds")
    let chatOpen = jsonLines("agy-launches.jsonl").first?["open"]?.string ?? ""
    try check(!chatOpen.isEmpty && !chatOpen.contains("chatterbox-agy-no-browser"), "a chat's agy keeps the real `open` (\(chatOpen))")
}

@MainActor func run() async throws {
    let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CHATTERBOX_DATA_DIR"]!)
    precondition(root.path.hasPrefix("/tmp/chatterbox-gemini-agent."))
    UserDefaults.standard.setVolatileDomain([
        "companionEnabled": false, "notifyNeeds": false, "notifyFinished": false, "keepMacAwake": false,
        "nextStepsEnabled": false, "claudeRemoteControl": false,
        "agyPath": root.appendingPathComponent("fake-agy.py").path,
        "claudePath": root.appendingPathComponent("no-agent").path, "codexPath": root.appendingPathComponent("no-agent").path,
    ], forName: UserDefaults.argumentDomain)
    precondition(Bundle.main.bundleIdentifier != "com.shelbyklein.Chatterbox")

    func requests() -> [JSON] {
        let text = (try? String(contentsOf: root.appendingPathComponent("agy-requests.jsonl"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").compactMap { try? JSON.parse(Data($0.utf8)) }
    }
    func methods() -> [String] { requests().compactMap { $0["method"]?.string } }
    func launches() -> Int {
        ((try? String(contentsOf: root.appendingPathComponent("agy-launches.jsonl"), encoding: .utf8)) ?? "").split(separator: "\n").count
    }

    // Older records: no `gemini` field, and they keep their agent.
    let oldClaude = #"{"id":"6F1B0D42-8C1E-4C1F-9C55-2B1A6C9C0001","title":"Old","model":"opus","effort":"","personality":"friendly","createdAt":0,"updatedAt":0,"items":[]}"#
    let decoded = try JSONDecoder().decode(ConversationRecord.self, from: Data(oldClaude.utf8))
    try check(decoded.backend == .claude && decoded.gemini == nil, "an older Claude record decodes unchanged")
    var oldCodex = decoded
    oldCodex.codex = CodexSettings(folder: root.path, canEdit: false)
    try check(oldCodex.backend == .codex, "an older Codex record keeps Codex")
    var g = decoded
    g.activeBackend = .gemini
    g.gemini = GeminiSettings(sessionId: "s1", model: "gemini-3.8-flash", effort: "low", mode: "auto")
    let again = try JSONDecoder().decode(ConversationRecord.self, from: JSONEncoder().encode(g))
    try check(again.backend == .gemini && again.gemini == g.gemini, "a Gemini record round-trips")
    try check(Backend.allCases.count == 3 && Backend.gemini.label == "Gemini" && Backend.gemini.other == .claude, "Gemini is the third agent; its sidequests go to Claude")
    try check(PermissionModes.modes(for: .gemini).map(\.id) == ["auto", "default", "accept-edits", "plan", "bypass"], "Gemini's permission modes")

    // A Gemini chat in a project folder, asking before edits.
    let folder = root.appendingPathComponent("Project")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var record = ConversationRecord(title: "Gemini chat", model: "opus", effort: "", personality: .neutral)
    record.projectFolder = folder.path
    let chat = ChatSession(record: record)
    chat.setBackend(.gemini)
    try check(chat.record.backend == .gemini && chat.record.gemini != nil, "switching a chat to Gemini sets it up")
    chat.setMode("default")

    chat.send("Say hello")
    try await wait("first reply") { !chat.isRunning && chat.items.contains { $0.kind == .assistant } }
    let hello = chat.items.last { $0.kind == .assistant }
    try check(hello?.text == "Hello from Gemini." && hello?.phase == .final, "a reply streams in pieces and ends final")
    try check(chat.items.contains { $0.kind == .thought && $0.text == "Thinking it over." }, "its thinking shows")
    try check(chat.contextUsage[.gemini]?.used == 12345, "the context meter reads agy's usage")
    try await wait("Gemini's limits read after the reply") { !UsageLimits.shared.gemini.isEmpty }
    try check(abs((UsageLimits.shared.gemini.first?.utilization ?? 0) - 0.25) < 0.0001, "after a reply, the usage meter reads agy's limits")
    try checkUnattendedAgyOpensNoBrowser(root: root)
    let first = requests().first { $0["method"]?.string == "session/prompt" }
    let firstText = (first?["params"]?["prompt"]?.array ?? []).compactMap { $0["text"]?.string }.joined(separator: "\n")
    try check(firstText.contains("Say hello") && firstText.count > 200, "a new session's first prompt carries the instructions, then the message")
    try check(methods().prefix(2) == ["initialize", "session/new"], "agy is initialized, then a session opened")
    try check(requests().contains { $0["method"]?.string == "session/set_mode" && $0["params"]?["modeId"]?.string == "default" }, "the chat's mode reaches agy")
    let session = chat.record.gemini?.sessionId
    try check(session?.hasPrefix("fake-session-") == true, "the session id is kept on the chat")

    // An edit asks first; approving it goes back to agy.
    chat.send("Please edit the file")
    try await wait("the approval card") { chat.items.contains { $0.kind == .approval && $0.approvalState == .pending } }
    let card = chat.items.last { $0.kind == .approval }!
    try check(card.text == "Gemini wants to edit hello.txt" && card.detail?.contains("hi") == true, "the card names the file and shows the change")
    chat.resolveApproval(card.id, .approved)
    try await wait("the edit's reply") { !chat.isRunning }
    try check(FileManager.default.fileExists(atPath: folder.appendingPathComponent("hello.txt").path), "approved, agy made the edit")
    let tool = chat.items.last { $0.kind == .tool }
    try check(tool?.text == "Edit hello.txt" && tool?.toolState == .done, "the tool row is named for the file and done")
    try check(chat.items.last { $0.kind == .assistant }?.text == "Wrote hello.txt.", "then its reply")
    try check(requests().contains { $0["method"] == nil && $0["result"]?["outcome"]?["optionId"]?.string == "allow" }, "the approval went back as Allow")

    // Bypass: no card, approved here.
    chat.setMode("bypass")
    try FileManager.default.removeItem(at: folder.appendingPathComponent("hello.txt"))
    let cards = chat.items.filter { $0.kind == .approval }.count
    chat.send("edit it again")
    try await wait("the bypassed edit") { !chat.isRunning && chat.items.last { $0.kind == .assistant }?.text == "Wrote hello.txt." && chat.items.filter { $0.kind == .tool }.count == 2 }
    try check(chat.items.filter { $0.kind == .approval }.count == cards, "Bypass approves without a card")
    try check(requests().contains { $0["method"]?.string == "session/set_mode" && $0["params"]?["modeId"]?.string == "auto" }, "Bypass runs agy in Auto")

    chat.send("context-notice-check")
    try await wait("context edit result") { !chat.isRunning }
    try check(chat.items.filter(\.isContextEdit).map(\.text) == ["CONTEXT.md updated\nHandbook"],
              "Gemini status-only completion remembers the initial edit location")
    // Stop, and a message sent mid-reply stays queued after the turn ends until the user sends it.
    chat.send("count slow please")
    try await wait("the slow reply") { chat.items.last { $0.kind == .assistant }?.text == "Counting: 1 2 3" }
    chat.send("And then this")
    let queuedID = chat.items.last!.id
    try check(chat.items.last?.queued == true, "a message sent mid-reply waits, marked queued")
    chat.interrupt()
    try await wait("Stop to end the slow reply") { !chat.isRunning }
    try check(methods().contains("session/cancel"), "Stop cancels the turn")
    try check(chat.items.contains { $0.kind == .notice && $0.text.hasPrefix("Stopped") }, "the transcript says it stopped")
    try check(chat.queuedItems.map(\.id) == [queuedID], "stopping leaves the queued message waiting for the user")
    chat.sendQueuedNow(queuedID)
    try await wait("the queued message's reply") { !chat.isRunning && chat.items.last { $0.kind == .assistant }?.text == "Hello from Gemini." }
    try check(!chat.items.contains { $0.queued == true }, "sending the queued message clears its queued state")

    // agy wedged: the answer came but the turn never ends, and it ignores Stop. Stop still
    // ends it, restarts the process, and the next message resumes the same session.
    ChatSession.geminiStopGrace = .milliseconds(600)
    let wedgedSession = chat.record.gemini?.sessionId
    chat.send("wedge now")
    try await wait("the wedged answer") { chat.items.last { $0.kind == .assistant }?.text == "All done." }
    // A model meant for Claude, picked while Gemini is answering, waits with the switch.
    let geminiModel = chat.record.gemini?.model
    CompanionMapper.apply(.init(backend: "claude", model: "opus"), to: chat)
    try check(chat.record.backend == .gemini && chat.record.gemini?.model == geminiModel,
              "a Claude model picked mid-reply doesn't land on Gemini")
    chat.interrupt()
    try await wait("Stop to end the wedged reply", seconds: 5) { !chat.isRunning }
    try check(chat.geminiProcess == nil && chat.record.gemini?.sessionId == wedgedSession, "an unanswered Stop ends the reply and restarts the process, keeping the session")
    try check(chat.items.contains { $0.kind == .notice && $0.text.hasPrefix("Stopped") }, "and the chat says it stopped")
    // The switch picked mid-reply happens once it ends, with the Claude model it came with.
    try await wait("the held switch to Claude") { chat.record.backend == .claude }
    try check(chat.record.model == "opus" && chat.record.gemini?.model == geminiModel, "the held switch lands once the reply ends, with its model")
    chat.setBackend(.gemini)
    chat.send("Say hello once more")
    try await wait("the reply after the wedge") { !chat.isRunning && chat.items.last { $0.kind == .assistant }?.text == "Hello from Gemini." }
    try check(requests().filter { $0["method"]?.string == "session/resume" && $0["params"]?["sessionId"]?.string == wedgedSession }.count >= 1, "the next message resumes the same session")
    ChatSession.geminiStopGrace = .seconds(10)

    // agy answers, has a last thought, then stays silent with the turn open: a quiet stretch
    // with nothing running ends the turn, and a message sent meanwhile stays queued until sent.
    ChatSession.geminiQuietLimit = .milliseconds(900); ChatSession.geminiQuietCheck = .milliseconds(150)
    let lingerSession = chat.record.gemini?.sessionId
    chat.send("linger please")
    try await wait("the lingering answer") { chat.items.last { $0.kind == .thought }?.text == "Wrapping up." }
    chat.send("And then say hello")
    let lingerQueuedID = chat.items.last!.id
    try check(chat.items.last?.queued == true, "a message sent while it lingers is queued")
    try await wait("the quiet turn to close without auto-sending", seconds: 15) { !chat.isRunning }
    try check(chat.queuedItems.map(\.id) == [lingerQueuedID], "the quiet turn ended and left the queued message for the user")
    chat.sendQueuedNow(lingerQueuedID)
    try await wait("the explicitly sent queued message to be answered", seconds: 15) {
        !chat.isRunning && chat.items.last { $0.kind == .assistant }?.text == "Hello from Gemini."
    }
    try check(chat.record.gemini?.sessionId == lingerSession && !chat.items.contains { $0.queued == true }, "the quiet turn ended by itself, and the queued message went to the same session when sent")
    // A tool still running isn't "quiet after answering", however long it's silent.
    chat.send("quiet tool run")
    try await wait("the quiet tool") { chat.items.last { $0.kind == .tool }?.text == "Run the build" }
    try await Task.sleep(for: .seconds(2.5))
    try check(chat.isRunning, "a turn with a tool still running isn't ended for being quiet")
    ChatSession.geminiStopGrace = .seconds(5)
    chat.interrupt()
    try await wait("Stop on the quiet tool", seconds: 8) { !chat.isRunning }
    ChatSession.geminiStopGrace = .seconds(10)
    ChatSession.geminiQuietLimit = .seconds(180); ChatSession.geminiQuietCheck = .seconds(15)

    // Model and effort reach agy.
    chat.setGeminiModel("gemini-3.8-flash")
    chat.setGeminiEffort("low")
    try await wait("settings sent") { requests().contains { $0["params"]?["configId"]?.string == "thought_level" && $0["params"]?["value"]?.string == "low" } }
    try check(requests().contains { $0["params"]?["configId"]?.string == "model" && $0["params"]?["value"]?.string == "gemini-3.8-flash" }, "the model reaches agy")
    try check(chat.settingsDescription == "Gemini \u{00B7} Gemini 3.8 Flash \u{00B7} Low effort", "the chat names its Gemini model and effort")
    try check(GeminiModels.shared.models.map(\.id) == ["gemini-4-neon", "gemini-3.8-flash"], "the model list is agy's Gemini models (not its Claude ones)")

    // A new process resumes the same session without a replay.
    let before = launches()
    await chat.restartThread()
    chat.send("Say hello again")
    try await wait("the reply after restart") { !chat.isRunning && chat.items.filter { $0.kind == .assistant && $0.text == "Hello from Gemini." }.count >= 3 }
    try check(launches() == before + 1, "restarting starts a new agy process")
    try check(requests().contains { $0["method"]?.string == "session/resume" && $0["params"]?["sessionId"]?.string == session }, "it resumes the same session")
    try check(chat.record.gemini?.sessionId == session && !chat.items.contains { $0.text.contains("REPLAYED") }, "same session, nothing replayed into the chat")

    // An idle process is released; the next message's new process resumes the same session.
    let runtime = try ConversationRuntime(root: root.appendingPathComponent("runtime-\(UUID().uuidString.prefix(6))"))
    var idleRecord = ConversationRecord(title: "Idle", model: "opus", effort: "", personality: .neutral)
    idleRecord.projectFolder = folder.path
    idleRecord.activeBackend = .gemini
    idleRecord.gemini = GeminiSettings(mode: "auto")
    let idle = try runtime.insert(idleRecord)
    idle.send("Say hello")
    try await wait("the idle chat's reply") { !idle.isRunning && idle.items.contains { $0.kind == .assistant } }
    let idleSession = idle.record.gemini?.sessionId
    let start = Date()
    runtime.releaseIdleAgents(now: start)
    runtime.releaseIdleAgents(now: start.addingTimeInterval(60))
    try check(idle.geminiProcess != nil, "a warm Gemini process is kept before the idle timeout")
    runtime.releaseIdleAgents(now: start.addingTimeInterval(400))
    try check(idle.geminiProcess == nil && idle.record.gemini?.sessionId == idleSession, "an idle Gemini process is released, its session kept")
    idle.send("Say hello again")
    try await wait("the reply after idle release") { !idle.isRunning && idle.items.filter { $0.kind == .assistant }.count == 2 }
    try check(requests().filter { $0["method"]?.string == "session/resume" && $0["params"]?["sessionId"]?.string == idleSession }.count == 1,
              "the next message resumes the same session in a new process")
    idle.shutdown()

    // A session agy no longer has: a new one, caught up on the chat.
    chat.record.gemini?.sessionId = "gone"
    await chat.restartThread()
    chat.send("Still there?")
    try await wait("the reply in a new session") { !chat.isRunning && chat.record.gemini?.sessionId?.hasPrefix("fake-session-") == true && chat.record.gemini?.sessionId != session }
    let caughtUp = requests().last { $0["method"]?.string == "session/prompt" }
    let caughtText = (caughtUp?["params"]?["prompt"]?.array ?? []).compactMap { $0["text"]?.string }.joined(separator: "\n")
    try check(caughtText.contains("Wrote hello.txt.") && caughtText.contains("Still there?"), "a gone session is replaced by one caught up on the chat")
    try check(chat.items.contains { $0.kind == .notice && $0.text.contains("Couldn't reopen the earlier Gemini session") }, "and the chat says so")

    // Interactive question card (ACP elicitation/create): answer, custom Other, and skip.
    let initReq = requests().first { $0["method"]?.string == "initialize" }
    try check(initReq?["params"]?["clientCapabilities"]?["elicitation"]?["form"] != nil, "initialize advertises form elicitation support")
    chat.send("Ask me a question")
    try await wait("the question card") { chat.items.contains { $0.kind == .questions && $0.approvalState == .pending } }
    let qCard = chat.items.last { $0.kind == .questions }!
    try check(qCard.questions?.map(\.id) == ["q1", "q2"] && qCard.questions?[0].question == "Favorite color?" && qCard.questions?[1].multiSelect == true,
              "elicitation/create maps to an ordered question card with single and multi-select")
    chat.answerQuestions(qCard.id, answers: ["q1": ["Blue"], "q2": ["Cheese", "Mushrooms"]])
    try await wait("the answered question reply") { !chat.isRunning && chat.items.last { $0.kind == .assistant }?.text.hasPrefix("Answered:") == true }
    let qReply = chat.items.last { $0.kind == .assistant }?.text ?? ""
    try check(qReply.contains(#""q1": "2""#) && qReply.contains(#""q2": ["1"]"#) && qReply.contains(#""q2_other": "Mushrooms""#) && !qReply.contains("q1_other"),
              "answers map preset options to const values and custom answers to _other")
    chat.send("Ask another question to skip")
    try await wait("the second question card") { chat.items.last { $0.kind == .questions }?.approvalState == .pending }
    let skipCard = chat.items.last { $0.kind == .questions }!
    chat.answerQuestions(skipCard.id, answers: nil)
    try await wait("the skipped question reply") { !chat.isRunning && chat.items.last { $0.kind == .assistant }?.text == "Skipped questions." }
    try check(chat.items.last { $0.kind == .questions }?.approvalState == .denied, "skipping sends decline and marks the card denied")

    // Settings -> Tools MCP servers reach agy on session/resume when Tools change.
    let launchesBeforeTools = launches()
    try ToolScopes.save([
        "chatterbox": ToolSet(servers: [
            ToolServer(name: "linear", kind: .url, url: "https://mcp.linear.app/mcp", agents: [.gemini]),
            ToolServer(name: "local-mcp", kind: .command, command: "/usr/bin/env", args: ["mcp"], env: ["MODE": "dev"], agents: [.gemini]),
            ToolServer(name: "claude-only", kind: .url, url: "https://claude.only/mcp", agents: [.claude]),
        ])
    ])
    chat.send("Say hello with tools")
    try await wait("the reply after tools change") { !chat.isRunning && launches() == launchesBeforeTools + 1 }
    let resumeWithTools = requests().last { $0["method"]?.string == "session/resume" }
    let sentServers = resumeWithTools?["params"]?["mcpServers"]?.array ?? []
    let sentNames = sentServers.compactMap { $0["name"]?.string }
    try check(sentNames == ["linear", "local-mcp"], "Tools MCP servers for Gemini reach agy on resume, excluding Claude-only ones")
    let localSpec = sentServers.first { $0["name"]?.string == "local-mcp" }
    try check(localSpec?["command"]?.string == "/usr/bin/env" && localSpec?["env"]?.array?.first?["name"]?.string == "MODE",
              "stdio MCP server carries command, args and env array")
    try ToolScopes.save([:])

    // Pictures go as image blocks, and Gemini tracks cumulative inline media against its 24 MB budget.
    let png = root.appendingPathComponent("dot.png")
    let image = NSImage(size: NSSize(width: 2, height: 2)); image.lockFocus(); NSColor.red.drawSwatch(in: NSRect(x: 0, y: 0, width: 2, height: 2)); image.unlockFocus()
    let pngData = NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!
    try pngData.write(to: png)
    let mediaBefore = chat.geminiMediaBudget?.bytes ?? -1
    try check(mediaBefore == 0, "a Gemini chat starts at 0 bytes of inline media")
    chat.send("What's this?", attachments: [Attachment(name: "dot.png", path: png.path, mediaType: "image/png", kind: .image)])
    try await wait("the picture's reply") { !chat.isRunning && requests().last { $0["method"]?.string == "session/prompt" }.map { ($0["params"]?["prompt"]?.array ?? []).contains { $0["type"]?.string == "image" } } == true }
    let block = (requests().last { $0["method"]?.string == "session/prompt" }?["params"]?["prompt"]?.array ?? []).first { $0["type"]?.string == "image" }
    try check(block?["mimeType"]?.string == "image/png" && (block?["data"]?.string?.isEmpty == false), "a picture goes as an image block")
    try check(chat.geminiMediaBudget?.bytes == pngData.count && chat.geminiMediaBudget?.isFull == false,
              "sending an image adds its byte size to Gemini's inline media budget")
    let geminiDetail = CompanionMapper.detail(chat, model: AppModel())
    try check(geminiDetail.geminiMediaBytes == pngData.count && geminiDetail.geminiMediaExceeded == nil,
              "CompanionMapper.detail reports Gemini inline media usage")
    // Non-Gemini chats never expose a Gemini media budget.
    let claudeChat = ChatSession(record: ConversationRecord(title: "Claude only", model: "opus", effort: "", personality: .neutral))
    try check(claudeChat.geminiMediaBudget == nil && CompanionMapper.detail(claudeChat, model: AppModel()).geminiMediaBytes == nil,
              "Claude chats do not report a Gemini media budget")
    // Receiving agy's inline media budget error marks the session full and suggests clearing media.
    chat.noteGeminiError("agent executor error: resolving message[238] media: mediaresolve: request inline media budget exceeded: request media exceeds limit 25165824 gemini")
    try check(chat.geminiMediaBudget?.isFull == true && chat.record.gemini?.mediaBudgetExceeded == true,
              "inline media budget error marks the Gemini session full")
    try check(chat.items.last { $0.kind == .notice }?.text.contains("Clear Media") == true,
              "inline media budget error posts a notice recommending Clear Media")
    let fullDetail = CompanionMapper.detail(chat, model: AppModel())
    try check(fullDetail.geminiMediaExceeded == true && (fullDetail.geminiMediaBytes ?? 0) >= GeminiMediaBudget.limit,
              "CompanionMapper.detail marks a full Gemini session as exceeded")

    // Clearing Gemini media resets the same thread (even a project thread) to 0 / 24 MB and opens a fresh text-only Gemini session.
    let beforeClearSession = chat.record.gemini?.sessionId
    chat.clearGeminiMedia()
    try check(chat.record.gemini?.sessionId == nil && chat.record.gemini?.inlineMediaBytes == 0 && chat.record.gemini?.mediaBudgetExceeded == nil,
              "clearGeminiMedia detaches the old Gemini session and resets media usage to 0")
    try check(chat.geminiMediaBudget?.bytes == 0 && chat.geminiMediaBudget?.isFull == false,
              "clearGeminiMedia clears the full budget state immediately")
    let clearedDetail = CompanionMapper.detail(chat, model: AppModel())
    try check(clearedDetail.geminiMediaBytes == 0 && clearedDetail.geminiMediaExceeded == nil,
              "CompanionMapper.detail reports 0 / 24 MB after clearGeminiMedia")
    chat.send("Continue after clearing media")
    try await wait("reply after clearing media") { !chat.isRunning && chat.record.gemini?.sessionId?.hasPrefix("fake-session-") == true }
    let afterClearPrompt = requests().last { $0["method"]?.string == "session/prompt" }
    let afterClearBlocks = afterClearPrompt?["params"]?["prompt"]?.array ?? []
    let afterClearText = afterClearBlocks.compactMap { $0["text"]?.string }.joined(separator: "\n")
    try check(chat.record.gemini?.sessionId != beforeClearSession && afterClearText.contains("Continue after clearing media") && !afterClearBlocks.contains { $0["type"]?.string == "image" },
              "after clearGeminiMedia, the next message opens a fresh Gemini session with text history and no re-sent image blocks")
    try check(chat.geminiMediaBudget?.bytes == 0 && chat.geminiMediaBudget?.isFull == false,
              "fresh Gemini session after clearGeminiMedia stays at 0 bytes without backfilling old images")

    // Forking a Gemini chat clears the fork's session so it never shares agy memory with the original.
    let forkModel = AppModel()
    var origRec = ConversationRecord(title: "Magazine", model: "opus", effort: "", personality: .neutral)
    origRec.activeBackend = .gemini
    origRec.gemini = GeminiSettings(sessionId: "shared-mag-session", model: "gemini-4-neon", effort: "high", mode: "bypass",
                                    inlineMediaBytes: GeminiMediaBudget.limit, mediaBudgetExceeded: true)
    origRec.geminiHost = HostLink(processID: "gemini-orig-proc", offset: 42, running: false)
    let firstMsg = DisplayItem(kind: .user, text: "V6 magazine edits")
    origRec.items = [firstMsg, DisplayItem(kind: .assistant, text: "All V6 magazine edits are done.", phase: .final)]
    origRec.geminiSeenThrough = firstMsg.id
    let origSession = forkModel.insertSession(origRec)
    try check(origSession.geminiMediaBudget?.isFull == true, "original Gemini session starts full before fork")
    let forked = forkModel.fork(origSession)!
    try check(forked.record.gemini?.sessionId == nil && forked.record.geminiHost == nil && forked.record.geminiSeenThrough == nil,
              "forking a Gemini chat clears its sessionId, host link and seen marker")
    try check(forked.record.gemini?.inlineMediaBytes == nil && forked.record.gemini?.mediaBudgetExceeded == nil && forked.geminiMediaBudget?.bytes == 0 && forked.geminiMediaBudget?.isFull == false,
              "forking resets the fork's Gemini inline media budget to 0")
    try check(forked.record.gemini?.model == "gemini-4-neon" && forked.record.gemini?.effort == "high" && forked.record.gemini?.mode == "bypass",
              "forking preserves Gemini model, effort and mode")
    try check(origSession.record.gemini?.sessionId == "shared-mag-session" && origSession.geminiMediaBudget?.isFull == true,
              "forking leaves the original chat's Gemini session and media budget untouched")
    forked.send("Now design the cover")
    try await wait("forked chat reply") { !forked.isRunning && forked.record.gemini?.sessionId?.hasPrefix("fake-session-") == true }
    let forkPrompt = requests().last { $0["method"]?.string == "session/prompt" }
    let forkPromptText = (forkPrompt?["params"]?["prompt"]?.array ?? []).compactMap { $0["text"]?.string }.joined(separator: "\n")
    try check(forked.record.gemini?.sessionId != "shared-mag-session" && forkPromptText.contains("V6 magazine edits") && forkPromptText.contains("Now design the cover"),
              "a forked Gemini chat opens a brand-new session caught up on its own transcript")
    forked.shutdown()

    // Startup repair splits any existing chats that accidentally share a Gemini session ID.
    let splitRuntime = try ConversationRuntime(root: root.appendingPathComponent("split-\(UUID().uuidString.prefix(6))"))
    var recA = ConversationRecord(title: "2027 Outdoor Magazine", model: "opus", effort: "", personality: .neutral)
    recA.activeBackend = .gemini
    recA.gemini = GeminiSettings(sessionId: "dup-session-1", model: "gemini-4-neon", mode: "bypass")
    var recB = ConversationRecord(title: "2027 Mag Cover", model: "opus", effort: "", personality: .neutral)
    recB.activeBackend = .gemini
    recB.gemini = GeminiSettings(sessionId: "dup-session-1", model: "gemini-4-neon", mode: "bypass")
    var recC = ConversationRecord(title: "Unrelated Gemini", model: "opus", effort: "", personality: .neutral)
    recC.activeBackend = .gemini
    recC.gemini = GeminiSettings(sessionId: "unique-session-2", model: "gemini-4-neon", mode: "auto")
    let sessA = try splitRuntime.insert(recA)
    let sessB = try splitRuntime.insert(recB)
    let sessC = try splitRuntime.insert(recC)
    splitRuntime.splitSharedGeminiSessions()
    try check(sessA.record.gemini?.sessionId == nil && sessB.record.gemini?.sessionId == nil && sessC.record.gemini?.sessionId == "unique-session-2",
              "splitSharedGeminiSessions detaches both chats sharing a Gemini session ID while keeping unique ones")

    chat.shutdown()
    print("ALL PASS")
}

Task { @MainActor in
    do { try await run(); exit(0) } catch { print(error.localizedDescription); exit(1) }
}
app.run()
