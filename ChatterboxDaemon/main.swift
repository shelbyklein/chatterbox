import Foundation
import Darwin

// This mode has no runtime writer. It only connects the signed local app
// to its laptop peer over the existing, pinned SSH session.
if CommandLine.arguments.dropFirst().first == "--macbook-threads" {
    exit(ThreadReturn.serveStudioApp())
}

var daemon:RuntimeServer?
var context:DaemonContext?
/// Caps chatterboxd.log at 2 MB (keeping the previous copy in chatterboxd.log.1) by copying and
/// truncating in place so launchd's open O_APPEND stdout/stderr descriptor stays valid.
func rotateLogIfNeeded(maxBytes: UInt64 = 2 * 1024 * 1024) {
    let log = RuntimePaths.data.appendingPathComponent("chatterboxd.log")
    let fm = FileManager.default
    guard let size = (try? fm.attributesOfItem(atPath: log.path)[.size] as? NSNumber)?.uint64Value,
          size > maxBytes else { return }
    let previous = RuntimePaths.data.appendingPathComponent("chatterboxd.log.1")
    let temp = RuntimePaths.data.appendingPathComponent("chatterboxd.log.1.tmp")
    try? fm.removeItem(at: temp)
    if (try? fm.copyItem(at: log, to: temp)) != nil {
        _ = rename(temp.path, previous.path)
        _ = truncate(log.path, 0)
    }
}
var logNotesSinceCheck = 0
Task { @MainActor in
    do {
        try RuntimePreferences.load()
        rotateLogIfNeeded()
        #if DEBUG
        if RuntimePaths.data.path.hasPrefix("/tmp/chatterbox-test-"), let fake=ProcessInfo.processInfo.environment["FAKE_PROVIDER"] {
            AppPreferences.defaults.setVolatileDomain(["claudePath":fake,"codexPath":fake,"remoteControlClaudeChats":false],forName:UserDefaults.argumentDomain)
        }
        #endif
        let runtime=try ConversationRuntime()
        RuntimeHooks.note={ message in
            logNotesSinceCheck += 1
            if logNotesSinceCheck >= 1000 { logNotesSinceCheck = 0; rotateLogIfNeeded() }
            fputs("chatterboxd: \(message)\n",stderr)
        }
        // Listen first, reattach to the background host after: a host that's slow or had just
        // handed off once kept the service silent for a minute. Chats with nothing in a host
        // are settled now; ones with a reply there show as reconnecting until it's confirmed.
        runtime.settleUnlinked()
        let server=RuntimeServer(runtime:runtime)
        try server.start();daemon=server
        let model=DaemonContext(runtime);context=model
        // The Studio hosts interactive chats. Scheduled work stays on its original Mac.
        let interactiveHost = ProcessInfo.processInfo.environment[Flavor.current.studioServiceMarker] == "1"
        let isRealData = RuntimePaths.data.standardizedFileURL.path == Flavor.current.dataDirectory.standardizedFileURL.path
        let studioOwnsAgents = Flavor.studioConfigured && isRealData
        let runsAgents = interactiveHost || !studioOwnsAgents
        server.forwardAgentsToStudio = studioOwnsAgents && !interactiveHost
        let mailOwner: AgentStore.MailHandoff?
        do { mailOwner = try AgentStore.shared.prepareMailHandoff(studio: interactiveHost) }
        catch {
            mailOwner = nil
            RuntimeHooks.note("Outlook handoff needs review: \(error.localizedDescription)")
        }
        if !interactiveHost && Flavor.studioConfigured && !Flavor.onStudio && isRealData {
            ThreadReturn.start(runtime: runtime)
            MainNewsCollector.start(model)
        }
        #if DEBUG
        // Tests: two services on one Mac, the second collecting from the first.
        if let socket = ProcessInfo.processInfo.environment["CHATTERBOX_TEST_NEWS_SOCKET"], RuntimePaths.data.path.hasPrefix("/tmp/chatterbox-test-") {
            MainNewsCollector.start(model, link: StudioAgentsForwarder(socket: socket))
        }
        #endif
        // The MacBook's main threads are known once it has asked for news; until then, its list.
        SpaceMain.reported = { MainNewsStore.shared.reachable() ? MainNewsStore.shared.reports : nil }
        RuntimeHooks.turnMade = { ReportLibrary.shared.turnEnded($0, since: $1) }
        ReportLibrary.shared.onChange = { runtime.publishUIRequest("doodles.changed", payload: .null) }
        ReportLibrary.shared.fill(from: RuntimePaths.data.appendingPathComponent("Conversations"))
        RuntimeHooks.agentNews = { agent in
            let failed = MainNewsStore.shared.takeFailed(agent: agent)
            return failed.isEmpty ? nil : Prompts.newsNotDelivered(failed)
        }
        if interactiveHost {
            RuntimeHooks.note("Studio host: running all enabled Hub Agents and watchers")
        } else {
            if studioOwnsAgents {
                RuntimeHooks.note("MacBook host: Hub Agents and watchers are owned by Mac Studio; forwarding local agent CLI requests")
            }
            let automations=AutomationRunner(model);AutomationRunner.shared=automations;automations.start()
            // Booted simulators nothing has used for half an hour are shut down (the whole Mac's).
            let simulators=SimulatorSweeper();SimulatorSweeper.shared=simulators;simulators.start()
        }
        // Spaces the workspace sync brings from the other Mac show without a restart.
        Timer.scheduledTimer(withTimeInterval:3,repeats:true){_ in MainActor.assumeIsolated{_=runtime.refreshHubs();model.settleOverdueFresh();model.sweepNews()}}
        // How hard the Mac is working: Chatterbox holds its own work back before it's too much.
        let pressure=PressureMonitor(runtime:runtime);PressureMonitor.shared=pressure
        pressure.onChange={snapshot in runtime.publishUIRequest("pressure.changed",payload:(try? JSON.value(snapshot)) ?? .null)}
        pressure.start()
        // A provider's limit at 50%, 20% or 5% left: the phone gets a push, the Mac app a
        // notification (Usage.swift; once per level per window).
        UsageLimits.shared.onWarning={warning in
            RuntimeHooks.note("Usage warning: \(warning.title). \(warning.body)")
            MobilePush.shared.post(title:warning.title,body:warning.body,chat:nil,kind:"usage",identity:warning.pushIdentity)
            runtime.publishUIRequest("usage.warning",payload:["title":.string(warning.title),"body":.string(warning.body)])
        }
        // Gemini's limits come from agy on request (Codex and Claude report theirs as they run).
        if !interactiveHost { GeminiUsage.shared.start() }
        // Per-Agent watchers (e.g. Archie watching Outlook Web and assigned USA Archery threads).
        ToolScopes.agentParentScopesLookup = { id in
            AgentStore.shared.agent(id: id).map { ToolScopes.agentParentScopes(for: $0) } ?? []
        }
        AgentWatcherEngine.shared.agentsLookup = {
            AgentStore.shared.automaticWatcherAgents(studio: interactiveHost, assignment: mailOwner, studioOwnsAgents: studioOwnsAgents)
        }
        AgentWatcherEngine.shared.sessionLookup = { id in runtime.session(id) }
        AgentWatcherEngine.shared.scopeSessionsLookup = { agent in AgentStore.shared.matchingSessions(for: agent) }
        AgentWatcherEngine.shared.pressureOverloaded = { PressureMonitor.shared?.snapshot?.level == "overloaded" }
        AgentWatcherEngine.shared.onStatusChange = { AgentStore.shared.watchersChanged() }
        if runsAgents { AgentWatcherEngine.shared.start() }
        NotificationCenter.default.addObserver(forName:Notification.Name("ChatterboxRuntimeOpenPin"),object:nil,queue:.main){note in
            MainActor.assumeIsolated{if let pin=note.object as? Pin,let payload=try? JSON.value(pin){runtime.publishUIRequest("pin.open",payload:payload)}}
        }
        CompanionServer.shared.model=model
        if CompanionServer.shared.isEnabled {CompanionServer.shared.start()}
        // Hub Agents tell the app whenever their status or watchers change.
        AgentStore.shared.onChange={agents in runtime.publishUIRequest("agents.changed",payload:(try? JSON.value(agents)) ?? .null)}
        ProjectIssueStore.shared.onChange={folder in runtime.publishUIRequest("issues.changed",payload:.object(["project":.string(folder)]))}
        // Claude's connector: each sign-in asks the Mac app to Allow it.
        ConnectorServer.shared.onRequest={id,client in runtime.publishUIRequest("connector.request",payload:["id":.string(id.uuidString),"client":.string(client)])}
        if !interactiveHost { ConnectorServer.shared.start() }
        RuntimeHooks.clearSuggestions={NextSteps.shared.clear($0)}
        RuntimeHooks.agentRunEnded={AgentStore.shared.recordAgentRunEnded(agentID:$0,runSessionID:$1,summary:$2)}
        RuntimeHooks.agentTell={try AgentStore.shared.prepareAgentDelegation(agentID:$0,to:$1)}
        RuntimeHooks.speech={try await VoiceHelper.speaker.speech($0)}
        RuntimeHooks.firstMessage={model.adoptPendingMain($0)}
        RuntimeHooks.applyScopeApproval={try AgentStore.shared.applyApprovedScopeChange($0)}
        RuntimeHooks.turnEnded={session in
            AgentWatcherEngine.shared.handleTurnEnded(session)
            if !interactiveHost {
                NextSteps.shared.turnEnded(session,commands:session.availableSlashCommands)
            }
            session.automaticTurn=false
            if session.record.freshStart != nil {DispatchQueue.main.async{model.settleFresh(session)}}
            // A sidequest's answer goes back once the turn has settled.
            if let parent=session.record.sidequestOf {DispatchQueue.main.async{session.sidequestTurnEnded(parent:runtime.session(parent))}}
            // …and a work thread's result goes to its front thread (plans/work-threads.md).
            if let front=session.record.workOf {DispatchQueue.main.async{session.workTurnEnded(front:runtime.session(front))}}
            // A work thread that has reported (a returned sidequest) lets its agent go now (ChatSession+Pressure).
            if session.record.workOf != nil || session.record.sidequestOf != nil {DispatchQueue.main.asyncAfter(deadline:.now()+2){runtime.releaseIdleAgents()}}
        }
        print("chatterboxd ready");fflush(stdout)
        if !interactiveHost { Task { await BedrockModels.shared.refresh() } }
        let started=Date()
        await runtime.resume()
        if !interactiveHost { BrowserHousekeeping.shared.start { runtime.sessions } }
        let waiting=runtime.sessions.filter(\.awaitingHostResume).count
        RuntimeHooks.note("Checked the background host in \(String(format:"%.1f",Date().timeIntervalSince(started)))s"+(waiting>0 ? "; \(waiting) chat(s) still reconnecting":""))
    } catch {fputs("chatterboxd: \(error.localizedDescription)\n",stderr);exit(1)}
}
signal(SIGTERM,SIG_IGN);signal(SIGINT,SIG_IGN)
let stop=DispatchSource.makeSignalSource(signal:SIGTERM,queue:.main)
stop.setEventHandler {MainActor.assumeIsolated {daemon?.stop();exit(0)}};stop.resume()
RunLoop.main.run()
