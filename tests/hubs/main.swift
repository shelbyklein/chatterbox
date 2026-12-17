@testable import ChatterboxTestEngine
import AppKit
import Foundation
import SwiftUI

// Phase 2 + Mac Hubs view test: Hub/HubSpoke persistence, Vertical & Tag-Backed resolution,
// Option A write-boundary isolation (Claude/Gemini extraMountDirectories & Codex writable_roots),
// mid-session diffing, Hub-scoped Tools & Secrets, and HubsView screenshot render.
let app = NSApplication.shared
app.setActivationPolicy(.accessory)

var failures = 0
func check(_ ok: Bool, _ label: String) {
    if !ok {
        failures += 1
        print("FAIL: \(label)")
    } else {
        print("PASS: \(label)")
    }
}

@MainActor func render(_ view: some View, _ size: NSSize, _ path: String, afterMount: (() -> Void)? = nil) async throws {
    let window = NSWindow(contentRect: NSRect(origin: .init(x: 40, y: 40), size: size), styleMask: [.titled], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = NSHostingView(rootView: view.frame(width: size.width, height: size.height).environment(\.colorScheme, .dark).background(Color(white: 0.11)))
    window.orderFrontRegardless()
    try await Task.sleep(for: .milliseconds(400))
    if let afterMount {
        afterMount()
        try await Task.sleep(for: .milliseconds(500))
    }
    let v = window.contentView!
    v.layoutSubtreeIfNeeded()
    let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
    v.cacheDisplay(in: v.bounds, to: rep)
    try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
    window.orderOut(nil)
}

@MainActor func run() async throws {
    let root = ProcessInfo.processInfo.environment["CHATTERBOX_DATA_DIR"]!
    precondition(root.hasPrefix("/tmp/chatterbox-hubs."))
    let fm = FileManager.default

    // 1. Create sample projects, studio, and Context Tags
    let webFolder = root + "/playcase.gg"
    let arcadeFolder = root + "/playcase-arcade"
    let otherIOSFolder = root + "/duo-files"
    let unrelatedFolder = root + "/sandbox"
    for dir in [webFolder, arcadeFolder, otherIOSFolder, unrelatedFolder] {
        try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
    }

    let wpTag = ContextTag(id: "wordpress", name: "WordPress", summary: "SKD Studio CLI & RunCloud servers")
    let iosTag = ContextTag(id: "ios-app", name: "iOS App", summary: "App Store Connect API key uploads", isHubSurface: true, hubTitle: "iPhone Apps")
    let metaTag = ContextTag(id: "meta-ads", name: "Meta Ads", summary: "Meta Ads approval gates")
    wpTag.ensureFolderAndContextFile()
    iosTag.ensureFolderAndContextFile()
    metaTag.ensureFolderAndContextFile()

    var reg = ContextTagRegistry(tags: [wpTag, iosTag, metaTag], projectTags: [:])
    reg.toggleTag("wordpress", forProject: webFolder)
    reg.toggleTag("ios-app", forProject: arcadeFolder)
    reg.toggleTag("ios-app", forProject: otherIOSFolder)
    try ContextTags.save(reg)

    let model = AppModel()
    var marketingStudio = Studio(name: "PlayCase", folder: root + "/studio-playcase")
    marketingStudio.tags = ["meta-ads"]
    try fm.createDirectory(atPath: marketingStudio.folder, withIntermediateDirectories: true)
    model.studios = [marketingStudio]

    // 2. Create Vertical Hub (PlayCase) and Tag-Backed Hub (iPhone Apps)
    let playcaseHub = Hub(
        name: "PlayCase",
        kind: .vertical,
        spokes: [
            HubSpoke(kind: .project, target: webFolder, role: "Website", domainFile: "domains/web.md"),
            HubSpoke(kind: .studio, target: marketingStudio.id.uuidString, role: "Marketing & Product", domainFile: "domains/marketing.md"),
            HubSpoke(kind: .project, target: arcadeFolder, role: "iOS App", domainFile: "domains/arcade.md"),
        ],
        summary: "Magnetic gaming phone case brand: playcase.gg, product/marketing, and PlayCase Arcade."
    )
    let iphoneHub = Hub(
        name: "iPhone Apps",
        kind: .tagBacked,
        folder: iosTag.folder,
        tagSlug: "ios-app",
        summary: "Fleet of iOS apps sharing App Store Connect upload & TestFlight playbooks."
    )
    playcaseHub.ensureFolderStructure()
    iphoneHub.ensureFolderStructure()
    try fm.createDirectory(atPath: playcaseHub.workDirectory + "/arcade-1-2-launch", withIntermediateDirectories: true)
    try fm.createDirectory(atPath: playcaseHub.workDirectory + "/holiday-ad-refresh", withIntermediateDirectories: true)

    check(fm.fileExists(atPath: playcaseHub.contextFile) && fm.fileExists(atPath: playcaseHub.brandDirectory) && fm.fileExists(atPath: playcaseHub.workDirectory),
          "PlayCase Hub folder structure materialized")

    model.hubs = [playcaseHub, iphoneHub]
    model.saveHubs()
    let reloadedHubs = Hubs.load(from: URL(fileURLWithPath: root))
    check(reloadedHubs.count == 2 && reloadedHubs[0].spokes.count == 3, "Hubs.json persisted & decoded cleanly")

    // 3. Create sessions: Hub-root, Arcade spoke, Web spoke, Other iOS spoke, Unrelated
    var webRec = ConversationRecord(model: "default", effort: "", personality: .neutral)
    webRec.projectFolder = webFolder
    webRec.title = "playcase.gg"
    let webSession = model.insertSession(webRec)

    var arcadeRec = ConversationRecord(model: "default", effort: "", personality: .neutral)
    arcadeRec.projectFolder = arcadeFolder
    arcadeRec.title = "playcase-arcade"
    let arcadeSession = model.insertSession(arcadeRec)

    var otherRec = ConversationRecord(model: "default", effort: "", personality: .neutral)
    otherRec.projectFolder = otherIOSFolder
    otherRec.title = "Duo Files"
    let otherIOSSession = model.insertSession(otherRec)

    var sandboxRec = ConversationRecord(model: "default", effort: "", personality: .neutral)
    sandboxRec.projectFolder = unrelatedFolder
    sandboxRec.title = "sandbox"
    let sandboxSession = model.insertSession(sandboxRec)

    let hubRootSession = model.newChat(in: playcaseHub)
    hubRootSession.record.title = "Arcade 1.2 Launch Plan"

    var studioThreadRec = ConversationRecord(model: "default", effort: "", personality: .neutral)
    studioThreadRec.studioID = marketingStudio.id
    studioThreadRec.studioFolder = marketingStudio.folder
    studioThreadRec.title = "Meta Ads Creative Refresh"
    _ = model.insertSession(studioThreadRec)

    // 4. Verify Hub resolution & Option A write boundaries
    let rootResolved = Hubs.resolved(for: hubRootSession)
    check(rootResolved.isHubRoot && rootResolved.primary?.id == playcaseHub.id, "Hub-root session resolves as isHubRoot for PlayCase")
    check(hubRootSession.record.boundFolder == playcaseHub.folder, "Hub-root boundFolder points to Hub folder")
    check(!hubRootSession.record.isInProject, "Hub-root session is not marked isInProject")
    check(Hubs.extraMountDirectories(for: rootResolved).isEmpty, "Option A: Hub-root mounts zero spoke repos")
    check(Hubs.codexWritableRoots(for: rootResolved).isEmpty, "Option A: Hub-root Codex writable_roots excludes spoke repos")
    let rootNote = Prompts.hubNote(rootResolved)
    check(rootNote.contains("Write Boundary:") && rootNote.contains(playcaseHub.workDirectory), "Hub-root prompt states write boundary")

    let arcadeResolved = Hubs.resolved(for: arcadeSession)
    check(!arcadeResolved.isHubRoot && Set(arcadeResolved.all.map(\.id)) == Set([playcaseHub.id, iphoneHub.id]),
          "playcase-arcade spoke resolves BOTH PlayCase (vertical) and iPhone Apps (tag-backed)")
    let arcadeMounts = Hubs.extraMountDirectories(for: arcadeResolved)
    check(arcadeMounts.contains(playcaseHub.folder) && arcadeMounts.contains(iphoneHub.folder) && !arcadeMounts.contains(webFolder),
          "Spoke mounts parent Hub folders without mounting sibling spoke repo")
    let arcadeCodexRoots = Hubs.codexWritableRoots(for: arcadeResolved)
    check(arcadeCodexRoots.contains(playcaseHub.workDirectory) && !arcadeCodexRoots.contains(webFolder),
          "Spoke Codex writable_roots mounts parent Hub work/ without sibling spoke repos")

    let webResolved = Hubs.resolved(for: webSession)
    check(webResolved.all.map(\.id) == [playcaseHub.id], "playcase.gg resolves PlayCase only")

    let otherIOSResolved = Hubs.resolved(for: otherIOSSession)
    check(otherIOSResolved.all.map(\.id) == [iphoneHub.id], "Duo Files dynamically resolves Tag-Backed iPhone Apps Hub via #ios-app")

    let sandboxResolved = Hubs.resolved(for: sandboxSession)
    check(sandboxResolved.isEmpty, "Unrelated sandbox project resolves zero Hubs")

    // 5. Mid-session Hub update diffing
    arcadeSession.record.sentHubKey = ""
    let hubUpdate = arcadeSession.takeHubContextUpdate()
    check(hubUpdate?.contains("PlayCase") == true && hubUpdate?.contains("iPhone Apps") == true, "takeHubContextUpdate emits <app_note> on change")
    check(arcadeSession.takeHubContextUpdate() == nil, "takeHubContextUpdate is silent when unchanged")

    // 6. Hub-scoped Secrets & ToolScopes inheritance
    let vault = SecretVault(directory: URL(fileURLWithPath: root))
    let brandSecret = SecretEntry(name: "PlayCase Brand Key", variable: "PLAYCASE_HUB_KEY", note: "Shared across PlayCase", hubs: [playcaseHub.id])
    try vault.save(brandSecret, value: "super-secret-brand-token")
    check(!brandSecret.isEverywhere, "Hub-scoped secret is not everywhere")
    check(vault.entries(for: hubRootSession).map(\.variable) == ["PLAYCASE_HUB_KEY"], "Hub-root receives Hub-scoped secret")
    check(vault.entries(for: arcadeSession).map(\.variable) == ["PLAYCASE_HUB_KEY"], "Linked spoke receives Hub-scoped secret")
    check(vault.entries(for: sandboxSession).isEmpty, "Unrelated session does NOT receive Hub-scoped secret")

    let hubServer = ToolServer(name: "brand-assets", kind: .command, command: "brand-mcp")
    try ToolScopes.save([
        ToolScope.chatterbox.key: ToolSet(off: [ToolKey.skill("brand-skill")]),
        ToolScope.hub(playcaseHub.id).key: ToolSet(servers: [hubServer], on: [ToolKey.skill("brand-skill")]),
    ])
    let scopesArcade = ToolScopes.scopes(for: arcadeSession)
    let tagIdx = scopesArcade.firstIndex(of: .tag("ios-app"))!
    let hubIdx = scopesArcade.firstIndex(of: .hub(playcaseHub.id))!
    let projIdx = scopesArcade.firstIndex(of: .project(arcadeFolder))!
    check(tagIdx < hubIdx && hubIdx < projIdx, "ToolScopes order: .tag < .hub < .project")
    let effArcade = ToolScopes.effective(for: arcadeSession)
    check(effArcade.servers.map(\.name) == ["brand-assets"] && !effArcade.isOff(ToolKey.skill("brand-skill")), "Spoke inherits Hub server and 'on' override")
    check(ToolScopes.effective(for: sandboxSession).servers.isEmpty, "Unrelated project does not inherit Hub tools")

    // 7. Verify per-Space CONTEXT.md materialization
    let spaceCtx = playcaseHub.ensureSpaceContextFile(for: playcaseHub.spokes[0], displayName: "playcase.gg")
    check(fm.fileExists(atPath: spaceCtx.path) && spaceCtx.relativeDomainFile == "domains/web.md", "Space CONTEXT.md materialized inside Hub domains/")

    // 7b. Verify SpaceIcons symbol & custom name persistence
    let iconKey = SpaceIcons.key(studioID: marketingStudio.id, projectFolder: nil)
    SpaceIcons.shared.setSymbol("gamecontroller", forKey: iconKey)
    SpaceIcons.shared.setName("PlayCase Studio", forKey: iconKey)
    SpaceIcons.shared.reload()
    check(SpaceIcons.shared.symbol(forKey: iconKey) == "gamecontroller", "SpaceIcons persists custom SF Symbol")
    check(SpaceIcons.shared.name(forKey: iconKey) == "PlayCase Studio", "SpaceIcons persists custom Space display name")
    var labeledHub = playcaseHub
    labeledHub.spokes[0].label = "Storefront"
    try Hubs.save([labeledHub, iphoneHub], to: URL(fileURLWithPath: root))
    let labeledReloaded = Hubs.load(from: URL(fileURLWithPath: root))
    check(labeledReloaded.first?.spokes.first?.trimmedLabel == "Storefront", "HubSpoke custom label persists in Hubs.json")
    try Hubs.save([playcaseHub, iphoneHub], to: URL(fileURLWithPath: root))

    // 7c. Verify per-thread folder + CONTEXT.md creation and prompt injection (Hub > Space > Thread)
    let bannerThread = model.newChat(in: marketingStudio)
    bannerThread.record.title = "Banner Fall"
    let bannerCtx = model.createThreadFolder(for: bannerThread)
    check(bannerThread.record.threadFolderName == "banner-fall", "Thread folder slugifies title cleanly")
    check(bannerCtx != nil && fm.fileExists(atPath: bannerCtx!), "Thread CONTEXT.md created on disk")
    let subPrompt = Prompts.studioNote(marketingStudio, threadFolder: bannerThread.record.threadFolder)
    check(subPrompt.contains("## Thread folder: banner-fall") && subPrompt.contains(bannerCtx!), "studioNote injects thread folder and CONTEXT.md")
    check(bannerThread.takeStudioInstructionsUpdate()?.contains("## Thread folder: banner-fall") == true, "Mid-session thread folder update emits <app_note>")

    // 7d. Verify Hub-scoped Agent: memory resolves at <hub>/agent/, cwd is Hub root, and Hub scope covers all linked Spaces
    let deskStore = DeskStore(file: URL(fileURLWithPath: root + "/desk.json"))
    CompanionServer.shared.model = model
    let hubAgent = try deskStore.createAgent(.init(
        name: "Playbot",
        scopeKind: "hub",
        scopeID: playcaseHub.id.uuidString,
        scopeLabel: playcaseHub.name,
        scopes: [Companion.DeskAgentScope(kind: "hub", scopeID: playcaseHub.id.uuidString, label: playcaseHub.name)]
    ))
    let agentMemDir = DeskMemory.forAgent(hubAgent.id).directory.path
    check(agentMemDir == playcaseHub.folder + "/agent", "Hub-scoped Agent memory resolves to <hub>/agent/")
    check(fm.fileExists(atPath: agentMemDir + "/instructions.md") && fm.fileExists(atPath: agentMemDir + "/projects.md"), "Hub Agent memory files seeded inside <hub>/agent/")
    let agentSession = model.sessions.first { $0.id == hubAgent.sessionID }
    check(agentSession?.record.hubID == playcaseHub.id && agentSession?.record.boundFolder == playcaseHub.folder, "Hub-scoped Agent session cwd is Hub root")
    check(deskStore.sessionMatchesAgent(webSession, agent: hubAgent), "Hub-scoped Agent matches linked Project Space thread")
    check(deskStore.sessionMatchesAgent(bannerThread, agent: hubAgent), "Hub-scoped Agent matches linked Studio Space thread")
    check(!deskStore.sessionMatchesAgent(sandboxSession, agent: hubAgent), "Hub-scoped Agent excludes unrelated project")
    check(ToolScopes.agentParentScopes(for: hubAgent).contains(.hub(playcaseHub.id)), "Hub-scoped Agent inherits Hub ToolScopes")

    // 7e. Verify native Hub Space threads (hubID + spaceFolder, projectFolder == nil) stay out of Projects
    //     while keeping their Space cwd, Kits, Hub + Kit secrets, Hub mounts, and Hub Agent visibility.
    let spaceHubThread = model.newChat(in: playcaseHub, spaceFolder: arcadeFolder)
    check(spaceHubThread.record.hubID == playcaseHub.id && spaceHubThread.record.projectFolder == nil, "Hub Space thread has hubID and no projectFolder")
    check(!model.sidebarProjects.contains(where: { $0.id == spaceHubThread.id }), "Hub Space thread does not appear in Projects sidebar")
    check(spaceHubThread.record.boundFolder == arcadeFolder && spaceHubThread.record.threadFolder == arcadeFolder, "Hub Space thread uses Space folder as boundFolder & threadFolder")
    let spaceResolved = Hubs.resolved(for: spaceHubThread, hubs: [playcaseHub, iphoneHub], tagRegistry: reg)
    check(!spaceResolved.isHubRoot && Set(spaceResolved.all.map(\.id)) == Set([playcaseHub.id, iphoneHub.id]),
          "Hub Space thread resolves both vertical Hub and Smart Hub without Hub-root restriction")
    check(Hubs.extraMountDirectories(for: spaceResolved).contains(playcaseHub.folder), "Hub Space thread mounts parent Hub folder")
    check(ContextTags.resolvedSlugs(for: spaceHubThread, registry: reg) == ["ios-app"], "Hub Space thread inherits Space Kits")
    check(ToolScopes.scopes(for: spaceHubThread).contains(.hub(playcaseHub.id)) && ToolScopes.scopes(for: spaceHubThread).contains(.project(arcadeFolder)),
          "Hub Space thread inherits Hub and Space folder ToolScopes")
    check(deskStore.sessionMatchesAgent(spaceHubThread, agent: hubAgent), "Hub-scoped Agent matches native Hub Space thread")

    // 7f. Verify Phase 3 Companion API (/v1/chats Hub groups, /v1/hubs, Space CONTEXT.md, newSession in Hub/Space).
    let arcadeIconKey = SpaceIcons.key(studioID: nil, projectFolder: arcadeFolder)
    SpaceIcons.shared.setSymbol("gamecontroller.fill", forKey: arcadeIconKey)
    SpaceIcons.shared.setName("Arcade App", forKey: arcadeIconKey)
    // Folder-backed Spaces can be assigned by work start --place without
    // being separate project links. Keep the agent relationship for handoff.
    let programming = RuntimePaths.normalize(playcaseHub.folder + "/programming")
    try fm.createDirectory(atPath: programming, withIntermediateDirectories: true)
    SpaceIcons.shared.setName("Programming", forKey: "project:" + programming)
    let delegated = model.newSidechat(of: agentSession!)
    delegated.record.workOf = hubAgent.sessionID
    delegated.record.hubID = playcaseHub.id
    delegated.record.hubFolder = playcaseHub.folder
    delegated.record.studioWorkingFolder = programming
    delegated.setTitle("Delegated work")
    let ordinary = model.newSidechat(of: agentSession!)
    let agentRootJob = try model.newWorkThread(of: agentSession!, title: "Independent Hub job")
    check(agentRootJob.record.hubID == playcaseHub.id && agentRootJob.record.sidechatOf == nil &&
          agentRootJob.record.workOf == nil && agentRootJob.record.pendingHandoff == nil,
          "new agent-started thread inherits its Hub as a completely independent thread")
    for job in [delegated, agentRootJob] {
        check(model.nestingParent(of: job) == nil && !model.childChats(of: agentSession!).contains { $0.id == job.id }
            && !model.sidechats(of: agentSession!).contains { $0.id == job.id }, "agent work is independent in Mac navigation")
    }
    check(model.workThreads(of: agentSession!).isEmpty && model.childChats(of: agentSession!).contains { $0.id == ordinary.id },
          "no agent Work strip and an explicit Sidechat stays attached")
    let chatList = CompanionMapper.chatList(model)
    let hubGroup = chatList.groups.first { $0.hubID == playcaseHub.id }
    check(hubGroup != nil && hubGroup?.kind == .studio, "Companion /v1/chats emits vertical Hub group with backward-compatible kind")
    let assigned = hubGroup?.chats.first { $0.id == delegated.id }
    check(assigned?.workOf == hubAgent.sessionID && assigned?.sidechatOf == nil &&
          assigned?.spaceName == "Programming", "Old Space work belongs to the Hub and keeps only its reporting route")
    let allRows = chatList.groups.flatMap(\.chats)
    check(allRows.filter { $0.id == delegated.id }.count == 1 &&
          chatList.groups.contains { $0.kind == .agents && $0.chats.contains { $0.id == ordinary.id } },
          "Space work appears once and ordinary Sidechats stay with their agent")
    let spaceSummary = hubGroup?.chats.first { $0.id == spaceHubThread.id }
    check(spaceSummary?.hubID == playcaseHub.id && spaceSummary?.hubName == "PlayCase" && spaceSummary?.spaceName == "Arcade App",
          "Companion ChatSummary carries hubID, hubName, and custom spaceName")
    let arcadeSummary = allRows.first { $0.id == arcadeSession.id }
    check(arcadeSummary?.hubName == "PlayCase" && arcadeSummary?.spaceName == "Arcade App",
          "Companion ChatSummary resolves hubName and spaceName for projectFolder Hub spokes")
    let rootSummary = hubGroup?.chats.first { $0.id == hubRootSession.id }
    check(rootSummary?.hubName == "PlayCase" && rootSummary?.spaceName == nil,
          "Companion ChatSummary carries hubName without spaceName for Hub-root threads")
    let sandboxSummary = allRows.first { $0.id == sandboxSession.id }
    check(sandboxSummary?.hubName == nil && sandboxSummary?.spaceName == nil,
          "Companion ChatSummary leaves hubName/spaceName nil for non-Hub threads")
    check(SessionOriginLabel.hubOnlyText(for: spaceHubThread, in: model) == "PlayCase \u{203A} Arcade App",
          "SessionOriginLabel.hubOnlyText formats Hub › Space for native Hub Space thread")
    check(SessionOriginLabel.hubOnlyText(for: arcadeSession, in: model) == "PlayCase \u{203A} Arcade App",
          "SessionOriginLabel.hubOnlyText formats Hub › Space for projectFolder Hub spoke")
    check(SessionOriginLabel.hubOnlyText(for: hubRootSession, in: model) == "PlayCase",
          "SessionOriginLabel.hubOnlyText returns Hub name at Hub root")
    check(SessionOriginLabel.hubOnlyText(for: sandboxSession, in: model) == nil,
          "SessionOriginLabel.hubOnlyText returns nil for non-Hub projects")

    // Verify live deskStatus mapping across ready, working, waiting, needsYou, unlinked, and Done.
    let deskReady = try deskStore.add(.init(text: "Ship Arcade 1.2"))
    try deskStore.link(deskReady.id, .init(chatID: spaceHubThread.id))
    let deskWorking = try deskStore.add(.init(text: "Build web landing page"))
    try deskStore.link(deskWorking.id, .init(chatID: webSession.id))
    webSession.isRunning = true
    let deskWaiting = try deskStore.add(.init(text: "Await App Review"))
    try deskStore.link(deskWaiting.id, .init(chatID: arcadeSession.id))
    try deskStore.hold(deskWaiting.id, reason: "response")
    let deskNeedsYou = try deskStore.add(.init(text: "Confirm launch copy"))
    try deskStore.link(deskNeedsYou.id, .init(chatID: hubRootSession.id))
    hubRootSession.record.items.append(DisplayItem(kind: .assistant, text: "Should I publish the launch copy now?", phase: .final))
    let deskDone = try deskStore.add(.init(text: "Old completed work"))
    let doneSession = model.newChat()
    doneSession.setTitle("Done chat")
    try deskStore.link(deskDone.id, .init(chatID: doneSession.id))
    try deskStore.complete(doneSession.id)
    let statusList = CompanionMapper.chatList(model, desk: deskStore)
    let statusRows = statusList.groups.flatMap(\.chats) + (statusList.directoryExtras ?? [])
    check(statusRows.first { $0.id == spaceHubThread.id }?.deskStatus == "ready", "CompanionMapper stamps ready deskStatus")
    check(statusRows.first { $0.id == webSession.id }?.deskStatus == "working", "CompanionMapper stamps working deskStatus")
    check(statusRows.first { $0.id == arcadeSession.id }?.deskStatus == "waiting", "CompanionMapper stamps waiting deskStatus")
    check(statusRows.first { $0.id == hubRootSession.id }?.deskStatus == "needsYou", "CompanionMapper stamps needsYou deskStatus")
    check(statusRows.first { $0.id == sandboxSession.id }?.deskStatus == nil, "CompanionMapper leaves unlinked thread deskStatus nil")
    check(CompanionMapper.summary(doneSession, deskStatuses: deskStore.openTaskStatuses(in: model)).deskStatus == nil, "CompanionMapper omits Done tasks from deskStatus")
    let deskSnap = deskStore.snapshot()
    check(Companion.DeskCardStatus.status(for: arcadeSession.id, in: deskSnap) == .waiting, "DeskCardStatus fallback resolves waiting")
    check(Companion.DeskCardStatus.status(for: hubRootSession.id, in: deskSnap) == .needsYou, "DeskCardStatus fallback resolves needsYou")
    check(Companion.DeskCardStatus.status(for: webSession.id, in: deskSnap, isRunning: true) == .working, "DeskCardStatus fallback resolves working")
    check(Companion.DeskCardStatus.status(for: spaceHubThread.id, in: deskSnap) == .ready, "DeskCardStatus fallback resolves ready")
    check(Companion.DeskCardStatus.status(for: sandboxSession.id, in: deskSnap) == nil, "DeskCardStatus fallback returns nil when unlinked")

    // Render Mac Activity cards showing Hub › Space subtitles and color-coded Desk status rows.
    let activityCardSample = CardRows(items: [hubRootSession, webSession, spaceHubThread, arcadeSession, sandboxSession], columns: 2, spacing: 8) { session in
        ThreadCard(
            session: session,
            expanded: false,
            iconOnly: false,
            selected: false,
            showsThumbnail: false,
            showOrigin: false,
            showHubOriginBelowTitle: true,
            deskStatus: Companion.DeskCardStatus.status(for: session.id, in: deskSnap, isRunning: session.isRunning)
        ) {}
    }
    .padding(16)
    .frame(width: 440)
    .background(Color(nsColor: .windowBackgroundColor))
    .environment(model)
    try await render(activityCardSample, NSSize(width: 440, height: 420), root + "/activity-cards-mac.png")
    check(fm.fileExists(atPath: root + "/activity-cards-mac.png"), "Rendered Mac Activity cards with Hub › Space and Desk rows")
    webSession.isRunning = false
    hubRootSession.record.items.removeAll()
    let hubList = CompanionMapper.hubList(model)
    let playcaseSummary = hubList.hubs.first { $0.id == playcaseHub.id }
    let iphoneSummary = hubList.hubs.first { $0.id == iphoneHub.id }
    check(playcaseSummary != nil && playcaseSummary?.isPlaybookView == false, "Companion /v1/hubs returns vertical PlayCase Hub")
    check(iphoneSummary != nil && iphoneSummary?.isPlaybookView == true, "Companion /v1/hubs returns By Playbook view")
    check(playcaseSummary?.spaces.filter { $0.threadIDs.contains(delegated.id) }.map(\.name) == ["Programming"],
          "delegated work appears in the named Space filter")
    let arcadeSpaceSummary = playcaseSummary?.spaces.first { $0.folder == arcadeFolder }
    check(arcadeSpaceSummary?.name == "Arcade App" && arcadeSpaceSummary?.iconSymbol == "gamecontroller.fill",
          "Companion /v1/hubs Space includes custom name and SF Symbol from SpaceIcons/SpaceNames")
    check(arcadeSpaceSummary?.threadIDs.contains(spaceHubThread.id) == true, "Companion /v1/hubs Space includes its native Hub Space thread")
    check(playcaseSummary?.agentIDs?.contains(hubAgent.id) == true, "Companion /v1/hubs includes Hub-scoped Agent ID")
    let hubDoc = CompanionMapper.hubContextDocument(for: playcaseHub, spaceFolder: nil)
    let spaceDoc = CompanionMapper.hubContextDocument(for: playcaseHub, spaceFolder: arcadeFolder)
    check(hubDoc.path == playcaseHub.contextFile && !hubDoc.content.isEmpty, "Companion Hub CONTEXT.md resolves and reads cleanly")
    check(spaceDoc.subtitle == "PlayCase Space guide" && !spaceDoc.content.isEmpty, "Companion Space CONTEXT.md resolves and reads cleanly")
    CompanionServer.shared.model = model
    let phoneSpaceThread = try CompanionServer.shared.newSession(project: nil, studio: nil, hub: playcaseHub.id, spaceFolder: arcadeFolder, backend: nil)
    check(phoneSpaceThread.record.hubID == playcaseHub.id && phoneSpaceThread.record.threadFolder == arcadeFolder && phoneSpaceThread.record.projectFolder == nil,
          "Companion POST /v1/chats with hub + spaceFolder creates native Hub Space thread")

    // 7g. Scale & index checks: simulate a large Hub (25 Spaces, 400 sessions) and verify
    // cached path normalization, O(1) SessionIndex Hub/folder lookups, and fast Companion /v1/hubs.
    var largeSpokes: [HubSpoke] = []
    let largeHubFolder = root + "/Hubs/LargeHub"
    for i in 0..<25 {
        let spFolder = largeHubFolder + "/space-\(i)"
        try fm.createDirectory(atPath: spFolder, withIntermediateDirectories: true)
        largeSpokes.append(HubSpoke(kind: .project, target: spFolder, label: "Space \(i)", role: "Site"))
    }
    let largeHub = Hub(name: "LargeHub", kind: .vertical, folder: largeHubFolder, spokes: largeSpokes)
    largeHub.ensureFolderStructure()
    model.hubs.append(largeHub)
    for i in 0..<400 {
        let spIdx = i % 25
        let spFolder = RuntimePaths.normalize(largeHubFolder + "/space-\(spIdx)")
        let s = model.newChat(in: largeHub, spaceFolder: spFolder + "/thread-\(i)")
        s.setTitle("Large Thread \(i)")
    }
    let rebuildsBefore = model.sessionIndexRebuilds
    let t0 = CFAbsoluteTimeGetCurrent()
    var matchedTotal = 0
    for _ in 0..<5 {
        for spoke in largeHub.spokes {
            matchedTotal += model.nonStudioSessions(underNormalizedFolder: spoke.normalizedTarget).count
        }
        _ = CompanionMapper.hubList(model)
    }
    let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
    check(matchedTotal == 5 * 400, "Indexed folder lookup finds all 400 Space threads across 25 Spaces (got \(matchedTotal))")
    check(model.sessionIndexRebuilds == rebuildsBefore + 1 || model.sessionIndexRebuilds == rebuildsBefore,
          "Repeated Hub/Space lookups do not rebuild SessionIndex (before=\(rebuildsBefore), after=\(model.sessionIndexRebuilds))")
    check(elapsedMs < 1500, "5x full large-Hub (25 Spaces, 400 threads) indexed + /v1/hubs passes finish fast (\(Int(elapsedMs)) ms)")

    // Verify dynamic folder attachment invalidates SessionIndex via ConversationRecord.Place.
    let looseHubThread = model.newChat(in: largeHub)
    let targetSpaceFolder = RuntimePaths.normalize(largeHubFolder + "/space-0")
    let beforeAttachCount = model.nonStudioSessions(underNormalizedFolder: targetSpaceFolder).count
    looseHubThread.record.studioWorkingFolder = targetSpaceFolder + "/attached-later"
    let afterAttachCount = model.nonStudioSessions(underNormalizedFolder: targetSpaceFolder).count
    check(afterAttachCount == beforeAttachCount + 1, "Attaching a thread folder refreshes SessionIndex folder lookup")

    // 8. Render 2-tiered monochrome Hubs sidebar beside wide thread pane
    model.selectedHubID = playcaseHub.id
    model.showingHubs = true
    model.selectedID = hubRootSession.id
    let previewShell = HStack(spacing: 0) {
        HubsSidebarView()
            .frame(width: 520)
        Divider()
        VStack(spacing: 8) {
            Text(hubRootSession.title).font(.title3.weight(.semibold))
            Text("Wide right view reserved for the open thread")
                .font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    try await render(previewShell.environment(model), NSSize(width: 1120, height: 820), root + "/hubs-view.png")
    check(fm.fileExists(atPath: root + "/hubs-view.png"), "HubsView rendered screenshot")

    // Move from another sidebar, including a context-menu move of an unselected chat.
    let moved = model.newChat()
    moved.setTitle("Launch checklist")
    moved.draft = "Draft kept through the move"
    model.selectedID = hubRootSession.id
    model.showActivity()
    let reveal = model.sidebarRevealRequest
    moved.isRunning = true
    model.move(moved, toHub: playcaseHub, spaceFolder: webFolder)
    check(model.showingActivity && model.selectedID == hubRootSession.id && model.pendingSpaceMove == nil
          && model.sidebarRevealRequest == reveal && moved.record.hubID == nil, "A blocked move leaves navigation alone")
    moved.isRunning = false
    model.move(moved, toHub: playcaseHub, spaceFolder: nil)
    check(model.showingActivity && model.pendingSpaceMove == nil, "Moving to a Hub root keeps existing navigation")
    model.selectedHubID = largeHub.id
    model.move(moved, toHub: playcaseHub, spaceFolder: webFolder)
    check(model.showingHubs && !model.showingActivity && model.selectedHubID == playcaseHub.id
          && model.selectedID == moved.id && model.sidebarRevealRequest > reveal,
          "A Space move selects that Hub, reveals the sidebar and opens the moved chat")
    check(model.pendingSpaceMove?.spaceID == playcaseHub.spokes[0].id && moved.record.threadFolder == webFolder
          && moved.draft == "Draft kept through the move", "Destination matches the actual Space and preserves the draft")
    var searchesCleared = 0
    let sidebar = HubsSidebarView(clearSearch: { searchesCleared += 1 }).environment(model)
    try await render(sidebar, NSSize(width: 550, height: 740), root + "/moved-space.png")
    check(model.pendingSpaceMove == nil && searchesCleared == 1, "A newly mounted sidebar consumes the destination once")

    // Simulate the sheet creating a Space before moving the current chat.
    let nested = HubSpoke(kind: .project, target: webFolder + "/launch", label: "Launch")
    try fm.createDirectory(atPath: nested.target, withIntermediateDirectories: true)
    try await render(sidebar, NSSize(width: 550, height: 740), root + "/moved-new-space.png") {
        model.hubs[0].spokes.append(nested)
        model.move(moved, toHub: playcaseHub, spaceFolder: nested.target)
    }
    check(model.pendingSpaceMove == nil && searchesCleared == 2 && model.selectedID == moved.id &&
          moved.record.threadFolder == nested.target, "An existing sidebar follows the same chat to a new nested Space")

    // The chat can sort beyond the first 20 entries in the destination.
    for i in 0..<24 {
        let newer = model.newChat(in: playcaseHub, spaceFolder: webFolder)
        newer.setTitle("Recent thread \(i)")
    }
    model.selectedID = moved.id
    try await render(sidebar, NSSize(width: 550, height: 560), root + "/moved-older.png") {
        model.move(moved, toHub: playcaseHub, spaceFolder: webFolder)
    }
    check(model.pendingSpaceMove == nil && searchesCleared == 3 && model.selectedID == moved.id,
          "A repeat move into a busy Space reveals the selected thread")
    if failures > 0 {
        print("\(failures) failed")
        exit(1)
    }
    print("All Phase 2 Hubs checks passed.")
}

Task { @MainActor in
    do {
        try await run()
        exit(0)
    } catch {
        print("ERROR: \(error)")
        exit(1)
    }
}
RunLoop.main.run()
