import Foundation
import Darwin

func check(_ condition: @autoclosure () -> Bool, _ message:String) throws {
    guard condition() else {throw RuntimeFailure(message)}
    print("PASS \(message)")
}
@MainActor func wait(_ message:String, until predicate: () -> Bool) async throws {
    let until=Date().addingTimeInterval(8)
    while !predicate() { if Date()>until { throw RuntimeFailure("Timed out: \(message)") };try await Task.sleep(for:.milliseconds(20)) }
}
@MainActor func test() async throws {
    let root=RuntimePaths.data
    UserDefaults.standard.setVolatileDomain([
        "claudePath":ProcessInfo.processInfo.environment["FAKE_PROVIDER"]!,"codexPath":ProcessInfo.processInfo.environment["FAKE_PROVIDER"]!,
        // Never the real agy (Gemini's lifecycle is test-gemini-agent.sh, with its own fake).
        "agyPath":root.appendingPathComponent("no-agy").path,
        "remoteControlClaudeChats":false
    ], forName:UserDefaults.argumentDomain)
    var runtime:ConversationRuntime?=try ConversationRuntime(root:root)
    await runtime!.resume()
    do { let second=try ConversationRuntime(root:root);_ = second;throw RuntimeFailure("Duplicate writer accepted") }
    catch {try check(error.localizedDescription.contains("active writer"),"duplicate writer refused")}
    // The return connection is a dedicated thread client, never a full daemon proxy.
    do {
        let r = runtime!
        let key = UUID().uuidString
        let request = RuntimeRequest(id:key,operation:"studio.newChat",body:["title":"Independent on laptop"])
        let first = try ThreadReturn.respond(request,runtime:r)
        let retry = try ThreadReturn.respond(request,runtime:r)
        try check(first == retry && r.sessions.count == 1,"remote creation is idempotent")
        guard let id = first["record"]?["id"]?.string.flatMap(UUID.init(uuidString:)), let chat = r.session(id) else { throw RuntimeFailure("created chat missing") }
        try r.updateDraft(chat,text:"private local draft",attachments:[])
        let list = try ThreadReturn.respond(.init(operation:"list",body:["summaryOnly":true]),runtime:r)
        try check(list.array?.count == 1 && list.array?.first?["draft"] == nil &&
                  list.array?.first?["record"]?["items"]?.array?.isEmpty == true, "directory contains metadata only")
        for op in ["shell","delete","answer","approve","preferences","getPreferences","sendNow"] {
            let blocked = try? ThreadReturn.respond(.init(operation:op,body:["chatID":.string(id.uuidString)]),runtime:r)
            try check(blocked == nil, "thread return rejects " + op)
        }
        let doodles = try ThreadReturn.respond(.init(operation:"doodles",body:["action":"list"]),runtime:r)
        try check(doodles["reports"]?.array?.isEmpty == true && doodles["paths"] == nil, "the Studio can ask for this Mac's doodles, without their paths")
        let noPage = try? ThreadReturn.respond(.init(operation:"doodles",body:["action":"page","id":"/etc/passwd"]),runtime:r)
        try check(noPage == nil, "but not for a file")
        let shortcut = try? ThreadReturn.respond(.init(operation:"send",body:["chatID":.string(id.uuidString),"text":"!not-a-message"]),runtime:r)
        try check(shortcut == nil && chat.items.isEmpty && chat.draft == "private local draft", "shell shortcut refused and draft preserved")
        let detail = try ThreadReturn.respond(.init(operation:"get",body:["chatID":.string(id.uuidString)]),runtime:r)
        try check(detail["draft"] == nil && detail["record"]?["codex"] == nil, "opening remote chat excludes local draft and provider IDs")
        try r.updateDraft(chat,text:"",attachments:[])
        let send = RuntimeRequest(operation:"send",body:["chatID":.string(id.uuidString),"text":"Cross-host test"])
        let ack = try ThreadReturn.respond(send, runtime:r)
        let again = try ThreadReturn.respond(send, runtime:r)
        try await wait("cross-host reply") { !chat.isRunning }
        try check(ack == again && chat.items.filter { $0.kind == .user && $0.text == "Cross-host test" }.count == 1,
                  "one user message after cross-host send and retry")
        chat.setArchived(true)
        let after = try ThreadReturn.respond(.init(operation:"list",body:["summaryOnly":true]),runtime:r)
        try check(after.array?.isEmpty == true, "archived rows drop out of the shared directory")
    }
    // EasyCLIProxy was removed (2026-12-09): even with its old preferences left on, Claude
    // launches directly.
    AppPreferences.defaults.set(true, forKey:"easyCLIProxyEnabled")
    AppPreferences.defaults.set(true, forKey:"proxyClaudeChats")
    var directRecord=ConversationRecord(model:"default",effort:"",personality:.neutral)
    directRecord.activeBackend = .claude
    let directSession=ChatSession(record:directRecord)
    try check(directSession.claudeLaunchEnvironment["ANTHROPIC_BASE_URL"] == nil,"Claude launches directly, old proxy preferences ignored")
    AppPreferences.defaults.removeObject(forKey:"easyCLIProxyEnabled")
    AppPreferences.defaults.removeObject(forKey:"proxyClaudeChats")
    // Studio client creates an empty, host-owned record. It cannot inject
    // a directory or silently fall back to a standalone chat.
    do {
        let host = DaemonContext(runtime!)
        let folder = root.appendingPathComponent("Test Hub/Space").path
        let hub = Hub(name: "Test Hub", folder: root.appendingPathComponent("Test Hub").path,
                      spokes: [.init(kind: .project, target: folder)])
        try runtime!.updateHubs([hub])
        let count = runtime!.sessions.count
        let invalid: [JSON] = [
            ["title":"Missing", "hub":.string(UUID().uuidString)],
            ["title":"Unknown space", "hub":.string(hub.id.uuidString), "space":.string(root.path)],
            ["title":"No hub", "space":.string(folder)],
            ["title":"Missing category", "category":.string(UUID().uuidString)]
        ]
        for body in invalid {
            let bad = try? host.createStudioThread(body)
            try check(bad == nil && runtime!.sessions.count == count, "invalid remote place creates no thread")
        }
        let created = try host.createStudioThread(["title":"  Posters  ", "hub":.string(hub.id.uuidString),
                "space":.string((folder as NSString).abbreviatingWithTildeInPath), "backend":"codex"])
        try check(created.record.hubID == hub.id && created.record.studioWorkingFolder == RuntimePaths.normalize(folder)
            && created.record.backend == .codex && created.title == "Posters" && !created.isRunning && created.items.isEmpty,
            "new thread uses the selected host’s own Space and stays empty")
        // Where each thread belongs, as the other Mac is told: the grouping the phone gets.
        func made(_ title: String, _ edit: (inout ConversationRecord) -> Void) throws -> ChatSession {
            var record = ConversationRecord(model:"default",effort:"",personality:.neutral)
            record.title = title
            edit(&record)
            return try runtime!.insert(record)
        }
        let loose = try made("Loose") { _ in }
        let looseSide = try made("Loose sidechat") { $0.sidechatOf = loose.id }
        let quest = try made("Hub sidequest") { $0.sidequestOf = created.id }
        let spaceProject = try made("Space project") { $0.projectFolder = folder }
        let places = DaemonContext(runtime!).threadPlaces()
        let home = (RuntimePaths.normalize(folder) as NSString).abbreviatingWithTildeInPath
        try check(places[loose.id] == .init(chat:true,nested:false) && places[looseSide.id] == .init(chat:true,nested:true),
                  "an independent chat and its Sidechat belong in Chats")
        try check(places[created.id] == .init(chat:false,nested:false,hubID:hub.id,folder:home), "a Hub thread belongs in its Hub and Space")
        try check(places[quest.id]?.chat == false && places[quest.id]?.nested == true && places[quest.id]?.hubID == hub.id,
                  "a Hub thread's sidequest goes with it, not in Chats")
        try check(places[spaceProject.id] == .init(chat:false,nested:false,folder:home), "a Space's project is in no Chats list")
        let rows = try ThreadReturn.respond(.init(operation:"list",body:["summaryOnly":true]),runtime:runtime!).array ?? []
        let sent = Dictionary(uniqueKeysWithValues: try rows.map { ($0["record"]?["id"]?.string ?? "", try $0["place"]?.decode(ThreadPlace.self)) })
        try check(rows.count == places.count && places.allSatisfy { sent[$0.key.uuidString] == $0.value }, "every row the other Mac gets says where it belongs")
        for chat in [loose, looseSide, quest, spaceProject] { chat.setArchived(true) }
    }
    // Companion-created Studio chats persist unrestricted modes for both agents.
    do {
    let studio=Studio(name:"Permissions",folder:root.path)
    let context=DaemonContext(runtime!)
    for backend in Backend.allCases {
        let created=try context.newChat(in:studio,backend:backend)
        try check(created.record.backend == backend && created.record.claudeModeID == "bypassPermissions" && created.record.codex?.modeID == "fullAccess","\(backend) Studio creation permission defaults")
        try check(created.record.codex?.folder == studio.folder,"\(backend) Studio Codex working folder")
        let data=try Data(contentsOf:root.appendingPathComponent("Conversations/\(created.id.uuidString).json"))
        let decoder=JSONDecoder();decoder.dateDecodingStrategy = .iso8601
        let saved=try decoder.decode(ConversationRecord.self,from:data)
        try check(saved.claudeModeID == "bypassPermissions" && saved.codex?.modeID == "fullAccess","\(backend) Studio permission defaults durable")
    }
    }
    // Claude's own process and Codex's shared app-server; Gemini's is covered by test-gemini-agent.sh.
    for backend in [Backend.claude, .codex] {
        var r=ConversationRecord(model:"default",effort:"",personality:.neutral)
        r.activeBackend=backend
        r.projectFolder=root.path
        if backend == .codex {r.codex=CodexSettings(folder:root.path,canEdit:false,mode:"readOnly")}
        let s=try runtime!.insert(r)
        s.send("hello")
        try await wait("\(backend) reply") { !s.isRunning && s.items.contains {$0.kind == .assistant} }
        try check(s.items.filter {$0.kind == .assistant}.count==1,"\(backend) ordinary reply")
        s.send("context-notice-check")
        try await wait("context edit reply") { !s.isRunning }
        let guides = s.items.filter(\.isContextEdit)
        try check(guides.count == 1 && guides.first?.text == "CONTEXT.md updated\nGuides",
                  "\(backend) one context card for successful edits only")
        // Attached agents must cool down without losing provider history or the transcript.
        try await Task.sleep(for: .milliseconds(100))
        let providerID = backend == .claude ? s.record.claudeSessionID : s.record.codex?.threadId
        let oldHostID = backend == .claude ? s.claudeProcess?.hostID : CodexAppServer.shared.hostID
        let rowsBeforeIdle = s.items.count
        s.draft = "idle draft"
        let idleStart = Date()
        runtime!.releaseIdleAgents(now: idleStart)
        runtime!.releaseIdleAgents(now: idleStart.addingTimeInterval(119))
        try check(backend == .claude ? s.claudeProcess != nil : CodexAppServer.shared.isRunning,
                  "\(backend) warm process retained before timeout")
        s.record.backgroundTasks = [BackgroundTask(id: "protected", kind: .shell, title: "Background work", detached: true)]
        runtime!.releaseIdleAgents(now: idleStart.addingTimeInterval(130))
        try check(backend == .claude ? s.claudeProcess != nil : CodexAppServer.shared.isRunning,
                  "\(backend) background work protects idle process")
        s.record.backgroundTasks = []
        s.record.items.append(DisplayItem(kind: .approval, approvalState: .pending))
        try check(!s.canReleaseIdleAgent, "\(backend) pending approval blocks retirement after reply")
        s.record.items.removeLast()
        s.record.items.append(DisplayItem(kind: .user, text: "queued", queued: true))
        try check(!s.canReleaseIdleAgent, "\(backend) queued message blocks retirement")
        s.record.items.removeLast()
        if backend == .claude {
            s.record.remoteControl = true
            try check(!s.canReleaseIdleAgent, "remote-control session blocks retirement before URL arrives")
            s.record.remoteControl = false
        }
        runtime!.releaseIdleAgents(now: idleStart.addingTimeInterval(131))
        runtime!.releaseIdleAgents(now: idleStart.addingTimeInterval(252))
        try check(backend == .claude ? s.claudeProcess == nil : !CodexAppServer.shared.isRunning,
                  "\(backend) attached idle process released")
        try check(s.items.count == rowsBeforeIdle && s.draft == "idle draft",
                  "\(backend) idle release preserves transcript and draft")
        try check(providerID == (backend == .claude ? s.record.claudeSessionID : s.record.codex?.threadId),
                  "\(backend) idle release preserves provider history ID")
        s.send("continue after idle")
        try await wait("resumed idle provider") { !s.isRunning && s.items.count > rowsBeforeIdle }
        try check(oldHostID != (backend == .claude ? s.claudeProcess?.hostID : CodexAppServer.shared.hostID),
                  "\(backend) next message starts a fresh process")
        try check(providerID == (backend == .claude ? s.record.claudeSessionID : s.record.codex?.threadId),
                  "\(backend) fresh process resumes same provider history")
        s.send("question")
        try await wait("question") {s.items.contains {$0.kind == .questions && $0.approvalState == .pending}}
        let protectedHost = backend == .claude ? s.claudeProcess?.hostID : CodexAppServer.shared.hostID
        let approvalTime = Date()
        runtime!.releaseIdleAgents(now: approvalTime)
        runtime!.releaseIdleAgents(now: approvalTime.addingTimeInterval(1000))
        try check(protectedHost == (backend == .claude ? s.claudeProcess?.hostID : CodexAppServer.shared.hostID),
                  "\(backend) active question survives idle sweeps")
        let q=s.items.last {$0.kind == .questions}!
        s.answerQuestions(q.id,answers:[q.questions!.first!.id:["A"]])
        try await wait("answered") {!s.isRunning}
        try check(s.items.first {$0.id==q.id}?.approvalState == .approved,"\(backend) user answer")
        s.send("approval")
        try await wait("approval") {s.items.contains {$0.kind == .approval && $0.approvalState == .pending}}
        let a=s.items.last {$0.kind == .approval}!
        s.resolveApproval(a.id,.denied)
        try await wait("denied") {!s.isRunning}
        try check(s.items.first {$0.id==a.id}?.approvalState == .denied,"\(backend) user denial")
        s.send("hold")
        try await wait("running") {s.isRunning}
        try await Task.sleep(for:.milliseconds(150))
        s.send("steer")
        s.interrupt()
        try await wait("turn done without auto-sending") {!s.isRunning}
        try check(s.queuedItems.contains {$0.text=="steer" && $0.queued == true},"\(backend) queued stays waiting after turn")
        s.removeQueued(s.queuedItems.first!.id)
        try check(s.queuedItems.isEmpty,"\(backend) removeQueued clears waiting item")
        s.send("hold")
        try await Task.sleep(for:.milliseconds(150));s.interrupt()
        try await wait("stopped") {!s.isRunning}
        try check(!s.canStop,"\(backend) stop")
        s.send("hold")
        s.send("queued immediately")
        try await wait("running before stop") {s.isRunning}
        try await Task.sleep(for:.milliseconds(150))
        s.interrupt()
        try await wait("queued stays waiting") {!s.isRunning}
        try check(s.queuedItems.contains {$0.text=="queued immediately" && $0.queued == true},"\(backend) queued while starting stays waiting")
        s.sendAllQueued()
        try await wait("explicit sendAllQueued") {!s.isRunning}
        try check(s.queuedItems.isEmpty && s.items.contains {$0.text=="queued immediately" && $0.queued != true},"\(backend) sendAllQueued dispatches cleanly")
        // Send Next: arming while running auto-sends after normal completion, not after manual Stop.
        s.send("hold")
        try await wait("running for sendNext stop check") {s.isRunning}
        s.enqueue("stay on stop")
        s.enqueue("second queued")
        let stayID = s.queuedItems.first {$0.text=="stay on stop"}!.id
        let secondID = s.queuedItems.first {$0.text=="second queued"}!.id
        s.toggleSendNext(stayID)
        try check(s.queuedItems.first {$0.id==stayID}?.sendNext == true,"\(backend) toggleSendNext arms item")
        s.toggleSendNext(secondID)
        try check(s.queuedItems.first {$0.id==stayID}?.sendNext != true && s.queuedItems.first {$0.id==secondID}?.sendNext == true,"\(backend) toggleSendNext moves arm to newly selected item")
        s.toggleSendNext(secondID)
        try check(s.queuedItems.allSatisfy {$0.sendNext != true},"\(backend) toggleSendNext disarms on second tap")
        s.toggleSendNext(stayID)
        try await Task.sleep(for:.milliseconds(150))
        s.interrupt()
        try await wait("stopped with sendNext armed") {!s.isRunning}
        try check(s.queuedItems.contains {$0.id==stayID && $0.sendNext == true},"\(backend) manual stop does not auto-fire sendNext")
        s.clearAllQueued()
        s.send("approval")
        try await wait("approval for sendNext auto-dispatch") {s.items.contains {$0.kind == .approval && $0.approvalState == .pending}}
        s.enqueue("auto after finish", sendNext: true)
        try check(s.queuedItems.first {$0.text=="auto after finish"}?.sendNext == true,"\(backend) enqueue(sendNext: true) arms item")
        let ap = s.items.last {$0.kind == .approval}!
        s.resolveApproval(ap.id, .approved)
        try await wait("sendNext auto-dispatched and finished") {!s.isRunning && s.items.contains {$0.text=="auto after finish" && $0.queued != true}}
        try check(s.queuedItems.isEmpty,"\(backend) sendNext auto-sends after normal turn completion")
        s.send("hold")
        // This tests reattachment to a running turn. Wait for the fake
        // server's turn ID, which can arrive later than 150 ms under load.
        if backend == .codex {
            try await wait("hold turn acknowledged before restart") { s.codexTurnID != nil }
        } else {
            try await Task.sleep(for:.milliseconds(150))
        }
        try runtime!.flush()
        let beforeRestart=s.items.count
        let chatID=s.id
        for old in runtime!.sessions {old.onChange=nil;old.onStreamed=nil}
        runtime=nil
        runtime=try ConversationRuntime(root:root)
        await runtime!.resume()
        let reattached=runtime!.session(chatID)!
        try check(reattached.isRunning,"\(backend) active turn reattached headlessly")
        reattached.interrupt()
        try await wait("reattached stop") {!reattached.isRunning}
        try check(reattached.items.count <= beforeRestart+1,"\(backend) active replay without duplicate user row")
        try runtime!.updateDraft(reattached,text:"unsent",attachments:[])
    }
    // Idle threads release independently while the shared server continues another turn.
    var idleRecord = ConversationRecord(model: "default", effort: "", personality: .neutral)
    idleRecord.activeBackend = .codex
    idleRecord.codex = CodexSettings(folder: root.path, canEdit: false, mode: "readOnly")
    let idleChat = try runtime!.insert(idleRecord)
    var activeRecord = ConversationRecord(model: "default", effort: "", personality: .neutral)
    activeRecord.activeBackend = .codex
    activeRecord.codex = CodexSettings(folder: root.path, canEdit: false, mode: "readOnly")
    let activeChat = try runtime!.insert(activeRecord)
    idleChat.send("idle thread hello")
    try await wait("idle thread initialized") { !idleChat.isRunning && idleChat.record.codex?.threadId != nil }
    activeChat.send("hold")
    try await wait("second thread running") { activeChat.isRunning && activeChat.codexTurnID != nil }
    let idleThread = idleChat.record.codex!.threadId!
    let activeThread = activeChat.record.codex!.threadId!
    let sharedHost = CodexAppServer.shared.hostID
    let idleRowCount = idleChat.items.count
    idleChat.draft = "keep this draft"
    let threadIdleStart = Date()
    runtime!.releaseIdleAgents(now: threadIdleStart)
    runtime!.releaseIdleAgents(now: threadIdleStart.addingTimeInterval(121))
    try await wait("idle thread unsubscribed") { CodexAppServer.shared.unsubscribedThreads.contains(idleThread) }
    try check(activeChat.isRunning && CodexAppServer.shared.hostID == sharedHost,
              "per-thread cleanup preserves active reply and shared process")
    try check(CodexAppServer.shared.isThreadSubscribed(activeThread), "active thread remains subscribed")
    try check(idleChat.items.count == idleRowCount && idleChat.draft == "keep this draft", "unsubscribe preserves idle transcript and draft")
    let requestsURL = root.appendingPathComponent("codex-requests.jsonl")
    func requests() throws -> [JSON] {
        try String(contentsOf: requestsURL, encoding: .utf8).split(separator: "\n").map { try JSON.parse(Data($0.utf8)) }
    }
    let unsubscribeRequests = try requests()
    try check(unsubscribeRequests.contains { $0["method"]?.string == "thread/unsubscribe" && $0["threadId"]?.string == idleThread },
              "idle thread unsubscribe sent to provider")
    try check(!unsubscribeRequests.contains { $0["method"]?.string == "thread/unsubscribe" && $0["threadId"]?.string == activeThread },
              "no unsubscribe sent for active thread")
    // Restart metadata must preserve the distinction between loaded and subscribed.
    let resumeJSON = try JSON.parse(Data(contentsOf: HostPaths.directory.appendingPathComponent("codex-resume.json")))
    try check(resumeJSON["unsubscribedThreads"]?.array?.contains(.string(idleThread)) == true, "unsubscribe persisted for service reattachment")
    idleChat.send("resume idle thread")
    try await wait("idle thread resumed") { !idleChat.isRunning && idleChat.items.count > idleRowCount }
    try check(idleChat.record.codex?.threadId == idleThread && CodexAppServer.shared.isThreadSubscribed(idleThread), "returning message resumes original thread")
    let resumeRequests = try requests()
    let unsubscribeIndex = resumeRequests.lastIndex { $0["method"]?.string == "thread/unsubscribe" && $0["threadId"]?.string == idleThread }!
    let resumeIndex = resumeRequests.lastIndex { $0["method"]?.string == "thread/resume" && $0["threadId"]?.string == idleThread }!
    try check(resumeIndex > unsubscribeIndex, "resubscribe occurs after unsubscribe")
    try check(CodexAppServer.shared.hostID == sharedHost && activeChat.isRunning, "resumed idle chat does not restart or stop other chat")
    let threadRead = Task { @MainActor in try await CodexAppServer.shared.request("thread/read", ["threadId": .string(idleThread)]) }
    try await Task.sleep(for: .milliseconds(30))
    try check(!CodexAppServer.shared.canUnsubscribeThread(idleThread), "pending per-thread RPC blocks unsubscribe")
    _ = try await threadRead.value
    let inFlightUnsubscribe = Task { @MainActor in await CodexAppServer.shared.unsubscribeIdleThread(idleThread) }
    try await Task.sleep(for: .milliseconds(30))
    let beforeRacedMessage = idleChat.items.count
    idleChat.send("message during unsubscribe")
    try await wait("message during unsubscribe resumed") { !idleChat.isRunning && idleChat.items.count > beforeRacedMessage }
    await inFlightUnsubscribe.value
    try check(CodexAppServer.shared.isThreadSubscribed(idleThread) && activeChat.isRunning,
              "returning message wins unsubscribe race without interrupting other thread")
    let racedRequests = try requests()
    let racedUnsubscribe = racedRequests.lastIndex { $0["method"]?.string == "thread/unsubscribe" && $0["threadId"]?.string == idleThread }!
    let racedResume = racedRequests.lastIndex { $0["method"]?.string == "thread/resume" && $0["threadId"]?.string == idleThread }!
    let racedTurn = racedRequests.lastIndex { $0["method"]?.string == "turn/start" && $0["threadId"]?.string == idleThread }!
    try check(racedUnsubscribe < racedResume && racedResume < racedTurn,
              "in-flight unsubscribe completes before resume and new turn")
    _ = try await CodexAppServer.shared.request("fixture/failUnsubscribe", [:])
    await CodexAppServer.shared.unsubscribeIdleThread(idleThread)
    try check(!CodexAppServer.shared.isThreadSubscribed(idleThread), "unconfirmed unsubscribe requires resumption before next turn")
    let beforeFailureResume = idleChat.items.count
    idleChat.send("recover unsubscribe failure")
    try await wait("failed unsubscribe recovery") { !idleChat.isRunning && idleChat.items.count > beforeFailureResume }
    try check(idleChat.record.codex?.threadId == idleThread && CodexAppServer.shared.isThreadSubscribed(idleThread), "unsubscribe failure preserves history and next-message usability")
    // A path selector alone does not add a skill to Codex discovery. The server
    // needs the roots first, then an idle thread must reload its own selection.
    let skill = try SkillCatalog.createSkill(slug: "local-review", name: "Local Review", description: "Fixture review", categories: [], body: "Review locally.")
    let oldScopes = ToolScopes.load()
    var changedScopes = oldScopes
    changedScopes[ToolScope.chat(idleChat.id).key] = ToolSet(skills: [skill.id])
    let beforeSkills = try requests().count
    try ToolScopes.save(changedScopes)
    idleChat.send("/local-review verify")
    try await wait("skill refresh") { !idleChat.isRunning }
    let changes = try requests().dropFirst(beforeSkills)
    let operations = changes.compactMap { $0["method"]?.string }.filter {
        ["skills/extraRoots/set", "thread/unsubscribe", "thread/resume", "turn/start"].contains($0)
    }
    try check(operations == ["skills/extraRoots/set", "thread/unsubscribe", "thread/resume", "turn/start"],
              "skill roots registered before reloading the existing Codex thread and sending its turn")
    try check(idleChat.record.codex?.threadId == idleThread && activeChat.isRunning &&
              CodexAppServer.shared.isThreadSubscribed(activeThread) && CodexAppServer.shared.hostID == sharedHost,
              "changing skills leaves another active thread in the same folder undisturbed")
    try ToolScopes.save(oldScopes)
    _ = try await CodexAppServer.shared.request("fixture/closeThread", ["threadId": .string(idleThread)])
    try await wait("closed thread removed") { !CodexAppServer.shared.loadedThreads.contains(idleThread) }
    try check(!CodexAppServer.shared.loadedThreads.contains(idleThread), "server thread closure clears loaded bookkeeping")
    activeChat.interrupt()
    try await wait("active thread stopped") { !activeChat.isRunning }
    // A retired agent's helpers must not remain after its parent exits.
    let helperPIDFile = root.appendingPathComponent("helper.pid")
    let helperGroupID = "idle-helper-group"
    try HostClient.shared.spawn(id: helperGroupID, executable: "/bin/sh",
        arguments: ["-c", "trap '' TERM; sleep 1000 & echo $! > \(helperPIDFile.path); wait"],
        cwd: root.path, environment: BinaryLocator.environment, kind: nil)
    try await wait("helper started") { FileManager.default.fileExists(atPath: helperPIDFile.path) }
    let helperPID = Int32(try String(contentsOf: helperPIDFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))!
    try check(kill(helperPID, 0) == 0, "agent helper is running before retirement")
    HostClient.shared.kill(id: helperGroupID, forget: true)
    try await wait("retired agent helper gone") { kill(helperPID, 0) != 0 }
    try check(kill(helperPID, 0) != 0, "agent retirement removes stubborn tool helper")
    let request="dedupe"
    let first=try runtime!.execute(id:request,operation:"insert",fingerprint:"same") {let s=try runtime!.insert(ConversationRecord(model:"default",effort:"",personality:.neutral));return .string(s.id.uuidString)}
    let second=try runtime!.execute(id:request,operation:"insert",fingerprint:"same") {throw RuntimeFailure("Repeated side effect")}
    try check(first==second,"idempotent command returns original result")
    try runtime!.flush()
    let counts=Dictionary(uniqueKeysWithValues:runtime!.sessions.map {($0.id,$0.items.count)})
    for s in runtime!.sessions {s.onChange=nil;s.onStreamed=nil}
    runtime=nil
    let reopened=try ConversationRuntime(root:root)
    await reopened.resume()
    try check(reopened.sessions.allSatisfy {counts[$0.id]==$0.items.count},"restart retains row counts")
    try check(reopened.sessions.filter {$0.draft=="unsent"}.count==2,"restart retains drafts")
    try await Task.sleep(for:.milliseconds(200))
    try check(reopened.sessions.allSatisfy {counts[$0.id]==$0.items.count},"provider replay does not duplicate rows")
    for s in reopened.sessions {s.shutdown()}
    CodexAppServer.shared.terminate();HostClient.shared.disconnect()
    print("PASS Foundation runtime, both providers, restart and ownership")
}
Task { @MainActor in do {try await test();exit(0)}catch {print("FAIL \(error.localizedDescription)");exit(1)} }
RunLoop.main.run()
