import Foundation

#if CHATTERBOX_HEADLESS
/// The service's side of a Space's main thread (SpaceMain, plans/space-main-thread.md): marking
/// one, Start Fresh, and finding the one an agent's news is for.
extension DaemonContext {
    func space(of session: ChatSession) -> SpaceMain.Space? { SpaceMain.space(of: session.record, hubs: activeHubs) }
    func mainThread(of folder: String) -> ChatSession? { SpaceMain.main(of: folder, in: activeSessions, hubs: activeHubs) }

    /// Make Main Thread, or Stop Being Main Thread.
    func setMain(_ session: ChatSession, _ on: Bool) throws {
        session.ensureHistory()
        let peer = on ? space(of: session).flatMap { SpaceMain.peerMain(of: $0.folder, hubs: activeHubs)?.since } : nil
        try SpaceMain.set(session, on, in: activeSessions, hubs: activeHubs, peer: peer)
        RuntimeHooks.note("\u{201C}\(session.title)\u{201D} \(on ? "is its Space's main thread" : "is no longer a main thread")")
    }

    /// A thread opened in a Space without any just got its first message: it becomes the main
    /// one, unless another did meanwhile.
    func adoptPendingMain(_ session: ChatSession) {
        guard session.record.mainPending == true else { return }
        guard let space = space(of: session), mainThread(of: space.folder) == nil,
              SpaceMain.peerMain(of: space.folder, hubs: activeHubs) == nil,
              (try? setMain(session, true)) != nil else {
            session.record.mainPending = nil
            session.onChange?(session)
            return
        }
    }

    // MARK: - Start Fresh

    /// A new main thread takes over from `session`, knowing what the Space's files say. The old
    /// one first brings STATUS.md up to date (one reply); with `anyway` it goes by the file as it is.
    func startFresh(_ session: ChatSession, anyway: Bool = false) throws {
        guard let space = SpaceMain.markedSpace(of: session.record, hubs: activeHubs), mainThread(of: space.folder)?.id == session.id else {
            throw RuntimeFailure("Only a Space\u{2019}s main thread can be started fresh.")
        }
        guard session.ensureHistory() else { throw RuntimeFailure("This thread\u{2019}s history couldn\u{2019}t be read, so nothing was changed.") }
        guard session.record.freshStart == nil || session.record.freshStart?.failed != nil else { throw RuntimeFailure("It\u{2019}s already starting fresh.") }
        guard !session.isRunning, !session.hasBackgroundWork, !session.isRestartingThread, !session.awaitingHostResume else {
            throw RuntimeFailure("Wait for this thread\u{2019}s reply to finish, then start fresh.")
        }
        guard !session.isWaitingOnYou else { throw RuntimeFailure("This thread is waiting for your answer. Answer it, then start fresh.") }
        let busy = activeSessions.filter { ($0.record.workOf == session.id || $0.record.sidequestOf == session.id) && $0.isWorkingOn }
        guard busy.isEmpty else {
            throw RuntimeFailure("Wait for \u{201C}\(busy[0].title)\u{201D} to report back to this thread, then start fresh.")
        }
        SpaceStatus.ensure(in: space.folder, name: space.name)
        if anyway { try handOver(session, in: space); return }
        guard session.hasMessages else { throw RuntimeFailure("This thread is already fresh: nothing has been written in it.") }
        session.record.freshStart = FreshStart(askedAt: Date())
        session.sendAutomatic(.init(text: Prompts.freshStartRequest(space.statusFile), automatic: true,
                                    detail: "Start Fresh: bringing STATUS.md up to date"))
        session.onChange?(session)
    }

    /// Leaves the thread as it is after a Start Fresh that failed.
    func cancelFresh(_ session: ChatSession) {
        guard session.record.freshStart != nil else { return }
        session.record.freshStart = nil
        session.onChange?(session)
    }

    /// After the reply that was to bring STATUS.md up to date: hand over if the file was saved
    /// since it was asked, or say why not and change nothing.
    func settleFresh(_ session: ChatSession) {
        guard let fresh = session.record.freshStart, fresh.failed == nil, !session.isRunning, !session.awaitingHostResume else { return }
        func fail(_ why: String) {
            session.record.freshStart?.failed = why
            RuntimeHooks.note("Start Fresh stopped in \u{201C}\(session.title)\u{201D}: \(why)")
            session.onChange?(session)
        }
        guard let space = SpaceMain.markedSpace(of: session.record, hubs: activeHubs) else { return cancelFresh(session) }
        session.ensureHistory()
        if session.isWaitingOnYou { return fail("It stopped to ask you something instead of finishing STATUS.md.") }
        // File times can be coarser than the clock.
        let saved = SpaceStatus.modified(in: space.folder).map { $0 >= fresh.askedAt.addingTimeInterval(-1) } ?? false
        guard saved else {
            let last = session.record.items.last
            if session.rateLimitedRequest != nil { return fail("\(session.record.backend.label) is at its usage limit, so STATUS.md wasn\u{2019}t updated.") }
            if let last, last.kind == .notice, !last.text.isEmpty { return fail("STATUS.md wasn\u{2019}t updated: " + String(last.text.prefix(240))) }
            return fail("The reply ended without saving STATUS.md.")
        }
        do { try handOver(session, in: space) } catch { fail("The new thread couldn\u{2019}t be made: \(error.localizedDescription)") }
    }

    /// For replies whose end was missed (the service restarted, or the agent never started).
    func settleOverdueFresh(now: Date = Date()) {
        for session in activeSessions {
            guard let fresh = session.record.freshStart, fresh.failed == nil, now.timeIntervalSince(fresh.askedAt) > 15 else { continue }
            settleFresh(session)
        }
    }

    /// The new thread, on the same agent, model and settings, then the mark, and only then is the
    /// old one archived. What was typed or waiting in the old one goes along.
    private func handOver(_ old: ChatSession, in space: SpaceMain.Space) throws {
        let new = try runtime.insert(old.freshRecord())
        do { try SpaceMain.set(new, true, in: activeSessions, hubs: activeHubs, peer: old.record.mainSince) }
        catch { try? runtime.remove(new.id); throw error }
        // Its first message shouldn't be told of a change it's about to read anyway.
        for item in old.queuedItems {
            new.enqueue(item.text, attachments: item.attachments ?? [])
            old.removeQueued(item.id)
        }
        if !old.draft.isEmpty || !old.draftAttachments.isEmpty {
            runtime.updateDraft(new, text: old.draft, attachments: old.draftAttachments)
            runtime.updateDraft(old, text: "", attachments: [])
        }
        var pins = AppPreferences.defaults.stringArray(forKey: "macPinnedThreads") ?? []
        if let at = pins.firstIndex(of: old.id.uuidString) {
            pins[at] = new.id.uuidString
            try? RuntimePreferences.update(["macPinnedThreads": .array(pins.map(JSON.string))])
            runtime.publishUIRequest("pins.changed", payload: .array(pins.map(JSON.string)))
        }
        old.record.freshStart = nil
        old.record.continuedIn = new.id
        old.appendItem(DisplayItem(kind: .notice, text: "Started fresh: a new thread is \(space.name)\u{2019}s main one. This one is in Archived with its history."))
        archive(old)
        RuntimeHooks.note("Started \u{201C}\(old.title)\u{201D} fresh as \(space.name)'s main thread")
        try runtime.flush()
    }

    // MARK: - News from agents (tell --main)

    /// The main thread of the Space an agent names, among the Spaces it may reach. Never a guess:
    /// anything unclear throws with what to do instead, and nothing is sent.
    func mainThread(named wanted: String, from sender: ChatSession) throws -> (thread: ChatSession, space: SpaceMain.Space) {
        let wanted = wanted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { throw RuntimeFailure("Name the Space.") }
        var agent: Companion.Agent?
        if let id = sender.record.agentID {
            agent = AgentStore.shared.agent(id: id)
            guard agent != nil else { throw RuntimeFailure("Unknown agent.") }
        }
        let reachable = spaces(for: agent)
        let path = RuntimePaths.normalize((wanted as NSString).expandingTildeInPath)
        func same(_ a: String, _ b: String) -> Bool { a.compare(b, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        let found = reachable.filter { space in
            let names = [space.name, (space.folder as NSString).lastPathComponent]
            return space.folder == path || names.contains { same($0, wanted) || same("\(space.hub.name)/\($0)", wanted) }
        }
        guard let space = found.first else {
            let list = reachable.map { "\($0.hub.name)/\($0.name)" }.sorted().prefix(30).joined(separator: ", ")
            throw RuntimeFailure("No Space called \u{201C}\(wanted)\u{201D}\(agent == nil ? "" : " in your Hubs"). Nothing was sent."
                                 + (list.isEmpty ? "" : " Spaces: \(list)."))
        }
        guard found.count == 1 else {
            let list = found.map { "\($0.hub.name)/\($0.name)" }.joined(separator: ", ")
            throw RuntimeFailure("\u{201C}\(wanted)\u{201D} could be several Spaces: \(list). Nothing was sent; name it as Hub/Space.")
        }
        let local = mainThread(of: space.folder), peer = SpaceMain.peerMain(of: space.folder, hubs: activeHubs)
        if let peer, peer.since > local?.record.mainSince ?? .distantPast {
            throw RuntimeFailure("\(space.name)\u{2019}s main thread is on the \(peer.computer), and tell only reaches threads on this Mac. Nothing was sent; put this in your own summary.")
        }
        guard let local else {
            throw RuntimeFailure("\(space.name) has no main thread. Nothing was sent; put this in your own summary.")
        }
        return (local, space)
    }

    /// The Spaces an Agent works in (all of them, for a general one or an ordinary thread).
    private func spaces(for agent: Companion.Agent?) -> [SpaceMain.Space] {
        let hubs = activeHubs.filter { $0.kind == .vertical }
        let all = hubs.flatMap { hub in hub.spokes.filter { $0.kind == .project }.map { SpaceMain.Space(hub: hub, spoke: $0) } }
        guard let agent, !agent.isGeneralScope else { return all }
        let hubIDs = Set(agent.effectiveScopes.compactMap { AgentStore.shared.hubForScope($0)?.id })
        let folders = Set(agent.effectiveScopes.filter { $0.kind == "project" }.compactMap { $0.scopeID.map(RuntimePaths.normalize) })
        return all.filter { hubIDs.contains($0.hub.id) || folders.contains($0.folder) }
    }

    /// `tell --main`: the usual message (its limits, and the Agent's scope, apply), to the Space's
    /// main thread, and at most one a turn: each one starts a reply there.
    func tellMain(_ wanted: String, _ text: String, from sender: ChatSession) throws -> ChatSession {
        let (thread, space) = try mainThread(named: wanted, from: sender)
        let turn = sender.turnStart?.id
        if sender.mainTellsThisTurn.turn != turn { sender.mainTellsThisTurn = (turn, []) }
        guard !sender.mainTellsThisTurn.spaces.contains(space.folder) else {
            throw RuntimeFailure("You already sent \(space.name)\u{2019}s main thread a message this turn. Nothing was sent; put the rest in your own summary, and everything in one message next time.")
        }
        try sender.tell(thread, text)
        sender.mainTellsThisTurn.spaces.insert(space.folder)
        return thread
    }
}

extension ChatSession {
    /// A new, empty thread like this one: same place, agent, model and settings, none of its
    /// history or its agents' sessions.
    func freshRecord() -> ConversationRecord {
        let old = record
        var new = ConversationRecord(model: old.model, effort: old.effort, personality: old.personality)
        new.title = old.title
        new.activeBackend = old.backend
        new.claudeFastMode = old.claudeFastMode
        new.claudeMode = old.claudeMode
        new.claudeCanEdit = old.claudeCanEdit
        new.bedrockModel = old.bedrockModel
        new.openModel = old.openModel
        new.runOn = old.runOn
        new.useComputer = old.useComputer
        new.remoteControl = old.remoteControl
        new.brief = old.brief
        new.tags = old.tags
        if var codex = old.codex {
            codex.threadId = nil; codex.forkFrom = nil; codex.sentRoute = nil
            new.codex = codex
        }
        if var gemini = old.gemini {
            gemini.sessionId = nil; gemini.inlineMediaBytes = nil; gemini.mediaBudgetExceeded = nil
            new.gemini = gemini
        }
        new.hubID = old.hubID
        new.hubFolder = old.hubFolder
        new.studioWorkingFolder = old.studioWorkingFolder
        new.projectFolder = old.projectFolder
        new.projectNickname = old.projectNickname
        new.convertedProjectFolder = old.convertedProjectFolder
        new.sidechatProjectFolder = old.sidechatProjectFolder
        new.githubRepo = old.githubRepo
        new.gitRemote = old.gitRemote
        new.currentIssue = old.currentIssue
        new.autoResumeQueued = old.autoResumeQueued
        new.items = [DisplayItem(kind: .notice, text: "Started fresh. It picks up from this Space\u{2019}s STATUS.md and CONTEXT.md; the earlier conversation is in Archived.")]
        return new
    }
}
#endif
