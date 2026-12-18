import Foundation
import Darwin
import CryptoKit
import CoreFoundation

@MainActor final class RuntimeServer {
    let runtime:ConversationRuntime
    let root:URL
    private let socketURL:URL
    private var listenFD:Int32 = -1
    private var source:DispatchSourceRead?
    private var peers:[UUID:RuntimePeer]=[:]
    private var roles:[UUID:String]=[:]
    private var subscribed:Set<UUID>=[]
    /// When true (MacBook in a Studio-owned Desk setup), local `desk` RPCs forward to Mac Studio.
    var forwardDeskToStudio = false
    private lazy var studioDeskForwarder = StudioDeskForwarder()
    init(runtime:ConversationRuntime,root:URL=RuntimePaths.data){self.runtime=runtime;self.root=root;socketURL=root.appendingPathComponent("daemon.sock")}
    func start() throws {
        guard let fd=UnixSocket.listen(at:socketURL) else {throw RuntimeFailure("Cannot listen on daemon socket")}
        listenFD=fd
        _ = fcntl(fd,F_SETFL,O_NONBLOCK)
        let source=DispatchSource.makeReadSource(fileDescriptor:fd,queue:.main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated {self?.accept()} }
        self.source=source;source.resume()
        runtime.onEvent={ [weak self] event in
            guard let self else{return}
            if !self.subscribed.isEmpty, let encoded = RuntimePeer.encode(RuntimeReply(event: event)) {
                for id in self.subscribed { self.peers[id]?.sendEncoded(encoded) }
            }
            // What needs Shelby and what's working come from sessions: the Desk looks again.
            if Self.deskEvents.contains(event.kind) {DeskStore.shared.sessionsChanged();ProjectIssueStore.shared.sessionsChanged()}
            // A deleted thread's task goes back to To do (plans/work-threads.md).
            if event.kind=="chat.deleted",let id=event.chatID {DeskStore.shared.threadDeleted(id)}
            if let chat=event.chatID.flatMap(self.runtime.session) {
                if ["approval.waiting","question.waiting"].contains(event.kind){
                    MobilePush.shared.post(title:chat.title,body:chat.items.last(where:{$0.approvalState == .pending})?.text ?? "This session needs you",chat:chat.id,kind:"needs",identity:"event-\(event.sequence)")
                }else if event.kind=="turn.finished" {
                    if event.payload?["silent"]?.bool != true {
                        CompanionServer.prewarmThumbnails(for: chat)
                        let media = CompanionMapper.latestReplyPushMedia(for: chat)
                        let rawBody = chat.items.last(where: { $0.kind == .assistant && $0.phase == .final })?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        let body = rawBody.isEmpty ? "Reply finished" : rawBody
                        MobilePush.shared.post(title: chat.title, body: body, chat: chat.id, kind: "replies", identity: "event-\(event.sequence)", media: media.isEmpty ? nil : media)
                    }
                }
            }
        }
    }
    /// Commands that reach a chat's agent, so they wait for it to be reattached.
    static let agentOperations:Set<String>=["send","sendNow","enqueue","stop","sendQueuedNow","toggleSendNext","setAutoResumeQueued","setAllQueuedAutoSend","reorderQueued","sendAllQueued","removeQueued","clearAllQueued","answer","approve","restartTools","settings","remoteControl","shell","stopShell"]
    /// Session events that can change the Desk's Needs you and Working.
    static let deskEvents:Set<String>=["turn.started","turn.finished","approval.waiting","question.waiting","approval.resolved","question.resolved","chat.created","chat.deleted","chat.changed"]
    func stop(){source?.cancel();source=nil;if listenFD>=0{Darwin.close(listenFD);listenFD = -1};for p in peers.values{p.stop()};peers.removeAll();if forwardDeskToStudio { studioDeskForwarder.close() };unlink(socketURL.path);try? runtime.flush();runtime.waitForSaves()}
    private func accept(){
        while true {
            let fd=Darwin.accept(listenFD,nil,nil);if fd<0{return}
            // macOS inherits O_NONBLOCK from the listener; dedicated reader threads block.
            _ = fcntl(fd,F_SETFL,fcntl(fd,F_GETFL) & ~O_NONBLOCK)
            var uid:uid_t=0;var gid:gid_t=0
            guard getpeereid(fd,&uid,&gid)==0,uid==getuid(),peers.count<64 else {Darwin.close(fd);continue}
            var noSignal:Int32=1;setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&noSignal,socklen_t(MemoryLayout<Int32>.size))
            var timeout=timeval(tv_sec:5,tv_usec:0);setsockopt(fd,SOL_SOCKET,SO_SNDTIMEO,&timeout,socklen_t(MemoryLayout<timeval>.size))
            let peer=RuntimePeer(fd:fd);peers[peer.id]=peer
            Thread { [weak self,peer] in
                var buffer=Data(),chunk=[UInt8](repeating:0,count:65536)
                while true {
                    let n=Darwin.read(fd,&chunk,chunk.count)
                    if n<0,errno==EINTR{continue};if n<=0{break}
                    buffer.append(contentsOf:chunk.prefix(n))
                    if buffer.count>2*1024*1024{break}
                    while let newline=buffer.firstIndex(of:10){
                        let line=buffer.subdata(in:buffer.startIndex..<newline);buffer.removeSubrange(buffer.startIndex...newline)
                        guard let request=try? JSONDecoder().decode(RuntimeRequest.self,from:line) else {peer.send(RuntimeReply(error:"Malformed request"));continue}
                        Task { @MainActor [weak self] in await self?.handle(request,peer:peer) }
                    }
                }
                peer.stop()
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.peers[peer.id]=nil;self?.roles[peer.id]=nil;self?.subscribed.remove(peer.id) } }
            }.start()
        }
    }
    private func handle(_ r:RuntimeRequest,peer:RuntimePeer) async {
        do {
            guard r.version==1 else {throw RuntimeFailure("unsupported_version")}
            if r.operation=="hello" {
                let role=r.body["role"]?.string ?? "agent"
                guard ["agent","ui","desk-ui"].contains(role) else {throw RuntimeFailure("permission_denied")}
                if role == "ui" {
                    let trusted = RuntimePeerIdentity.trustedUI(peer.fd, root: root)
                    peer.isTrustedUI = trusted
                    guard trusted && RuntimePeerIdentity.permitsUIRole(role, fd: peer.fd, root: root) else {
                        throw RuntimeFailure("permission_denied")
                    }
                } else if role == "desk-ui" {
                    guard RuntimePeerIdentity.permitsDeskUIRole(peer.fd, root: root) else {
                        throw RuntimeFailure("permission_denied")
                    }
                }
                roles[peer.id]=role
                peer.send(RuntimeReply(id:r.id,result:["version":1,"priorityList":true,"navigationSummaries":true,"generalAutomations":true,"metadataFields":true,"deskUI":true,"role":.string(role),"sequence":.number(Double(runtime.state.sequence))]));return
            }
            guard let role=roles[peer.id] else {throw RuntimeFailure("handshake_required")}
            if ["approve","answer","studios","hubs","chatCategories","metadata","delete","settings","remoteControl","restartTools","restartThread","clearGeminiMedia","shell","stopShell","companion","connector","preferences"].contains(r.operation), role != "ui" {
                throw RuntimeFailure("permission_denied")
            }
            let result:JSON
            switch r.operation {
            // "starting" until the first reattachment to the background host is done.
            case "health":result=[
                "version":1,
                "sequence":.number(Double(runtime.state.sequence)),
                "state":.string(runtime.hostsResumed ? "ready":"starting"),
                "sessionCount":.number(Double(runtime.sessions.count)),
                "startupDecodedCount":.number(Double(runtime.startupDecodedCount)),
                "historyLoadCount":.number(Double(runtime.historyLoadCount)),
                "loadedHistoryCount":.number(Double(runtime.loadedHistoryCount))
            ]
            case "codexModels":
                guard role == "ui" else { throw RuntimeFailure("permission_denied") }
                try await CodexAppServer.shared.refreshModels()
                result = .array(CodexAppServer.shared.models.map { model in
                    ["model": .string(model.model), "displayName": .string(model.displayName),
                     "defaultEffort": .string(model.defaultEffort),
                     "efforts": .array(model.efforts.map(JSON.string)),
                     "hidden": .bool(model.hidden), "isDefault": .bool(model.isDefault)]
                })
            case "getStudios":result=try .value(runtime.studios)
            case "getHubs":result=try .value(runtime.hubs)
            case "getChatCategories":result=try .value(runtime.chatCategories)
            case "getPins":result=try .value(PinStore.shared.pins)
            case "getPreferences":
                guard role=="ui" else{throw RuntimeFailure("permission_denied")}
                var values:[String:JSON]=[:]
                for key in RuntimePreferences.keys.subtracting(["companionDevices","pins"]){
                    guard let value=AppPreferences.defaults.object(forKey:key) else{continue}
                    if let string=value as? String{values[key] = .string(string)}
                    else if let number=value as? NSNumber{values[key]=CFGetTypeID(number)==CFBooleanGetTypeID() ? .bool(number.boolValue):.number(number.doubleValue)}
                    else if let list=value as? [String]{values[key] = .array(list.map(JSON.string))}
                }
                result = .object(values)
            case "pushStatus", "testPush":
                guard role == "ui" else { throw RuntimeFailure("permission_denied") }
                let push = MobilePush.shared
                if r.operation == "pushStatus" {
                    result = ["configured": .bool(push.configured), "enabled": .bool(push.enabled),
                              "optedIn": .bool(AppPreferences.defaults.object(forKey: "mobilePushEnabled") as? Bool ?? true),
                              "status": .string(push.deliveryStatus)]
                } else {
                    guard let deviceID = r.body["deviceID"]?.string.flatMap(UUID.init(uuidString:)),
                          CompanionServer.shared.devices.contains(where: { $0.id == deviceID }) else { throw RuntimeFailure("permission_denied") }
                    let fingerprint = SHA256.hash(data: try r.body.encoded()).map { String(format: "%02x", $0) }.joined()
                    result = try await runtime.executeAsync(id: r.id, operation: r.operation, fingerprint: fingerprint) {
                        let status = try await push.testDelivery(deviceID, identity: r.id)
                        return ["accepted": true, "status": .string(status)]
                    }
                }
            case "automationReportSession":
                guard let id = r.body["id"]?.string.flatMap(UUID.init(uuidString:)),
                      let automation = ProjectAutomations.load().first(where: { $0.id == id }),
                      let runner = AutomationRunner.shared else { throw RuntimeFailure("automation_not_found") }
                result = ["threadID": .string(try runner.reportSession(for: automation).id.uuidString)]
            case "runAutomation":
                // "Run Now" on a project's automation; only Chatterbox's own window may ask.
                guard role=="ui" else{throw RuntimeFailure("permission_denied")}
                guard let id=r.body["id"]?.string.flatMap(UUID.init(uuidString:)),
                      let automation=ProjectAutomations.load().first(where:{$0.id==id}) else{throw RuntimeFailure("That automation is gone.")}
                guard let runner=AutomationRunner.shared else{throw RuntimeFailure("Automations aren't running yet.")}
                result=["threadID":.string(try runner.run(automation,manual:true).uuidString)]
            case "pcErrand":
                // "Do that on the PC": like a sidequest, but on Shelby-PC and the same agent.
                // Here, not with the receipts: copying files to the PC takes a while.
                let task=(r.body["task"]?.string ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
                guard !task.isEmpty else{throw RuntimeFailure("invalid_sidequest")}
                let parent=try chat(r.body)
                guard role=="ui" || (role=="agent" && parent.isRunning && !parent.isSidequest) else{throw RuntimeFailure("permission_denied")}
                let files=(r.body["files"]?.array ?? []).compactMap(\.string)
                let backend=r.body["agent"]?.string.flatMap(Backend.init(rawValue:))
                result = .string(try await DaemonContext(runtime).newPCErrand(of:parent,task:task,files:files,backend:backend).id.uuidString)
            case "refreshSecrets", "authorizeSecret":
                // Only Chatterbox's signed Settings window can inspect availability or
                // request a native prompt. Agents cannot use this as a key broker.
                guard role == "ui" else { throw RuntimeFailure("permission_denied") }
                let vault = SecretVault.shared
                try vault.reload()
                var authorized: Bool?
                if r.operation == "authorizeSecret" {
                    guard let id = r.body["secretID"]?.string.flatMap(UUID.init(uuidString:)),
                          vault.entries.contains(where: { $0.id == id }) else { throw RuntimeFailure("secret_not_found") }
                    authorized = await vault.authorize(id)
                }
                // No key material, and no persisted command receipt. Claude compares the
                // environment fingerprint before its next message; active turns continue.
                var status: [String: JSON] = ["availability": .object(Dictionary(vault.entries.map {
                    ($0.id.uuidString, JSON.bool(vault.hasValue($0)))
                }, uniquingKeysWith: { _, last in last }))]
                if let authorized { status["authorized"] = .bool(authorized) }
                result = .object(status)
            case "authorizePush":
                // Push notifications are signed here, so this process needs its own Keychain
                // access to the APNs key: the key's ACL lists programs by signing identity,
                // and the app's "Always Allow" doesn't cover chatterboxd. This read may show
                // the system Keychain prompt, so it runs off the main thread (other chats keep
                // being answered while it's open). Only Chatterbox's signed window may ask; the
                // reply carries the outcome, never key material. Reading changes nothing, so
                // there's no command receipt.
                guard role=="ui" else{throw RuntimeFailure("permission_denied")}
                let outcome=await Task.detached(priority:.userInitiated) { () -> (authorized:Bool,status:String) in
                    do {
                        _ = try PushCredentials.read(allowInteraction:true)
                        return (true,"Keychain access verified for the background service. If the system asked, Always Allow keeps future pushes automatic.")
                    } catch {
                        return (false,error.localizedDescription)
                    }
                }.value
                result=["authorized":.bool(outcome.authorized),"status":.string(outcome.status)]
            #if CHATTERBOX_RELAY
            case "devRelayStatus":
                guard role == "ui", CompanionServer.shared.isEnabled else { throw RuntimeFailure("permission_denied") }
                result = DevRelay.shared.status(generate: r.body["generate"]?.bool == true, cancel: r.body["cancel"]?.bool == true)
            #endif
            case "companionStatus":
                guard role=="ui" else{throw RuntimeFailure("permission_denied")}
                let server=CompanionServer.shared
                result=["enabled":.bool(server.isEnabled),"running":.bool(server.isRunning),"problem":server.problem.map(JSON.string) ?? .null,"pairingCode":.string(server.pairingCode),"devices":try .value(server.devices)]
            case "subscribe":
                let cursor=r.body["after"]?.int ?? 0;let replay=runtime.events(after:cursor)
                subscribed.insert(peer.id)
                result=["resync":.bool(replay.resync),"sequence":.number(Double(runtime.state.sequence)),"events":try .value(replay.events)]
            case "usage":
                // The providers' limits with their burn rates, plus the active direct Claude account.
                if ClaudeModels.shared.accountEmail == nil {
                    Task { _ = await ClaudeModels.shared.refreshAccount() }
                }
                var payload: [String: JSON] = [
                    "claude": try .value(UsageLimits.shared.claude),
                    "codex": try .value(UsageLimits.shared.codex),
                    "gemini": try .value(UsageLimits.shared.gemini),
                ]
                if let email = ClaudeModels.shared.accountEmail { payload["claudeAccount"] = .string(email) }
                if let plan = ClaudeModels.shared.plan { payload["claudePlan"] = .string(plan) }
                result = .object(payload)
            case "restartClaudeAccount":
                guard role == "ui" else { throw RuntimeFailure("permission_denied") }
                _ = await ClaudeModels.shared.refreshAccount(force: true)
                UsageLimits.shared.clearClaude()
                for session in runtime.sessions where session.record.backend == .claude {
                    session.restartClaudeForNewTools()
                }
                var payload: [String: JSON] = ["ok": true]
                if let email = ClaudeModels.shared.accountEmail { payload["claudeAccount"] = .string(email) }
                if let plan = ClaudeModels.shared.plan { payload["claudePlan"] = .string(plan) }
                result = .object(payload)
            case "pressure":
                // How hard the Mac is working, and what's held back (PressureMonitor).
                result=try PressureHooks.snapshot().map{try JSON.value($0)} ?? .null
            case "browserLibrary":
                guard role == "ui" else { throw RuntimeFailure("permission_denied") }
                let action = try r.body.decode(BrowserLibrary.Request.self)
                let resultState = try await BrowserHousekeeping.shared.perform(action) { self.runtime.sessions }
                result = try .value(resultState)
            case "list":
                let working=r.body["workingOnly"]?.bool == true
                result=r.body["summaryOnly"]?.bool == true ? try runtime.navigationList(workingOnly:working) : try .value(runtime.snapshots(workingOnly:working))
            case "get":
                let s=try chat(r.body)
                if r.body["summaryOnly"]?.bool == true { result = try .value(runtime.navigationSnapshot(s)); break }
                guard s.ensureHistory() else { throw RuntimeFailure("history_unavailable") }
                var record=s.record
                if r.body["limit"] != nil { record.claudeHost = nil; record.codexHost = nil }
                var end = s.items.count
                if let before = r.body["before"]?.string {
                    guard let id = UUID(uuidString: before), let index = s.items.firstIndex(where: { $0.id == id }) else { throw RuntimeFailure("history_cursor_not_found") }
                    end = index
                }
                let start = r.body["limit"]?.int.map { max(0, end - max(40,min(500,$0))) } ?? 0
                record.items = Array(s.items[start..<end])
                let turns = RuntimeTurnSummary.turns(in: s.items)
                result=try .value(RuntimeChatState(record:record,running:s.isRunning,revision:runtime.state.revisions[s.id.uuidString] ?? 0,draft:RuntimeDraft(text:s.draft,attachments:s.draftAttachments),totalCount:s.items.count,pendingItems:s.pendingRequests,queuedItems:s.queuedItems,summary:runtime.navigationSnapshot(s).summary,historyStart:start,turns:turns))
            case "restartThread":
                let s = try chat(r.body)
                if s.awaitingHostResume { try await runtime.waitForHostResume(s) }
                s.ensureHistory()
                let fingerprint = SHA256.hash(data: try r.body.encoded()).map { String(format: "%02x", $0) }.joined()
                result = try await runtime.executeAsync(id: r.id, operation: r.operation, fingerprint: fingerprint) {
                    await s.restartThread()
                    return ["status": s.threadRestartStatus.map(JSON.string) ?? .null]
                }
            case "clearGeminiMedia":
                let s = try chat(r.body)
                if s.awaitingHostResume { try await runtime.waitForHostResume(s) }
                s.ensureHistory()
                let fingerprint = SHA256.hash(data: try r.body.encoded()).map { String(format: "%02x", $0) }.joined()
                result = try runtime.execute(id: r.id, operation: r.operation, fingerprint: fingerprint) {
                    s.clearGeminiMedia()
                    return ["ok": true]
                }
            case "deskIngest":
                let s = try chat(r.body)
                guard s.record.deskSourceCheck == true, s.record.automationID != nil, s.isRunning else {
                    throw RuntimeFailure("permission_denied")
                }
                let manifest = try r.body["manifest"]?.decode(Companion.DeskIngestion.self)
                guard let manifest else { throw RuntimeFailure("invalid_manifest") }
                let fingerprint = SHA256.hash(data: try r.body.encoded()).map { String(format: "%02x", $0) }.joined()
                result = try runtime.execute(id: r.id, operation: r.operation, fingerprint: fingerprint) {
                    try .value(DeskStore.shared.ingest(manifest, in: s))
                }
            case "issues":
                // Project issue boards (ProjectIssueStore): the app does everything; an agent may
                // list its project's issues and file new ones (filed as that session's agent).
                let action=r.body["action"]?.string ?? "list"
                let who:String?=role=="ui" ? nil : ((try? chat(r.body))?.record.backend.rawValue ?? "claude")
                if action=="list" {result=try ProjectIssueStore.shared.operation(r.body,agent:who);break}
                let fingerprint=SHA256.hash(data:try r.body.encoded()).map{String(format:"%02x",$0)}.joined()
                result=try runtime.execute(id:r.id,operation:r.operation,fingerprint:fingerprint) {try ProjectIssueStore.shared.operation(r.body,agent:who)}
            case "desk":
                // The Desk (DeskStore): the app (and authenticated StudioLink desk-ui peer) does everything;
                // an agent may look, propose work, track its own running session (makeTask), or update its own linked task's goal (setGoal).
                let action=r.body["action"]?.string ?? "get"
                let isDeskUI = (role == "ui" || role == "desk-ui")
                if forwardDeskToStudio {
                    var forwarded = r.body
                    if !isDeskUI {
                        let allowedReadOrAdd: Set<String> = ["get","places","threads","options","add","origin","remind","notify"]
                        if action == "makeTask" {
                            guard let s = try? chat(r.body), s.isRunning, !s.isSidequest, s.record.automationID == nil else {
                                throw RuntimeFailure("permission_denied")
                            }
                            if var obj = forwarded.object {
                                obj["chatHost"] = .string(Flavor.localComputer)
                                if obj["text"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
                                    obj["text"] = .string(s.title)
                                }
                                if obj["place"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true,
                                   let place = DeskStore.shared.placeName(s) {
                                    obj["place"] = .string(place)
                                }
                                forwarded = .object(obj)
                            }
                        } else if action == "setGoal" {
                            guard let s = try? chat(r.body), s.isRunning, !s.isSidequest, s.record.automationID == nil else {
                                throw RuntimeFailure("permission_denied")
                            }
                        } else if action == "updateTask", r.body["ready"] != nil {
                            let allowed: Set<String> = ["action", "id", "chatID", "ready", "agentNote"]
                            guard let s = try? chat(r.body), s.isRunning, !s.isSidequest, s.record.automationID == nil,
                                  let fields = r.body.object, r.body["ready"]?.bool != nil,
                                  Set(fields.keys).isSubset(of: allowed) else {
                                throw RuntimeFailure("permission_denied")
                            }
                            if var obj = forwarded.object {
                                obj["requireChatID"] = .string(s.id.uuidString)
                                forwarded = .object(obj)
                            }
                        } else if action == "updateTask", (r.body["hold"]?.bool == true) != (r.body["resume"]?.bool == true) {
                            let allowed: Set<String> = ["action", "id", "chatID", "hold", "holdReason", "resume", "agentNote"]
                            guard let s = try? chat(r.body), s.isRunning, !s.isSidequest, s.record.automationID == nil,
                                  let fields = r.body.object,
                                  Set(fields.keys).isSubset(of: allowed) else {
                                throw RuntimeFailure("permission_denied")
                            }
                            if var obj = forwarded.object {
                                obj["requireChatID"] = .string(s.id.uuidString)
                                forwarded = .object(obj)
                            }
                        } else if !allowedReadOrAdd.contains(action) {
                            throw RuntimeFailure("permission_denied")
                        }
                    } else if action == "makeTask", let s = try? chat(r.body), var obj = forwarded.object {
                        obj["chatHost"] = .string(Flavor.localComputer)
                        if obj["text"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
                            obj["text"] = .string(s.title)
                        }
                        if obj["place"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true,
                           let place = DeskStore.shared.placeName(s) {
                            obj["place"] = .string(place)
                        }
                        forwarded = .object(obj)
                    }
                    result = try await studioDeskForwarder.forward(id: r.id, body: forwarded)
                    break
                }
                if role == "agent", action == "setAgentAvatar" || action == "setAssistantAvatar" {
                    // Old conversations may know only the UI operation. Keep it denied and
                    // point the caller at the session-bound command without trusting its target.
                    throw RuntimeFailure("permission_denied: this action is reserved for the app. " + Prompts.agentAvatarInstructions)
                }
                if action == "setOwnAvatar" || action == "restoreOwnAvatar" {
                    // The user-facing set/delete operations remain UI-only. Never accept
                    // a caller-selected target, even for an otherwise valid Agent chat.
                    guard role == "agent", let session = try? chat(r.body),
                          session.isRunning, session.record.archivedAt == nil,
                          !session.isSidequest, session.record.sidechatOf == nil,
                          session.record.workOf == nil, session.record.automationID == nil,
                          let owner = DeskStore.shared.agent(forSession: session.id),
                          owner.id == session.record.agentID,
                          r.body["avatarKey"]?.string == session.avatarKey,
                          r.body["agentID"]?.string.flatMap(UUID.init(uuidString:)) == owner.id,
                          r.body["id"] == nil, r.body["assistantID"] == nil
                    else { throw RuntimeFailure("Only an Agent’s own active chat can change its picture. Restart the thread if it predates this update.") }
                    let fingerprint = SHA256.hash(data: try r.body.encoded()).map { String(format:"%02x", $0) }.joined()
                    result = try runtime.execute(id:r.id, operation:r.operation, fingerprint:fingerprint) {
                        let message = try DeskStore.shared.changeOwnAvatar(owner, restore: action == "restoreOwnAvatar", encoded: r.body["data"]?.string)
                        return ["ok": true, "message": .string(message)]
                    }
                    break
                }
                var effectiveBody = r.body
                let agentCanTrack: Bool
                let deskAgentCanAct: Bool
                if !isDeskUI, action == "makeTask", let s = try? chat(r.body) {
                    agentCanTrack = s.isRunning && !s.isSidequest && s.record.automationID == nil
                    deskAgentCanAct = false
                } else if !isDeskUI, action == "setGoal",
                          let s = try? chat(r.body), s.isRunning, !s.isSidequest, s.record.automationID == nil,
                          let tid = r.body["id"]?.string.flatMap(UUID.init(uuidString:)),
                          DeskStore.shared.openTask(for: s.id)?.id == tid {
                    agentCanTrack = true
                    deskAgentCanAct = false
                } else if !isDeskUI, action == "updateTask", r.body["ready"] != nil {
                    // A running linked thread may change only its own review state.
                    // A Desk Agent can also manage cards in its scope (checked in DeskStore).
                    guard let s = try? chat(r.body), let tid = r.body["id"]?.string.flatMap(UUID.init(uuidString:)),
                          let fields = r.body.object, r.body["ready"]?.bool != nil else { throw RuntimeFailure("permission_denied") }
                    if let aid = s.record.agentID {
                        guard DeskStore.shared.agent(id: aid)?.sessionID == s.id,
                              fields["assistantID"] == nil,
                              fields["agentID"] == nil || fields["agentID"]?.string.flatMap(UUID.init(uuidString:)) == aid
                        else { throw RuntimeFailure("permission_denied") }
                        deskAgentCanAct = true
                        agentCanTrack = false
                    } else {
                        let allowed: Set<String> = ["action", "id", "chatID", "ready", "agentNote"]
                        agentCanTrack = s.isRunning && !s.isSidequest && s.record.automationID == nil
                            && DeskStore.shared.openTask(for: s.id)?.id == tid && Set(fields.keys).isSubset(of: allowed)
                        deskAgentCanAct = false
                    }
                } else if !isDeskUI, action == "updateTask",
                          (r.body["hold"]?.bool == true) != (r.body["resume"]?.bool == true),
                          r.body["agentID"] == nil, r.body["assistantID"] == nil {
                    // A running linked thread may move its own open Desk card to Waiting/On hold or resume it.
                    let allowed: Set<String> = ["action", "id", "chatID", "hold", "holdReason", "resume", "agentNote"]
                    if let s = try? chat(r.body), s.record.agentID == nil,
                       s.isRunning, !s.isSidequest, s.record.automationID == nil,
                       let tid = r.body["id"]?.string.flatMap(UUID.init(uuidString:)),
                       let fields = r.body.object,
                       DeskStore.shared.openTask(for: s.id)?.id == tid,
                       Set(fields.keys).isSubset(of: allowed) {
                        agentCanTrack = true
                        deskAgentCanAct = false
                    } else {
                        agentCanTrack = false
                        deskAgentCanAct = false
                    }
                } else if !isDeskUI, ["updateTask", "suggestDone"].contains(action),
                          let aid = (r.body["agentID"]?.string ?? r.body["assistantID"]?.string).flatMap(UUID.init(uuidString:)),
                          DeskStore.shared.agent(id: aid) != nil {
                    // If the caller also passed chatID, verify it belongs to the same Desk Agent.
                    if let s = try? chat(r.body) {
                        deskAgentCanAct = s.record.agentID == aid
                    } else {
                        deskAgentCanAct = true
                    }
                    agentCanTrack = false
                } else {
                    agentCanTrack = false
                    deskAgentCanAct = false
                }
                if !isDeskUI, let s = try? chat(r.body), let aid = s.record.agentID,
                   effectiveBody["agentID"] == nil, effectiveBody["assistantID"] == nil, ["add", "get", "updateTask", "suggestDone"].contains(action) {
                    if var obj = effectiveBody.object {
                        obj["agentID"] = .string(aid.uuidString)
                        effectiveBody = .object(obj)
                    }
                }
                guard isDeskUI || ["get","places","threads","options","add","origin","remind","notify"].contains(action) || agentCanTrack || deskAgentCanAct else{throw RuntimeFailure("permission_denied")}
                // link and unlink remain the app's; makeTask/setGoal from an agent are limited to its own running session above.
                if ["get","places","threads","options"].contains(action) {result=try DeskStore.shared.operation(effectiveBody,agent:!isDeskUI);break}
                let fingerprint=SHA256.hash(data:try effectiveBody.encoded()).map{String(format:"%02x",$0)}.joined()
                result=try runtime.execute(id:r.id,operation:r.operation,fingerprint:fingerprint) {try DeskStore.shared.operation(effectiveBody,agent:!isDeskUI)}
            case "work":
                // Work threads (plans/work-threads.md): list from any session; start, as a
                // sidequest does, only from the app or an agent's own front thread mid-reply
                // (never a work thread: one level); report only from a work thread.
                let action=r.body["action"]?.string ?? "list"
                let s=try chat(r.body)
                if action=="list" {result=try DeskStore.shared.workOperation(r.body,in:s,agent:role != "ui");break}
                let fingerprint=SHA256.hash(data:try r.body.encoded()).map{String(format:"%02x",$0)}.joined()
                switch action {
                case "start":
                    guard s.record.workOf==nil else{throw RuntimeFailure("nested_work")}
                    guard role=="ui" || (role=="agent" && s.isRunning && !s.isSidequest && s.record.automationID==nil) else{throw RuntimeFailure("permission_denied")}
                    result=try runtime.execute(id:r.id,operation:r.operation,fingerprint:fingerprint) {try DeskStore.shared.workOperation(r.body,in:s,agent:role != "ui")}
                case "startNow":
                    // A work thread held while the Mac is under pressure: start it anyway (the app only).
                    guard role=="ui" else{throw RuntimeFailure("permission_denied")}
                    s.startHeldNow();result=["ok":true]
                case "report":
                    let text=(r.body["text"]?.string ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
                    guard !text.isEmpty else{throw RuntimeFailure("invalid_report")}
                    guard let front=s.record.workOf.flatMap(runtime.session) else{throw RuntimeFailure("not_work_thread")}
                    guard role=="ui" || (role=="agent" && s.isRunning) else{throw RuntimeFailure("permission_denied")}
                    result=try runtime.execute(id:r.id,operation:r.operation,fingerprint:fingerprint) {s.reportWork(text,to:front);return ["ok":true]}
                case "done":
                    // Mark this front thread's own work threads complete (after a ship, say): their
                    // tasks go to Done and the threads are archived, as Mark complete does. Only the
                    // app or the front thread itself mid-reply; never another session's work.
                    guard s.record.workOf==nil else{throw RuntimeFailure("not_front_thread")}
                    guard role=="ui" || (role=="agent" && s.isRunning) else{throw RuntimeFailure("permission_denied")}
                    let mine=runtime.sessions.filter{$0.record.workOf==s.id && $0.record.archivedAt==nil}
                    let ids=Set((r.body["threads"]?.array ?? []).compactMap{$0.string.flatMap(UUID.init(uuidString:))})
                    let chosen=r.body["ready"]?.bool==true ? mine.filter{!$0.isRunning} : mine.filter{ids.contains($0.id)}
                    guard r.body["ready"]?.bool==true || ids.count==chosen.count else{throw RuntimeFailure("not_this_sessions_work")}
                    result=try runtime.execute(id:r.id,operation:r.operation,fingerprint:fingerprint) {
                        var done:[JSON]=[],skipped:[JSON]=[]
                        for thread in chosen {
                            do {try DeskStore.shared.complete(thread.id);done.append(.string(thread.title))}
                            catch {skipped.append(["title":.string(thread.title),"reason":.string(error.localizedDescription)])}
                        }
                        return ["done":.array(done),"skipped":.array(skipped)]
                    }
                default:throw RuntimeFailure("unsupported_operation")
                }
            case "draft":
                let s=try chat(r.body);result=try .value(RuntimeDraft(text:s.draft,attachments:s.draftAttachments))
            case "setDraft":
                // The newest draft simply replaces the last, so it needs no command receipt and no
                // conversation rewrite; its save is coalesced. Each keystroke used to rewrite the
                // runtime state three times and the whole chat file, backing up every request.
                let s=try chat(r.body)
                runtime.updateDraft(s,text:r.body["text"]?.string ?? "",attachments:try r.body["attachments"]?.decode([Attachment].self) ?? [])
                result = .null
            case "markSeen":
                let s = try chat(r.body)
                runtime.markSeen(s.id)
                result = ["ok": true]
            case "getSeen":
                result = try .value(runtime.seenByChat)
            default:
                // A chat still reattaching to its reply (just after the service started) gets
                // the command once it's back; no receipt is kept if it isn't, so a retry is safe.
                if Self.agentOperations.contains(r.operation),let s=try? chat(r.body),s.awaitingHostResume {try await runtime.waitForHostResume(s)}
                let fingerprint=SHA256.hash(data:try r.body.encoded()).map{String(format:"%02x",$0)}.joined()
                result=try runtime.execute(id:r.id,operation:r.operation,fingerprint:fingerprint) {try mutate(r,role:role)}
            }
            peer.send(RuntimeReply(id:r.id,result:result))
        }catch {peer.send(RuntimeReply(id:r.id,error:error.localizedDescription))}
    }
    private func chat(_ body:JSON) throws -> ChatSession {
        guard let id=body["chatID"]?.string.flatMap(UUID.init(uuidString:)),let s=runtime.session(id) else {throw RuntimeFailure("chat_not_found")};return s
    }
    private func mutate(_ r:RuntimeRequest,role:String) throws -> JSON {
        switch r.operation {
        case "studio.newChat":
            guard ProcessInfo.processInfo.environment[Flavor.current.studioServiceMarker] == "1" else {
                throw RuntimeFailure("wrong_host")
            }
            let session = try DaemonContext(runtime).createStudioThread(r.body)
            return try .value(runtime.navigationSnapshot(session))
        case "create":
            guard let raw=r.body["record"] else{throw RuntimeFailure("invalid_record")}
            let record=try raw.decode(ConversationRecord.self)
            return .string(try runtime.insert(record).id.uuidString)
        case "connector":
            if let id=r.body["request"]?.string.flatMap(UUID.init(uuidString:)),let allow=r.body["allow"]?.bool{ConnectorServer.shared.decide(id,allow:allow)}
        case "companion":
            let server=CompanionServer.shared
            if let enabled=r.body["enabled"]?.bool{server.setEnabled(enabled)}
            if r.body["newCode"]?.bool==true{server.newPairingCode()}
            if let id=r.body["forget"]?.string.flatMap(UUID.init(uuidString:)),let device=server.devices.first(where:{$0.id==id}){server.forget(device)}
        case "preferences":
            try RuntimePreferences.update(r.body.object ?? [:])
            runtime.publishConfiguration()
        case "pins":
            guard role=="ui",let raw=r.body["pins"] else{throw RuntimeFailure("permission_denied")}
            let pins=try raw.decode([Pin].self)
            PinStore.shared.applyRuntimePins(pins)
            AppPreferences.defaults.set(try JSONEncoder().encode(pins),forKey:"pins");try RuntimePreferences.persistCurrent()
            runtime.publishConfiguration()
        case "studios":
            guard role=="ui",let raw=r.body["studios"] else{throw RuntimeFailure("permission_denied")}
            try runtime.updateStudios(raw.decode([Studio].self))
        case "hubs":
            guard role=="ui",let raw=r.body["hubs"] else{throw RuntimeFailure("permission_denied")}
            try runtime.updateHubs(raw.decode([Hub].self))
        case "chatCategories":
            guard role=="ui",let raw=r.body["chatCategories"] else{throw RuntimeFailure("permission_denied")}
            try runtime.updateChatCategories(raw.decode(ChatCategoryConfig.self))
        case "metadata":
            // A whole record (older apps) sets every metadata field; `fields` sets only those it
            // names (plans/mac-outbox.md), so the Mac's stale copy of the rest can't undo a change
            // made on the phone meanwhile.
            guard role=="ui" else{throw RuntimeFailure("permission_denied")}
            if let raw=r.body["record"] {
                let incoming=try raw.decode(ConversationRecord.self)
                guard let s=runtime.session(incoming.id) else{throw RuntimeFailure("chat_not_found")}
                applyMetadata(incoming,to:s,only:nil)
                return revision(s)
            }
            guard let fields=r.body["fields"]?.object else{throw RuntimeFailure("invalid_record")}
            let s=try chat(r.body)
            let known=fields.filter{ConversationRecord.metadataKeys.contains($0.key)}
            guard let incoming=s.record.merging(known) else{throw RuntimeFailure("invalid_record")}
            applyMetadata(incoming,to:s,only:Set(known.keys))
            return revision(s,["applied":.array(known.keys.sorted().map(JSON.string))])
        case "send", "sendNow", "enqueue":
            let s=try chat(r.body);let text=r.body["text"]?.string ?? ""
            let files=try r.body["attachments"]?.decode([Attachment].self) ?? []
            if r.operation=="enqueue" {s.enqueue(text,attachments:files,sendNext:r.body["sendNext"]?.bool == true)}
            else if r.operation=="sendNow" {s.sendNow(text,attachments:files)}
            else {s.send(text,attachments:files)}
        case "stop":try chat(r.body).interrupt()
        case "sendQueuedNow":
            guard let id=r.body["itemID"]?.string.flatMap(UUID.init(uuidString:)) else{throw RuntimeFailure("item_not_found")}
            try chat(r.body).sendQueuedNow(id)
        case "toggleSendNext":
            guard let id=r.body["itemID"]?.string.flatMap(UUID.init(uuidString:)) else{throw RuntimeFailure("item_not_found")}
            try chat(r.body).toggleSendNext(id)
        case "setAutoResumeQueued":
            try chat(r.body).setAutoResumeQueued(r.body["enabled"]?.bool == true)
        case "setAllQueuedAutoSend":
            try chat(r.body).setAllQueuedAutoSend(r.body["selected"]?.bool == true)
        case "reorderQueued":
            let ids = (r.body["itemIDs"]?.array ?? []).compactMap { $0.string.flatMap(UUID.init(uuidString:)) }
            try chat(r.body).reorderQueued(ids)
        case "sendAllQueued":
            try chat(r.body).sendAllQueued()
        case "removeQueued":
            guard let id=r.body["itemID"]?.string.flatMap(UUID.init(uuidString:)) else{throw RuntimeFailure("item_not_found")}
            try chat(r.body).removeQueued(id)
        case "clearAllQueued":
            try chat(r.body).clearAllQueued()
        case "answer", "approve":
            guard role=="ui" else{throw RuntimeFailure("permission_denied")}
            let s=try chat(r.body)
            s.ensureHistory()
            guard let id=r.body["itemID"]?.string.flatMap(UUID.init(uuidString:)) else{throw RuntimeFailure("item_not_found")}
            if r.operation=="answer" {
                // Skip sends no answers (missing or null): the agent carries on without them.
                let raw=r.body["answers"]
                s.answerQuestions(id,answers:raw == nil || raw == .null ? nil : try raw!.decode([String:[String]].self))
            }
            else {guard let decision=r.body["decision"]?.string.flatMap(DisplayItem.ApprovalState.init(rawValue:)),[.approved,.approvedForSession,.denied].contains(decision) else{throw RuntimeFailure("invalid_decision")};s.resolveApproval(id,decision)}
        case "archive":
            let s=try chat(r.body)
            let archived = r.body["archived"]?.bool ?? true
            if archived, s.record.isMainChatterboxThread { throw RuntimeFailure("The main Chatterbox thread can't be archived.") }
            s.setArchived(archived);return revision(s)
        case "rename":let s=try chat(r.body);s.setTitle(r.body["title"]?.string ?? "");return revision(s)
        case "promote":
            // Make Project / Move to Studio from the Mac (the phone uses /v1/chats/<id>/promote).
            guard role=="ui" else{throw RuntimeFailure("permission_denied")}
            let s=try chat(r.body)
            guard let request=try? r.body["request"]?.decode(Companion.PromotionRequest.self) else{throw RuntimeFailure("Choose a Studio or project folder.")}
            try runtime.promote(s,using:request);return revision(s)
        case "setBrief":
            guard role=="ui" else{throw RuntimeFailure("permission_denied")}
            let s=try chat(r.body);s.setBrief(r.body["brief"]?.string ?? "");return revision(s)
        case "editItem":
            guard role=="ui" else{throw RuntimeFailure("permission_denied")}
            let s=try chat(r.body)
            guard let id=r.body["itemID"]?.string.flatMap(UUID.init(uuidString:)),
                  let text=r.body["text"]?.string else{throw RuntimeFailure("item_not_found")}
            s.updateItemText(id,text:text)
            return revision(s)
        case "delete":
            guard role=="ui" else{throw RuntimeFailure("permission_denied")}
            let s=try chat(r.body)
            if s.record.isMainChatterboxThread { throw RuntimeFailure("The main Chatterbox thread can't be deleted.") }
            try runtime.remove(s.id)
        case "sidequest":
            let task=(r.body["task"]?.string ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
            guard !task.isEmpty else{throw RuntimeFailure("invalid_sidequest")}
            let parent=try chat(r.body)
            // An agent may start one only from a chat that's mid-reply (its own).
            guard role=="ui" || (role=="agent" && parent.isRunning && !parent.isSidequest) else{throw RuntimeFailure("permission_denied")}
            let agent=r.body["agent"]?.string.flatMap(Backend.init(rawValue:))
            return .string(try DaemonContext(runtime).newSidequest(of:parent,task:task,backend:agent).id.uuidString)
        case "tell":
            // One session's agent hands another information (bin/tell). An agent sends only from
            // its own chat while it's mid-reply; the receiving agent hears a <session_message>.
            let from=try chat(r.body)
            guard role=="ui" || (role=="agent" && from.isRunning) else{throw RuntimeFailure("permission_denied")}
            guard let to=r.body["to"]?.string.flatMap(UUID.init(uuidString:)).flatMap(runtime.session) else{throw RuntimeFailure("chat_not_found")}
            try from.tell(to,r.body["text"]?.string ?? "", reopen: r.body["reopen"]?.bool == true)
            return .string(to.title)
        case "returnSidequest":
            let s=try chat(r.body)
            guard let parent=s.record.sidequestOf.flatMap(runtime.session) else{throw RuntimeFailure("chat_not_found")}
            s.returnSidequest(to:parent)
        case "fork":
            guard role=="ui",let fork=DaemonContext(runtime).fork(try chat(r.body)) else{throw RuntimeFailure("cannot_fork")}
            return .string(fork.id.uuidString)
        case "settings":
            guard role=="ui" else{throw RuntimeFailure("permission_denied")}
            let s=try chat(r.body),body=r.body
            if let x=body["backend"]?.string.flatMap(Backend.init(rawValue:)){s.setBackend(x)}
            if let x=body["model"]?.string{s.setModel(x)}
            if let x=body["effort"]?.string{s.setEffort(x)}
            if let x=body["codexModel"]{s.setCodexModel(x.string)}
            if let x=body["codexEffort"]{s.setCodexEffort(x.string)}
            if let x=body["codexFolder"]?.string{s.setCodexFolder(x)}
            if let x=body["geminiModel"]?.string{s.setGeminiModel(x)}
            if let x=body["geminiEffort"]?.string{s.setGeminiEffort(x)}
            if let x=body["fastMode"]?.bool{s.setFastMode(x)}
            if let x=body["runOn"]{s.setRunOn(x.string)}
            if let x=body["openModel"]{s.setOpenModel(x.string)}
            if let x=body["bedrockModel"]{s.setBedrockModel(x.string)}
            if let x=body["mode"]?.string{s.setMode(x)}
            if let x=body["personality"]?.string.flatMap(Personality.init(rawValue:)){s.setPersonality(x)}
            return revision(s)
        case "remoteControl":let s=try chat(r.body);s.setRemoteControl(r.body["enabled"]?.bool ?? false);return revision(s)
        case "restartTools":try chat(r.body).restartClaudeForNewTools()
        case "shell":try chat(r.body).runShell(r.body["command"]?.string ?? "")
        case "stopShell":try chat(r.body).stopShellJobs()
        default:throw RuntimeFailure("unsupported_operation")
        }
        return ["ok":true]
    }
    /// A change's reply: the chat's revision once it's applied, so the Mac keeps showing its
    /// own copy until an update at least that new comes (plans/mac-outbox.md).
    private func revision(_ s:ChatSession,_ extra:[String:JSON]=[:]) -> JSON {
        var reply=extra;reply["ok"]=true;reply["revision"] = .number(Double(runtime.state.revisions[s.id.uuidString] ?? 0))
        return .object(reply)
    }
    /// Sets the chat's metadata from `incoming`: every field, or only those in `keys`.
    private func applyMetadata(_ incoming:ConversationRecord,to s:ChatSession,only keys:Set<String>?) {
        func has(_ key:String) -> Bool {keys?.contains(key) ?? true}
        let oldFolder=s.record.boundFolder
        if has("title"){s.setTitle(incoming.title)}
        if has("activeBackend"){s.setBackend(incoming.backend)}
        if has("model"){s.setModel(incoming.model)}
        if has("effort"){s.setEffort(incoming.effort)}
        if has("personality"){s.setPersonality(incoming.personality)}
        if has("projectNickname"){s.record.projectNickname=incoming.projectNickname}
        if has("tags"){s.record.tags=incoming.tags}
        if has("projectFolder"){s.record.projectFolder=incoming.projectFolder}
        if has("studioID"){s.record.studioID=incoming.studioID}
        if has("studioFolder"){s.record.studioFolder=incoming.studioFolder}
        if has("hubID"){s.record.hubID=incoming.hubID}
        if has("hubFolder"){s.record.hubFolder=incoming.hubFolder}
        if has("chatFolder"){s.record.chatFolder=incoming.chatFolder}
        if has("chatCategoryID"){s.record.chatCategoryID=incoming.chatCategoryID}
        if has("sidechatOf"){s.record.sidechatOf=incoming.sidechatOf}
        if has("sidechatFolder"){s.record.sidechatFolder=incoming.sidechatFolder}
        if has("sidechatProjectFolder"){s.record.sidechatProjectFolder=incoming.sidechatProjectFolder}
        if has("studioWorkingFolder"){s.record.studioWorkingFolder=incoming.studioWorkingFolder}
        if has("convertedProjectFolder"){s.record.convertedProjectFolder=incoming.convertedProjectFolder}
        if has("worktreeOf"){s.record.worktreeOf=incoming.worktreeOf}
        if has("worktreeBranch"){s.record.worktreeBranch=incoming.worktreeBranch}
        if has("githubRepo"){s.record.githubRepo=incoming.githubRepo}
        if has("gitRemote"){s.record.gitRemote=incoming.gitRemote}
        if has("claudeMode"){s.record.claudeMode=incoming.claudeMode}
        if has("claudeFastMode"){s.record.claudeFastMode=incoming.claudeFastMode}
        if has("remoteControl"),let remote=incoming.remoteControl,remote != s.record.remoteControl{s.setRemoteControl(remote)}
        if has("currentIssue"){s.record.currentIssue=incoming.currentIssue}
        if has("codex"),let c=incoming.codex {
            s.setCodexModel(c.model);s.setCodexEffort(c.effort)
            s.setCodexFolder(c.folder);s.record.codex?.mode=c.mode;s.record.codex?.fastMode=c.fastMode;s.record.codex?.route=c.route
        }
        if oldFolder != s.record.boundFolder{s.claudeWorkingFolderChanged()}
        s.onChange?(s)
    }
}

/// Forwards validated MacBook `desk` CLI / daemon RPCs to Mac Studio over the pinned SSH link.
final class StudioDeskForwarder: @unchecked Sendable {
    private let queue = DispatchQueue(label: "chatterbox.studio-desk-forward", qos: .userInitiated)
    private var process: Process?
    private var channel: FileHandle?
    private var buffer = Data()

    func close() {
        queue.async { [weak self] in self?.disconnect() }
    }

    func forward(id: String, body: JSON) async throws -> JSON {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: RuntimeFailure("Mac Studio is unreachable — Desk actions require Mac Studio to be online."))
                    return
                }
                do {
                    try self.connect()
                    let reply = try self.call(id: id, operation: "desk", body: body)
                    continuation.resume(returning: reply)
                } catch let failure as RuntimeFailure {
                    if failure.message.contains("unreachable") || failure.message.contains("closed") {
                        self.disconnect()
                    }
                    continuation.resume(throwing: failure)
                } catch {
                    self.disconnect()
                    continuation.resume(throwing: RuntimeFailure("Mac Studio is unreachable — Desk actions require Mac Studio to be online."))
                }
            }
        }
    }

    private func disconnect() {
        try? channel?.close()
        channel = nil
        buffer.removeAll()
        if let process, process.isRunning { process.terminate() }
        process = nil
    }

    private func connect() throws {
        if channel != nil, process?.isRunning == true { return }
        disconnect()
        guard Flavor.studioConfigured else {
            throw RuntimeFailure("Mac Studio is not configured as the Desk host.")
        }
        let host = Flavor.studioHost
        let command = """
        test "$(id -un)" = sk-mac-studio &&
        test "$(/usr/sbin/scutil --get LocalHostName)" = Shelbys-Mac-Studio &&
        /bin/launchctl print "gui/$(id -u)/\(host.serviceLabel)" | /usr/bin/grep -q '\(host.studioServiceMarker) => 1' &&
        test -S "$HOME/Library/Application Support/\(host.appName)/daemon.sock" ||
        { printf 'wrong-host\\n'; exit 1; }
        exec /usr/bin/nc -U "$HOME/Library/Application Support/\(host.appName)/daemon.sock"
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        p.arguments = Flavor.studioSSHArguments(command)
        p.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        var fds: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else {
            throw RuntimeFailure("Mac Studio is unreachable — Desk actions require Mac Studio to be online.")
        }
        let client = FileHandle(fileDescriptor: fds[0], closeOnDealloc: true)
        let child = FileHandle(fileDescriptor: fds[1], closeOnDealloc: true)
        _ = fcntl(fds[0], F_SETNOSIGPIPE, 1)
        _ = fcntl(fds[0], F_SETFD, FD_CLOEXEC)
        p.standardInput = child
        p.standardOutput = child
        p.standardError = FileHandle.nullDevice
        do { try p.run() }
        catch {
            try? child.close()
            throw RuntimeFailure("Mac Studio is unreachable — Desk actions require Mac Studio to be online.")
        }
        try? child.close()
        process = p
        channel = client
        do {
            _ = try call(id: UUID().uuidString, operation: "hello", body: .object(["role": .string("desk-ui")]))
        } catch {
            // Fall back to agent role if Studio is still on an older daemon build.
            _ = try call(id: UUID().uuidString, operation: "hello", body: .object(["role": .string("agent")]))
        }
    }

    private func call(id: String, operation: String, body: JSON) throws -> JSON {
        guard let channel else {
            throw RuntimeFailure("Mac Studio is unreachable — Desk actions require Mac Studio to be online.")
        }
        let req = RuntimeRequest(version: 1, id: id, operation: operation, body: body)
        var data = try JSONEncoder().encode(req)
        data.append(10)
        try channel.write(contentsOf: data)
        let line = try readLine(channel.fileDescriptor)
        let reply = try JSONDecoder().decode(RuntimeReply.self, from: line)
        guard reply.id == id else {
            throw RuntimeFailure("Mac Studio is unreachable — unexpected reply.")
        }
        if let err = reply.error {
            throw RuntimeFailure(err)
        }
        return reply.result ?? .null
    }

    private func readLine(_ fd: Int32) throws -> Data {
        let deadline = ProcessInfo.processInfo.systemUptime + 15
        var bytes = [UInt8](repeating: 0, count: 65536)
        var offset = buffer.startIndex
        while true {
            if let newline = buffer[offset...].firstIndex(of: 10) {
                let data = Data(buffer[..<newline])
                buffer.removeSubrange(...newline)
                if data == Data("wrong-host".utf8) {
                    throw RuntimeFailure("Mac Studio is unreachable — Desk service not running.")
                }
                return data
            }
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0, buffer.count < 16 * 1024 * 1024 else {
                throw RuntimeFailure("Mac Studio is unreachable — Desk actions require Mac Studio to be online.")
            }
            var event = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let result = poll(&event, 1, Int32(remaining * 1000))
            if result < 0 && errno == EINTR { continue }
            guard result > 0 else {
                throw RuntimeFailure("Mac Studio is unreachable — Desk actions require Mac Studio to be online.")
            }
            let count = Darwin.read(fd, &bytes, bytes.count)
            guard count > 0 else {
                throw RuntimeFailure("Mac Studio is unreachable — Desk actions require Mac Studio to be online.")
            }
            offset = buffer.endIndex
            buffer.append(contentsOf: bytes.prefix(count))
        }
    }
}
