import Foundation

#if CHATTERBOX_HEADLESS
// Compatibility surface for the existing companion API; this is not a UI model.
typealias AppModel=DaemonContext
@MainActor final class DaemonContext {
    let runtime:ConversationRuntime
    var selectedID:UUID?
    init(_ runtime:ConversationRuntime){self.runtime=runtime}
    var sessions:[ChatSession]{runtime.sessions}
    var activeSessions:[ChatSession]{sessions.filter{$0.record.archivedAt==nil}}
    var companionListRevision:Int{runtime.state.sequence}
    func companionRevision(of id:UUID)->Int{runtime.state.revisions[id.uuidString] ?? 0}
    var sidebarProjects:[ChatSession]{activeSessions.filter{$0.record.agentID==nil && $0.record.projectFolder != nil && $0.record.worktreeOf==nil}.sorted{$0.record.updatedAt>$1.record.updatedAt}}
    func isAgentWork(_ chat: ChatSession) -> Bool {
        guard let id = chat.record.workOf else { return false }
        return family().agents.contains(id)
    }
    var sidebarChats:[ChatSession]{activeSessions.filter{$0.record.agentID==nil && $0.record.projectFolder==nil && $0.record.studioID==nil && $0.record.hubID==nil && ($0.record.sidechatOf==nil || isAgentWork($0))}}
    /// Where each open thread belongs, for the other Mac's Chats and Hubs: the grouping this
    /// service gives the phone (sidebarChats), so there's one rule. A nested thread belongs
    /// where the thread it sits under does. Folders are home-relative; the Macs' homes differ.
    func threadPlaces() -> [UUID: ThreadPlace] {
        let active = Dictionary(activeSessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let chats = Set(sidebarChats.map(\.id)), all = activeHubs, hubs = Set(all.map(\.id))
        return active.mapValues { session in
            var root = session, seen: Set<UUID> = [session.id]
            while !isAgentWork(root) {
                let id = root.record.workOf ?? root.record.sidequestOf ?? root.record.sidechatOf
                guard let parent = id.flatMap({ active[$0] }) ?? worktreeParent(of: root),
                      seen.insert(parent.id).inserted else { break }
                root = parent
            }
            let r = root.record
            let folder = (r.worktreeOf ?? r.threadFolder ?? r.projectFolder)
                .map { (RuntimePaths.normalize($0) as NSString).abbreviatingWithTildeInPath }
            return .init(chat: chats.contains(root.id),
                         nested: root.id != session.id || session.record.automationID != nil,
                         hubID: r.hubID.flatMap { hubs.contains($0) ? $0 : nil }, folder: folder,
                         mainSince: SpaceMain.markedSpace(of: session.record, hubs: all) == nil ? nil : session.record.mainSince)
        }
    }
    var sidebarAgents:[ChatSession]{activeSessions.filter{$0.record.agentID != nil && $0.record.automationID==nil && $0.record.sidechatOf==nil}.sorted{$0.record.updatedAt>$1.record.updatedAt}}
    var activeStudios:[Studio]{Studio.ordered(runtime.studios.filter{$0.archivedAt==nil})}
    func studio(_ id:UUID)->Studio?{runtime.studios.first{$0.id==id}}
    var activeHubs:[Hub]{Hub.ordered(runtime.hubs.filter{$0.archivedAt==nil})}
    func hub(_ id:UUID)->Hub?{runtime.hubs.first{$0.id==id}}
    /// A new Space in a Hub (Hub.createSpace, the Mac app's own logic), saved; the Mac app hears
    /// of it through runtime.configuration, as when it changes Hubs itself.
    @discardableResult
    func createSpace(named name:String,role:String?=nil,inHub id:UUID) throws -> HubSpoke {
        runtime.refreshHubs()
        var hubs=runtime.hubs
        guard let index=hubs.firstIndex(where:{$0.id==id}),hubs[index].archivedAt==nil else{
            throw Hub.SpaceCreationError(message:"That Hub is gone.")
        }
        let spoke=try hubs[index].createSpace(named:name,role:role)
        try runtime.updateHubs(hubs)
        return spoke
    }
    func chats(in studio:Studio)->[ChatSession]{
        let active=activeSessions
        let parents=Set(active.map(\.id)),converted=Set(active.compactMap{$0.record.convertedProjectFolder})
        return active.filter { chat in
            let r=chat.record
            return r.agentID == nil && r.studioID == studio.id && (isAgentWork(chat) || !(r.sidechatOf.map(parents.contains) ?? false)) && !(r.worktreeOf.map(converted.contains) ?? false)
        }
    }
    func chats(in hub: Hub) -> [ChatSession] {
        indexedHubSessions(in: hub).sorted { $0.record.updatedAt > $1.record.updatedAt }
    }
    func indexedHubSessions(in hub: Hub) -> [ChatSession] {
        let idx = family()
        return (idx.hubSessions[hub.id] ?? []).filter { chat in
            isAgentWork(chat) || !(chat.record.sidechatOf.map(idx.activeIDs.contains) ?? false)
        }
    }
    func nonStudioSessions(underNormalizedFolder normalizedFolder: String) -> [ChatSession] {
        family().nonStudioUnderFolder[normalizedFolder] ?? []
    }
    func worktrees(of project:ChatSession)->[ChatSession]{(project.record.projectFolder ?? project.record.convertedProjectFolder).flatMap{family().worktrees[$0]} ?? []}
    func worktreeParent(of session:ChatSession)->ChatSession?{
        guard let folder=session.record.worktreeOf, let parent=family().projects[folder],
              parent.id != session.id, parent.record.studioID == session.record.studioID else { return nil }
        return parent
    }
    private static func ancestorPaths(of normalizedPath: String) -> [String] {
        guard !normalizedPath.isEmpty, normalizedPath != "/" else { return [] }
        var paths: [String] = [normalizedPath]
        var current = normalizedPath
        while let slash = current.lastIndex(of: "/"), slash > current.startIndex {
            current = String(current[..<slash])
            paths.append(current)
        }
        return paths
    }
    /// Sidechats by parent, worktrees by project folder, and Hub/Space folder sessions, worked out
    /// once per runtime change (every change publishes an event). The phone's list asks for every
    /// session's and Hub's, and filtering all sessions for each one held the main thread.
    private struct FamilyIndex {
        var sequence: Int
        var count: Int
        var activeIDs: Set<UUID>
        var agents: Set<UUID>
        var sidechats: [UUID: [ChatSession]]
        var worktrees: [String: [ChatSession]]
        var projects: [String: ChatSession]
        var hubSessions: [UUID: [ChatSession]]
        var nonStudioUnderFolder: [String: [ChatSession]]
    }
    private var familyIndex: FamilyIndex?
    private func family() -> FamilyIndex {
        if let index = familyIndex, index.sequence == runtime.state.sequence, index.count == sessions.count { return index }
        var activeIDs = Set<UUID>()
        let agents = Set(sessions.filter { $0.record.agentID != nil }.map(\.id))
        var sidechats: [UUID: [ChatSession]] = [:], worktrees: [String: [ChatSession]] = [:], projects: [String: ChatSession] = [:]
        var hubSessions: [UUID: [ChatSession]] = [:], nonStudioUnderFolder: [String: [ChatSession]] = [:]
        for s in activeSessions {
            activeIDs.insert(s.id)
            let r = s.record
            if let parent = r.sidechatOf, !(r.workOf == parent && agents.contains(parent)) { sidechats[parent, default: []].append(s) }
            if let folder = r.worktreeOf { worktrees[folder, default: []].append(s) }
            else if r.sidechatOf == nil {
                if let folder = r.projectFolder, projects[folder] == nil { projects[folder] = s }
                if let folder = r.convertedProjectFolder, projects[folder] == nil { projects[folder] = s }
            }
            if r.agentID == nil {
                if let hid = r.hubID { hubSessions[hid, default: []].append(s) }
                if r.studioID == nil {
                    let primary = (r.worktreeOf ?? r.projectFolder ?? r.threadFolder).map(RuntimePaths.normalize)
                    if let primary {
                        for ancestor in Self.ancestorPaths(of: primary) {
                            nonStudioUnderFolder[ancestor, default: []].append(s)
                        }
                    }
                    if let pf = r.projectFolder.map(RuntimePaths.normalize), pf != primary {
                        for ancestor in Self.ancestorPaths(of: pf) {
                            nonStudioUnderFolder[ancestor, default: []].append(s)
                        }
                    }
                }
            }
        }
        for key in sidechats.keys { sidechats[key]!.sort { $0.record.updatedAt > $1.record.updatedAt } }
        let built = FamilyIndex(
            sequence: runtime.state.sequence,
            count: sessions.count,
            activeIDs: activeIDs, agents: agents,
            sidechats: sidechats,
            worktrees: worktrees,
            projects: projects,
            hubSessions: hubSessions,
            nonStudioUnderFolder: nonStudioUnderFolder
        )
        familyIndex = built
        return built
    }
    /// A Studio client can request a new empty thread, never a local record
    /// or an arbitrary working directory. Validate the entire place up front.
    func createStudioThread(_ body: JSON) throws -> ChatSession {
        func id(_ key: String) throws -> UUID? {
            guard let raw = body[key] else { return nil }
            guard let value = raw.string.flatMap(UUID.init(uuidString:)) else { throw RuntimeFailure("invalid_place") }
            return value
        }
        let hubID = try id("hub"), studioID = try id("studio"), categoryID = try id("category")
        let backend = body["backend"]?.string.flatMap(Backend.init(rawValue:))
        guard [hubID, studioID, categoryID].compactMap({ $0 }).count <= 1,
              body["backend"] == nil || backend != nil,
              body["space"] == nil || hubID != nil,
              let title = body["title"]?.string, title.utf8.count <= 4096 else { throw RuntimeFailure("invalid_place") }
        let session: ChatSession
        if let hubID {
            guard let hub = activeHubs.first(where: { $0.id == hubID && $0.kind == .vertical }) else {
                throw RuntimeFailure("missing_hub")
            }
            var folder: String?
            if let space = body["space"] {
                let matches = hub.spokes.filter {
                    $0.kind == .project && ($0.normalizedTarget as NSString).abbreviatingWithTildeInPath == space.string
                }
                guard matches.count == 1 else { throw RuntimeFailure("missing_space") }
                folder = matches[0].normalizedTarget
            }
            session = try newChat(in: hub, spaceFolder: folder, backend: backend)
        } else if let studioID {
            guard let target = studio(studioID), target.archivedAt == nil else { throw RuntimeFailure("missing_studio") }
            session = try newChat(in: target, backend: backend)
        } else {
            if let categoryID, runtime.chatCategories.category(categoryID) == nil { throw RuntimeFailure("missing_category") }
            session = try newChat(backend: backend)
            if let categoryID { session.setChatCategory(categoryID) }
        }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { session.setTitle(name) }
        try runtime.flush()
        return session
    }

    /// Starts on what `kind` last used (see ModelSelection).
    func newChat(backend:Backend?=nil,kind:SessionKind = .chats) throws ->ChatSession {
        let s=try makeNewChat(backend:backend)
        ModelSelection.startLikeLast(s,kind:kind,requested:backend)
        return s
    }
    private func makeNewChat(backend:Backend?) throws ->ChatSession {
        var r=ConversationRecord(model:AppPreferences.defaults.string(forKey:"defaultModel") ?? "default",effort:AppPreferences.defaults.string(forKey:"defaultEffort") ?? "",personality:.friendly)
        r.activeBackend=backend ?? Backend(rawValue:AppPreferences.defaults.string(forKey:"defaultBackend") ?? "") ?? .claude
        r.claudeMode=PermissionModes.defaultClaude
        if r.backend == .codex {r.codex=CodexSettings(folder:RuntimePaths.data.path,canEdit:false,mode:PermissionModes.defaultCodex)}
        return try runtime.insert(r)
    }
    /// A Sidechat of a project's chat, built as the app builds them.
    func newSidechat(of parent:ChatSession) throws ->ChatSession {
        let anchor=parent.record.sidechatOf.flatMap{id in sessions.first{$0.id==id}} ?? parent
        let number=sessions.filter{$0.record.sidechatOf==anchor.id}.count+1
        return try runtime.insert(ChatSession.sidechatRecord(of:parent,anchor:anchor,number:number))
    }
    /// An automation's run: a sidequest of its project's chat (see ChatSession+Sidequest).
    func newAutomationRun(_ automation:ProjectAutomation,of project:ChatSession,manual:Bool) throws ->ChatSession {
        // One thread per automation (Shelby, November 24): each run continues the last one's
        // thread, so it keeps what it learned and the chat doesn't fill with run sidequests.
        let hubAgent=automation.agentID.flatMap(AgentStore.shared.agent(id:))
        let title="Automation \u{00B7} "+automation.title
        if let last=sessions.filter({$0.record.sidechatOf==project.id && $0.record.automationID != nil && $0.record.title==title})
            .max(by:{$0.record.updatedAt<$1.record.updatedAt}), !last.isRunning, !last.isWaitingOnYou {
            let fresh=ChatSession.automationRunRecord(automation,of:project,number:1,manual:manual,agent:hubAgent)
            let task=ProjectAutomations.message(for:automation,manual:manual,agent:hubAgent)
            last.ensureHistory()
            last.record.automationID=automation.id
            last.record.agentID=fresh.agentID
            last.record.sidequestTask=task
            last.record.sidequestReturned=nil
            if last.record.archivedAt != nil {last.setArchived(false)}
            last.startAutomationRun(automation,from:project)
            return last
        }
        let number=sessions.filter{$0.record.sidechatOf==project.id}.count+1
        let quest=try runtime.insert(ChatSession.automationRunRecord(automation,of:project,number:number,manual:manual,agent:hubAgent))
        quest.startAutomationRun(automation,from:project)
        return quest
    }

    /// A sidequest from `parent` to the other agent, built as the app builds them.
    func newSidequest(of parent:ChatSession,task:String,backend:Backend?=nil) throws ->ChatSession {
        let anchor=parent.record.sidechatOf.flatMap{id in sessions.first{$0.id==id}} ?? parent
        let number=sessions.filter{$0.record.sidechatOf==anchor.id}.count+1
        let quest=try runtime.insert(ChatSession.sidequestRecord(of:parent,anchor:anchor,number:number,backend:backend ?? parent.record.backend.other,task:task))
        quest.beginSidequest(from:parent)
        return quest
    }
    /// A work thread of `front` (plans/work-threads.md), built as the app builds them; its brief
    /// is sent by whoever started it (DeskStore.startWork).
    func newWorkThread(of front:ChatSession,title:String, destination: WorkDestination? = nil) throws ->ChatSession {
        let anchor=front.record.sidechatOf.flatMap{id in sessions.first{$0.id==id}} ?? front
        return try runtime.insert(ChatSession.workThreadRecord(of:front,anchor:anchor,title:title, destination: destination))
    }
    /// A PC errand from `parent`: `files` go to the PC first, then a sidequest there on the
    /// parent's own agent (or `backend`) does the task, and its answer and files come back.
    func newPCErrand(of parent:ChatSession,task:String,files:[String],backend:Backend?) async throws ->ChatSession {
        let uploaded=try await ChatSession.uploadForPCErrand(files)
        let anchor=parent.record.sidechatOf.flatMap{id in sessions.first{$0.id==id}} ?? parent
        let number=sessions.filter{$0.record.sidechatOf==anchor.id}.count+1
        let errand=try runtime.insert(ChatSession.pcErrandRecord(of:parent,anchor:anchor,number:number,backend:backend ?? parent.record.backend,
                                                                  task:task,files:uploaded))
        errand.beginSidequest(from:parent)
        return errand
    }
    func newChat(in studio: Studio, backend: Backend? = nil) throws -> ChatSession {
        let session = try newChat(backend: backend, kind: .studios)
        session.record.studioID = studio.id
        session.record.studioFolder = studio.folder
        PermissionModes.applyNewStudioDefaults(to: &session.record, folder: studio.folder)
        session.record.codex?.folder = studio.folder
        session.onChange?(session)
        try runtime.flush()
        return session
    }
    func newChat(in hub: Hub, spaceFolder: String? = nil, backend: Backend? = nil) throws -> ChatSession {
        hub.ensureFolderStructure()
        let session = try newChat(backend: backend, kind: .studios)
        session.record.hubID = hub.id
        session.record.hubFolder = hub.folder
        let workingFolder: String
        if let spaceFolder, !spaceFolder.isEmpty {
            let norm = RuntimePaths.normalize(spaceFolder)
            session.record.studioWorkingFolder = norm
            workingFolder = norm
        } else {
            workingFolder = hub.folder
        }
        PermissionModes.applyNewStudioDefaults(to: &session.record, folder: workingFolder)
        session.record.codex?.folder = workingFolder
        session.onChange?(session)
        try runtime.flush()
        return session
    }
    func archive(_ s:ChatSession){guard !s.record.isMainChatterboxThread else{return};s.shutdown();s.setArchived(true)}
    /// Pin or unpin from the phone: the service keeps the Mac's pin list and tells the app.
    func setPinned(_ s:ChatSession,_ pinned:Bool){
        var ids=AppPreferences.defaults.stringArray(forKey:"macPinnedThreads") ?? []
        let id=s.id.uuidString
        if pinned{guard !ids.contains(id),s.record.worktreeOf==nil,s.record.sidechatOf==nil else{return};ids.append(id)}
        else{guard ids.contains(id) else{return};ids.removeAll{$0==id}}
        try? RuntimePreferences.update(["macPinnedThreads":.array(ids.map(JSON.string))])
        runtime.publishUIRequest("pins.changed",payload:.array(ids.map(JSON.string)))
    }
    /// Automations changed or ran from the phone: the app's Automations screens reload, rather
    /// than save over them with what they had.
    func automationsChanged(){runtime.publishUIRequest("automations.changed",payload:.null)}
    func markChatSeen(_ id: UUID) { runtime.markSeen(id) }
    var seenByChat: [String: Date] { runtime.seenByChat }
    func setInstructions(_ text:String,forStudio id:UUID){var all=runtime.studios;guard let i=all.firstIndex(where:{$0.id==id}) else{return};all[i].instructions=text;try? runtime.updateStudios(all)}
    func canFork(_ s:ChatSession)->Bool{!s.isRunning && s.record.projectFolder==nil && s.hasMessages}
    func sidechats(of parent: ChatSession) -> [ChatSession] { family().sidechats[parent.id] ?? [] }
    func studioFamily(of parent: ChatSession) -> [ChatSession] {
        var family = [parent] + sidechats(of: parent)
        if parent.record.convertedProjectFolder != nil { for child in worktrees(of: parent) { family += [child] + sidechats(of: child) } }
        return family
    }
    func fork(_ s:ChatSession)->ChatSession?{
        guard canFork(s) else{return nil}
        guard s.ensureHistory() else{return nil}
        var r=s.record;r.id=UUID();r.title += " (fork)";r.createdAt=Date();r.updatedAt=Date();r.archivedAt=nil;r.forkedFrom=s.id
        if r.convertedProjectFolder != nil { r.sidechatProjectFolder=s.convertedProjectScope;r.convertedProjectFolder=nil }
        r.currentIssue=nil;r.turnStartedAt=nil;r.backgroundTasks=nil;r.claudeHost=nil;r.codexHost=nil;r.geminiHost=nil
        r.claudeForkPending=r.claudeSessionID != nil ? true:nil
        if let thread=r.codex?.threadId{r.codex?.forkFrom=thread;r.codex?.threadId=nil}
        r.gemini?.sessionId=nil;r.geminiSeenThrough=nil
        for i in r.items.indices{r.items[i].queued=nil;if r.items[i].approvalState == .pending{r.items[i].approvalState = .expired}}
        r.items.append(DisplayItem(kind:.notice,text:"Forked from \(s.title)."))
        return try? runtime.insert(r)
    }
}
#endif
