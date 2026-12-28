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
        let place = try mainPlace(named: wanted, from: sender)
        guard let thread = place.thread else { throw onOtherMac(place.space) }
        return (thread, place.space)
    }

    private func onOtherMac(_ space: SpaceMain.Space) -> RuntimeFailure {
        RuntimeFailure("\(space.name)\u{2019}s main thread is on the \(Flavor.otherComputer), and tell only reaches threads on this Mac. Nothing was sent; put this in your own summary.")
    }

    /// The same, wherever the main thread is: no thread means it's on the other Mac.
    private func mainPlace(named wanted: String, from sender: ChatSession) throws -> (thread: ChatSession?, space: SpaceMain.Space) {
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
        if let peer, peer.since > local?.record.mainSince ?? .distantPast { return (nil, space) }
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
        try checkOnce(space, from: sender)
        try sender.tell(thread, text)
        sender.mainTellsThisTurn.spaces.insert(space.folder)
        return thread
    }

    private func checkOnce(_ space: SpaceMain.Space, from sender: ChatSession) throws {
        let turn = sender.turnStart?.id
        if sender.mainTellsThisTurn.turn != turn { sender.mainTellsThisTurn = (turn, []) }
        guard !sender.mainTellsThisTurn.spaces.contains(space.folder) else {
            throw RuntimeFailure("You already sent \(space.name)\u{2019}s main thread a message this turn. Nothing was sent; put the rest in your own summary, and everything in one message next time.")
        }
    }

    // MARK: - News for the other Mac (MainNews)

    /// `tell --main` from the service: the thread's title when it's on this Mac, or the id of the
    /// news now waiting for the other one. Only Hub Agents send there.
    func tellSpace(_ wanted: String, _ text: String, from sender: ChatSession, store: MainNewsStore? = nil) throws -> JSON {
        let store = store ?? .shared
        let (thread, space) = try mainPlace(named: wanted, from: sender)
        guard thread == nil else { return .string(try tellMain(wanted, text, from: sender).title) }
        guard let agentID = sender.record.agentID, let agent = AgentStore.shared.agent(id: agentID), store.reachable() else { throw onOtherMac(space) }
        try checkOnce(space, from: sender)
        let (text, hops) = try sender.checkTell(text)
        let notice = DisplayItem(kind: .notice, text: "Waiting for the \(MainNews.reader): news for \(space.name)\u{2019}s main thread. It\u{2019}s delivered when that Mac is back.")
        let id = try store.add(.init(text: text, at: SpaceMain.wholeSecond(), agent: agent.name, agentID: agentID, hops: hops, chat: sender.id, notice: notice.id),
                               folder: (space.folder as NSString).abbreviatingWithTildeInPath, space: space.name)
        sender.tellsThisTurn.count += 1
        sender.mainTellsThisTurn.spaces.insert(space.folder)
        AgentStore.shared.noteDelegation(agentID)
        sender.appendItem(notice)
        sender.onChange?(sender)
        return ["news": .string(id.uuidString)]
    }

    /// The MacBook's question: these are its main threads, is there news? Waits up to `hold`
    /// seconds for some. `ready` false: it's still busy with the last ones, and is only checking in.
    func nextNews(_ reports: [MainThreadReport], ready: Bool, hold: TimeInterval, store: MainNewsStore? = nil,
                  asking: () -> Bool = { true }) async -> MainNewsDelivery? {
        let store = store ?? .shared
        store.heard(reports)
        // Another question on a new connection takes over from this one.
        store.wake()
        sweepNews(store: store)
        if ready, let news = store.offer() { return news.delivery }
        await store.wait(hold)
        guard ready, asking() else { return nil }
        sweepNews(store: store)
        return store.offer()?.delivery
    }

    /// What became of it, from the Mac that took it.
    func settleNews(_ id: UUID, _ result: MainNewsResult, on computer: String = MainNews.reader, store: MainNewsStore? = nil) {
        let store = store ?? .shared
        guard let news = store.settle(id, result) else { return }
        for piece in news.pieces {
            let text = switch result.outcome {
            case .delivered:
                "Delivered \(Self.shortTime(since: piece.at)): news for \(news.space)\u{2019}s main thread on the \(computer)."
            case .refused:
                "Not delivered: \(news.space)\u{2019}s main thread didn\u{2019}t get this news. \(result.detail)\n\n\(piece.text)"
            case .uncertain:
                "May not have arrived: \(news.space)\u{2019}s main thread may not have this news. \(result.detail)\n\n\(piece.text)"
            }
            guard let chat = runtime.session(piece.chat), chat.ensureHistory() else { continue }
            if chat.record.items.contains(where: { $0.id == piece.notice }) {
                chat.updateItem(piece.notice) { $0.text = text }
            } else { chat.notice(text) }
            chat.onChange?(chat)
        }
        RuntimeHooks.note("News for \(news.space)'s main thread: \(result.outcome.rawValue)")
    }

    /// Gives up on news nobody came for, and delivers here what's for a Space whose main thread
    /// has since moved to this Mac.
    func sweepNews(now: Date = Date(), store: MainNewsStore? = nil) {
        let store = store ?? .shared
        for news in store.news {
            if let first = news.pieces.map(\.at).min(), now.timeIntervalSince(first) > MainNewsStore.keep {
                settleNews(news.id, .init(outcome: news.offered == nil ? .refused : .uncertain, detail: "The \(MainNews.reader) didn\u{2019}t come for it in 7 days."), store: store)
                continue
            }
            // Handed over without an answer yet, it may already be there.
            guard news.offered == nil else { continue }
            let folder = RuntimePaths.normalize((news.folder as NSString).expandingTildeInPath)
            guard let since = mainThread(of: folder)?.record.mainSince,
                  since > SpaceMain.peerMain(of: folder, hubs: activeHubs)?.since ?? .distantPast else { continue }
            settleNews(news.id, receiveNews(news.delivery), on: MainNews.writer, store: store)
        }
    }

    /// A clock time, with the day when it isn't the day it was sent.
    private static func shortTime(since sent: Date, now: Date = Date()) -> String {
        Calendar.current.isDate(sent, inSameDayAs: now) ? now.formatted(date: .omitted, time: .shortened) : now.formatted(date: .abbreviated, time: .shortened)
    }

    // MARK: On the Mac that has the main thread

    /// This Mac's main threads, for the other one's service.
    func mainReports() -> [MainThreadReport] {
        let folders = Set(activeSessions.compactMap { SpaceMain.markedSpace(of: $0.record, hubs: activeHubs)?.folder })
        return folders.sorted().compactMap { folder in
            guard let main = mainThread(of: folder), let since = main.record.mainSince else { return nil }
            return MainThreadReport(folder: (folder as NSString).abbreviatingWithTildeInPath, title: main.title, since: since)
        }
    }

    /// Main threads still answering news. More waits on the other Mac until some are done.
    static let newsAtOnce = 3
    var newsBusy: Bool {
        runtime.newsChats = runtime.newsChats.filter { id in
            guard let chat = runtime.session(id), chat.record.archivedAt == nil else { return false }
            return chat.isRunning || chat.record.pressureHold != nil || chat.record.pendingAutomaticMessages?.isEmpty == false
        }
        return runtime.newsChats.count >= Self.newsAtOnce
    }

    /// Hands news to its Space's main thread as it is now, once: the same news again gets the
    /// first answer.
    func receiveNews(_ news: MainNewsDelivery) -> MainNewsResult {
        let key = "mainNews." + news.id.uuidString
        let unsure = MainNewsResult(outcome: .uncertain, detail: "Chatterbox stopped while handing it over, so it isn\u{2019}t sent again.")
        if let prior = runtime.state.commands[key] {
            return prior.result?.string.map { .init(outcome: .delivered, detail: $0) } ?? unsure
        }
        func refuse(_ why: String) -> MainNewsResult { .init(outcome: .refused, detail: why) }
        guard !news.pieces.isEmpty, news.pieces.allSatisfy({ !$0.text.isEmpty && $0.hops >= 1 }),
              news.pieces.reduce(0, { $0 + $1.text.count }) <= MainNewsStore.maxLength else { return refuse("It couldn\u{2019}t be read.") }
        let folder = RuntimePaths.normalize((news.folder as NSString).expandingTildeInPath)
        guard let space = SpaceMain.space(containing: folder, hubs: activeHubs), space.folder == folder else {
            return refuse("The \(MainNews.reader) doesn\u{2019}t have that Space.")
        }
        guard let main = mainThread(of: folder) else { return refuse("\(space.name) has no main thread on the \(MainNews.reader).") }
        guard main.ensureHistory() else { return refuse("Its main thread\u{2019}s history couldn\u{2019}t be read.") }
        let names = news.pieces.map(\.agent).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: ", ")
        do {
            let title = try runtime.execute(id: key, operation: "mainNews", fingerprint: news.id.uuidString) {
                main.sendAutomatic(.init(text: Prompts.mainNews(news.pieces, computer: MainNews.writer), automatic: true,
                                         detail: "From \u{201C}\(names)\u{201D} on the \(MainNews.writer)"))
                main.onChange?(main)
                return .string(main.title)
            }
            runtime.newsChats.insert(main.id)
            return .init(outcome: .delivered, detail: title.string ?? main.title)
        } catch { return unsure }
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
