import Foundation
import Darwin
// A sidequest round trip through the conversation engine, with the fixture providers:
// Claude chat → Codex sidequest → the answer goes back → Claude carries on.

func check(_ condition: @autoclosure () -> Bool, _ message:String) throws {
    guard condition() else {throw RuntimeFailure(message)}
    print("PASS \(message)")
}
@MainActor func wait(_ message:String, until predicate: () -> Bool) async throws {
    let until=Date().addingTimeInterval(10)
    while !predicate() { if Date()>until { throw RuntimeFailure("Timed out: \(message)") };try await Task.sleep(for:.milliseconds(20)) }
}
@MainActor func test() async throws {
    let root=RuntimePaths.data
    precondition(root.path.hasPrefix("/tmp/chatterbox-sidequest."))
    UserDefaults.standard.setVolatileDomain([
        "claudePath":ProcessInfo.processInfo.environment["FAKE_PROVIDER"]!,"codexPath":ProcessInfo.processInfo.environment["FAKE_PROVIDER"]!,
        "easyCLIProxyEnabled":false,"remoteControlClaudeChats":false
    ], forName:UserDefaults.argumentDomain)
    let runtime=try ConversationRuntime(root:root)
    await runtime.resume()
    // As the service wires it (ChatterboxDaemon/main.swift).
    RuntimeHooks.turnEnded={session in
        session.automaticTurn=false
        if let parent=session.record.sidequestOf {DispatchQueue.main.async{session.sidequestTurnEnded(parent:runtime.session(parent))}}
    }
    var r=ConversationRecord(model:"default",effort:"",personality:.neutral)
    r.activeBackend = .claude
    let parent=try runtime.insert(r)
    parent.send("Plan the header layout")
    try await wait("parent reply") {!parent.isRunning && parent.items.contains {$0.kind == .assistant}}

    let record=ChatSession.sidequestRecord(of:parent,anchor:parent,number:1,backend:.codex,task:"Check the build passes")
    try check(record.activeBackend == .codex && record.codex != nil,"sidequest runs on the other agent, with Codex settings")
    try check(record.codex?.mode != "readOnly" && record.codex?.canEdit == true,"a Codex sidequest may write in its folder")
    try check(record.pendingHandoff?.contains("change nothing unless the task asks") == true,"its instructions say when to stay read-only")
    var claudeParent=ConversationRecord(model:"default",effort:"",personality:.neutral)
    claudeParent.activeBackend = .codex
    claudeParent.codex=CodexSettings(folder:root.path,canEdit:false,mode:"fullAccess")
    claudeParent.claudeMode="plan"
    let codexChat=ChatSession(record:claudeParent)
    let toClaude=ChatSession.sidequestRecord(of:codexChat,anchor:codexChat,number:1,backend:.claude,task:"Check this")
    try check(toClaude.claudeModeID == "acceptEdits","a Claude sidequest may write in its folder")
    try check(toClaude.pendingHandoff?.contains("treat it as a review") == true,"Codex-to-Claude defaults to a review")
    var trusted=claudeParent;trusted.claudeMode="bypassPermissions"
    try check(ChatSession.sidequestRecord(of:ChatSession(record:trusted),anchor:codexChat,number:1,backend:.claude,task:"x").claudeModeID == "bypassPermissions","settings that allow more stay")
    try check(record.sidechatOf == parent.id && record.sidequestOf == parent.id,"sidequest sits under its chat and returns to it")
    try check(record.pendingHandoff?.contains("Plan the header layout") == true && record.pendingHandoff?.contains("<sidequest>") == true,"sidequest is caught up on the whole chat")
    let parentReplies=parent.items.filter {$0.kind == .assistant}.count
    let quest=try runtime.insert(record)
    quest.beginSidequest(from:parent)
    try check(parent.items.last?.sidequest == quest.id,"the chat marks the sidequest it started")
    try check(quest.items.first {$0.kind == .user}?.text == "Check the build passes","the task is the sidequest's first message")
    try await wait("handoff sent") {quest.record.pendingHandoff == nil}
    try check(true,"the handoff went with the task")
    let codexInputs=root.appendingPathComponent("codex-input.jsonl")
    try await wait("sidequest provider input") {(try? String(contentsOf:codexInputs,encoding:.utf8).contains("Plan the header layout")) == true}
    try check(quest.record.parentContext?.sourceID==parent.id,"sidequest context remains inspectable after delivery")

    try await wait("sidequest answer returns") {
        parent.items.contains {$0.kind == .user && $0.sidequest == quest.id && $0.automatic == true}
    }
    let back=parent.items.last {$0.kind == .user && $0.sidequest == quest.id}!
    try check(back.text.contains("<sidequest_result>") && back.text.contains("Fixture reply.") && back.text.contains("Check the build passes"),"the answer carries the task and the final reply")
    try check(back.detail == "Codex is back from its sidequest","the returned row is labelled")
    try await wait("parent carries on") {!parent.isRunning && parent.items.filter {$0.kind == .assistant}.count > parentReplies}
    try check(true,"the original agent carries on from the answer")
    try check(quest.record.sidequestReturned != nil && quest.unreturnedSidequestReply == nil,"the reply is recorded as sent back")
    try check(quest.record.archivedAt != nil,"the sidequest archives itself once it reports back")

    // Chatting on in the sidequest doesn't bounce every answer back.
    let returnedCount=parent.items.filter {$0.sidequest == quest.id && $0.kind == .user}.count
    quest.send("Also check the tests")
    try check(quest.record.archivedAt == nil,"a message to it brings it back")
    try await wait("follow-up reply") {!quest.isRunning && quest.unreturnedSidequestReply != nil}
    try await Task.sleep(for:.milliseconds(300))
    try check(parent.items.filter {$0.sidequest == quest.id && $0.kind == .user}.count == returnedCount,"later replies wait for Send Back")
    quest.returnSidequest(to:parent)
    try check(parent.items.filter {$0.sidequest == quest.id && $0.kind == .user}.count == returnedCount+1,"Send Back sends the newest reply")
    try await wait("parent settles") {!parent.isRunning}
    // An automation run: a sidequest of the project chat on its own agent, model and effort,
    // which reports back and archives itself.
    var automation=ProjectAutomation(projectFolder:"/tmp/none",title:"Link check",template:.custom,instructions:"Look for broken links.")
    automation.backend="codex";automation.model="gpt-fixture";automation.effort="low"
    let runRecord=ChatSession.automationRunRecord(automation,of:parent,number:2,manual:true)
    try check(runRecord.activeBackend == .codex && runRecord.automationID == automation.id,"an automation run is a sidequest on its own agent")
    try check(runRecord.pendingHandoff?.contains("scheduled run of the automation") == true && runRecord.pendingHandoff?.contains("Plan the header layout") != true,"it's told what it is, not handed the chat")
    try check(runRecord.parentContext == nil,"automation runs do not copy a conversation handoff")
    let run=try runtime.insert(runRecord)
    run.startAutomationRun(automation,from:parent)
    try check(run.record.codex?.model == "gpt-fixture" && run.record.codex?.effort == "low","it uses the automation's model and effort")
    try check(parent.items.last?.text.contains("Automation \u{201C}Link check\u{201D} is running as a sidequest") == true,"the project chat says it's running")
    try await wait("automation reports back") {parent.items.contains {$0.sidequest == run.id && $0.kind == .user && $0.detail == "Automation \u{00B7} Link check reported back"}}
    try check(run.record.archivedAt != nil,"the run archives itself once it reports")
    try check(parent.items.last {$0.sidequest == run.id && $0.kind == .user}?.text.contains("<sidequest_result>") == true,"its report reaches the project chat")
    try await wait("parent settles after the report") {!parent.isRunning}
    // An automation run from before runs were sidequests (a plain Sidechat) becomes one.
    var old=ChatSession.sidechatRecord(of:parent,anchor:parent,number:3)
    old.title="Automation \u{00B7} Old run";old.automationID=automation.id
    try check(old.adoptAsSidequestIfAutomationRun() && old.sidequestOf == parent.id && old.sidequestTask == "Automation \u{00B7} Old run","an older automation run becomes a sidequest")
    try check(!old.adoptAsSidequestIfAutomationRun(),"converting is done once")
    var plain=ChatSession.sidechatRecord(of:parent,anchor:parent,number:4)
    try check(!plain.adoptAsSidequestIfAutomationRun() && plain.sidequestOf == nil,"a plain Sidechat stays one")

    // Mac creation can send only a partial projection; insertion uses the service's parent.
    var sourceRecord=ConversationRecord(model:"default",effort:"",personality:.neutral)
    sourceRecord.title="Handoff source";sourceRecord.brief="Keep the existing editable source files"
    sourceRecord.items=[DisplayItem(kind:.user,text:"UNIQUE_SOURCE_CONTEXT",attachments:[Attachment(name:"proof.png",path:"/tmp/proof.png",mediaType:"image/png",kind:.image)])]
    sourceRecord.items += (0..<80).map { _ in DisplayItem(kind:.notice,text:"Navigation-only noise") }
    let source=try runtime.insert(sourceRecord)
    var partial=source.record;partial.items=[]
    let clientParent=ChatSession(record:partial)
    let childRecord=ChatSession.sidechatRecord(of:clientParent,anchor:clientParent,number:1)
    try check(childRecord.parentContext?.text.contains("UNIQUE_SOURCE_CONTEXT") != true,"fixture really has an incomplete client projection")
    let child=try runtime.insert(childRecord)
    try check(child.record.parentContext?.text.contains("UNIQUE_SOURCE_CONTEXT")==true && child.record.pendingHandoff?.contains("/tmp/proof.png")==true,"service supplies parent context and attachment paths before the first prompt")
    try check(child.record.pendingHandoff?.contains("Keep the existing editable source files")==true && child.items.isEmpty && !child.isRunning,"brief is ready without starting a provider")
    child.send("Use the supplied context")
    try await wait("sidechat Claude reply") {!child.isRunning && child.items.contains {$0.kind == .assistant}}
    let claudeInput=try String(contentsOf:root.appendingPathComponent("claude-input.jsonl"),encoding:.utf8)
    try check(claudeInput.contains("<parent_context>") && claudeInput.contains("UNIQUE_SOURCE_CONTEXT"),"Claude receives the creation-time handoff with the task")
    child.setBackend(.codex);child.send("Now review it")
    try await wait("sidechat Codex reply") {!child.isRunning && child.record.pendingHandoff == nil}
    let inputs=try String(contentsOf:codexInputs,encoding:.utf8).split(separator:"\n")
    try check(inputs.last?.contains("UNIQUE_SOURCE_CONTEXT")==true,"switching providers also hands over inherited context")
    child.send("Continue the review")
    try await wait("sidechat follow-up") {!child.isRunning && child.items.last?.kind == .assistant}
    let latest=try String(contentsOf:codexInputs,encoding:.utf8).split(separator:"\n").last!
    try check(!latest.contains("<parent_context>"),"the same provider does not receive the handoff on every turn")
    try check(child.record.parentContext != nil,"inspection remains available after provider consumption")
    // Large parents stay bounded, and old records remain readable.
    source.record.items=(0..<100).map { DisplayItem(kind:.user,text:String(repeating:"x",count:7_000)+" recent-\($0)") }
    let bounded=ChatSession.sidechatRecord(of:source,anchor:source,number:2)
    try check((bounded.parentContext?.text.count ?? Int.max)<40_000 && bounded.pendingHandoff?.contains("recent-99")==true && bounded.pendingHandoff?.contains("earlier messages omitted")==true,"large parents produce a bounded recent excerpt")

    // Mid-turn sidequest return: gracefully waits for the parent's active turn to finish,
    // overrides any queued messages (even one armed with Send Next), never leaks into the
    // user's queued tray, and stops queued messages from continuing until the user decides.
    parent.clearAllQueued()
    parent.send("approval")
    try await wait("parent paused mid-turn on approval") { parent.isRunning && parent.items.contains { $0.kind == .approval && $0.approvalState == .pending } }
    parent.enqueue("queued user prompt 1", sendNext: true)
    parent.enqueue("queued user prompt 2")
    try check(parent.queuedItems.count == 2 && parent.queuedItems.first?.sendNext == true, "user has queued messages with Send Next armed while parent is turning")

    let midTurnRecord = ChatSession.sidequestRecord(of: parent, anchor: parent, number: 5, backend: .codex, task: "Inspect spacing while main turn runs")
    let midTurnQuest = try runtime.insert(midTurnRecord)
    midTurnQuest.beginSidequest(from: parent)
    try await wait("mid-turn sidequest finishes and queues gracefully") {
        midTurnQuest.record.sidequestReturned != nil && (parent.record.pendingAutomaticMessages?.count ?? 0) == 1
    }
    try check(parent.isRunning, "parent's active turn is not interrupted when sidequest finishes")
    try check(parent.queuedItems.count == 2 && parent.queuedItems.allSatisfy { $0.sidequest == nil }, "waiting sidequest report does not pollute the user's queued tray")
    try check(parent.queuedItems.allSatisfy { $0.sendNext != true }, "sidequest arriving disarms queued Send Next so queued messages wait for the user")
    try check(parent.items.contains { $0.kind == .notice && $0.sidequest == midTurnQuest.id && $0.text.contains("waiting for this turn to finish") }, "parent shows a notice that the sidequest report is waiting for the turn to finish")

    // Even if the user re-arms Send Next before the turn ends, the waiting sidequest still overrides it.
    if let firstQueued = parent.queuedItems.first { parent.toggleSendNext(firstQueued.id) }
    try check(parent.queuedItems.first?.sendNext == true, "re-armed Send Next while waiting")

    let repliesBeforeFinish = parent.items.filter { $0.kind == .assistant }.count
    let approval = parent.items.last { $0.kind == .approval && $0.approvalState == .pending }!
    parent.resolveApproval(approval.id, .approved)
    try await wait("parent finishes active turn, runs sidequest report, and settles idle") {
        !parent.isRunning
            && parent.record.pendingAutomaticMessages == nil
            && parent.items.contains { $0.kind == .user && $0.sidequest == midTurnQuest.id && $0.queued != true }
            && parent.items.filter { $0.kind == .assistant }.count >= repliesBeforeFinish + 2
    }
    try await Task.sleep(for: .milliseconds(250))
    try check(!parent.isRunning, "parent stays idle after replying to the sidequest report")
    try check(parent.queuedItems.map(\.text) == ["queued user prompt 1", "queued user prompt 2"], "queued user messages stay waiting and do not auto-continue after the sidequest")
    try check(parent.queuedItems.allSatisfy { $0.sendNext != true }, "queued user messages remain disarmed so the user can decide how to respond")

    // Idle parent with an armed queued message: sidequest runs right away and still disarms queued auto-send.
    if let firstQueued = parent.queuedItems.first, let idx = parent.record.items.firstIndex(where: { $0.id == firstQueued.id }) {
        parent.record.items[idx].sendNext = true
    }
    let idleQuestRecord = ChatSession.sidequestRecord(of: parent, anchor: parent, number: 6, backend: .codex, task: "Quick idle check")
    let idleQuest = try runtime.insert(idleQuestRecord)
    idleQuest.beginSidequest(from: parent)
    try await wait("idle sidequest returns and parent settles") {
        !parent.isRunning
            && idleQuest.record.sidequestReturned != nil
            && parent.items.contains { $0.kind == .user && $0.sidequest == idleQuest.id && $0.queued != true }
    }
    try await Task.sleep(for: .milliseconds(250))
    try check(parent.queuedItems.map(\.text) == ["queued user prompt 1", "queued user prompt 2"] && parent.queuedItems.allSatisfy { $0.sendNext != true }, "idle sidequest return also stops queued messages from auto-continuing")
    parent.clearAllQueued()

    // Stopping a session must publish a silent turn.finished (no push or desktop notification)
    // and must not record a fake turnCompletion; a normal turn afterward still alerts normally.
    var finishedEvents: [RuntimeEvent] = []
    runtime.onEvent = { event in
        if event.kind == "turn.finished" && event.chatID == parent.id {
            finishedEvents.append(event)
        }
    }
    let completionsBeforeStop = parent.record.turnCompletions?.count ?? 0
    parent.send("hold")
    try await wait("parent running before Stop") { parent.isRunning }
    parent.interrupt()
    try await wait("parent stopped cleanly") { !parent.isRunning && !finishedEvents.isEmpty }
    try check(finishedEvents.last?.payload?["silent"]?.bool == true, "stopping a session marks turn.finished silent so no notification is sent")
    try check((parent.record.turnCompletions?.count ?? 0) == completionsBeforeStop, "stopping a session does not record a fake TurnCompletion")
    finishedEvents.removeAll()
    parent.send("Finish normally after stop")
    try await wait("parent finishes normally after stop") { !parent.isRunning && !finishedEvents.isEmpty }
    try check(finishedEvents.last?.payload?["silent"]?.bool != true, "normal completion after a stop notifies normally")
    try check((parent.record.turnCompletions?.count ?? 0) == completionsBeforeStop + 1, "normal completion after a stop records a TurnCompletion")

    for s in runtime.sessions {s.shutdown()}
    try runtime.flush()
    print("PASS sidequest round trip")
}
Task { @MainActor in do {try await test();exit(0)} catch {print("FAIL \(error.localizedDescription)");exit(1)} }
RunLoop.main.run()
