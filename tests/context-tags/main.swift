@testable import ChatterboxTestEngine
import AppKit
import Foundation
import SwiftUI

// Phase 1 ICM tests: thin L0 Capabilities shelf, ContextTag Codable/resolution/hygiene,
// tag-scoped Secrets and ToolScopes, mid-session diffing, and Settings → Context Tags render.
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

@MainActor func render(_ view: some View, _ size: NSSize, _ path: String) async throws {
    let window = NSWindow(contentRect: NSRect(origin: .init(x: 40, y: 40), size: size), styleMask: [.titled], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = NSHostingView(rootView: view.frame(width: size.width, height: size.height).environment(\.colorScheme, .dark).background(Color(white: 0.12)))
    window.orderFrontRegardless()
    try await Task.sleep(for: .milliseconds(350))
    let v = window.contentView!
    v.layoutSubtreeIfNeeded()
    let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
    v.cacheDisplay(in: v.bounds, to: rep)
    try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
    window.orderOut(nil)
}

@MainActor func run() async throws {
    let root = ProcessInfo.processInfo.environment["CHATTERBOX_DATA_DIR"]!
    precondition(root.hasPrefix("/tmp/chatterbox-context-tags."))
    let fm = FileManager.default

    // 1. Backward-compatible Codable decoding
    let legacyStudioJSON = #"{"id":"11111111-1111-1111-1111-111111111111","name":"Legacy","folder":"/tmp/legacy","createdAt":0}"#
    let decodedStudio = try JSONDecoder().decode(Studio.self, from: Data(legacyStudioJSON.utf8))
    check(decodedStudio.tags == nil && decodedStudio.name == "Legacy", "legacy Studio without tags decodes cleanly")

    let legacySecretJSON = #"{"id":"22222222-2222-2222-2222-222222222222","name":"RunCloud","variable":"RUNCLOUD","projects":[],"studios":[]}"#
    let decodedSecret = try JSONDecoder().decode(SecretEntry.self, from: Data(legacySecretJSON.utf8))
    check(decodedSecret.tags.isEmpty && decodedSecret.isEverywhere, "legacy SecretEntry without tags decodes cleanly")

    let bareTagArrayJSON = ##"[{"id":"#WordPress ","name":"WordPress"}]"##
    let decodedReg = try JSONDecoder().decode(ContextTagRegistry.self, from: Data(bareTagArrayJSON.utf8))
    check(decodedReg.tags.count == 1 && decodedReg.tags[0].id == "wordpress", "ContextTagRegistry decodes bare [ContextTag] and normalizes slug")

    // 2. Thin L0 Capabilities shelf
    let capDir = Prompts.ensureCapabilitiesShelf()
    let expectedFiles = ["snippet.md", "sidequest-and-tell.md", "agent-browser.md", "desk.md", "pc-errand.md", "work-threads.md"]
    for file in expectedFiles {
        let p = capDir.appendingPathComponent(file).path
        let content = (try? String(contentsOfFile: p, encoding: .utf8)) ?? ""
        check(fm.fileExists(atPath: p) && content.count > 100, "Capabilities/\(file) materialized (\(content.count) chars)")
    }
    let l0 = Prompts.agentInstructions(.neutral, workThreads: true)
    print("INFO: L0 agentInstructions(.neutral) = \(l0.count) chars (~\(l0.count / 4) tokens)")
    check(l0.count < 6500, "L0 agentInstructions stays compact (\(l0.count) chars < 6500)")
    check(l0.contains("Capabilities/desk.md") && l0.contains("desk track") && l0.contains("--goal"), "L0 points to Capabilities/desk.md with desk track --goal")
    check(l0.contains("Capabilities/agent-browser.md") && l0.contains("Interactive cards (A2UI)") && l0.contains("Drafts"), "L0 keeps UI invariants and capability pointers")

    // 3. Context Tags registry + resolution + hygiene (ad-hoc tags ignored)
    let wpTag = ContextTag(id: "wordpress", name: "WordPress", summary: "SKD Studio CLI and RunCloud servers")
    let iosTag = ContextTag(id: "ios-app", name: "iOS App", summary: "App Store Connect API key uploads", isHubSurface: true, hubTitle: "iPhone Apps")
    wpTag.ensureFolderAndContextFile()
    iosTag.ensureFolderAndContextFile()
    check(fm.fileExists(atPath: wpTag.contextFile) && fm.fileExists(atPath: iosTag.contextFile), "tag CONTEXT.md files created in isolated test Tags/")

    let projectA = root + "/proj-wp"
    let projectB = root + "/proj-plain"
    try fm.createDirectory(atPath: projectA, withIntermediateDirectories: true)
    try fm.createDirectory(atPath: projectB, withIntermediateDirectories: true)

    var registry = ContextTagRegistry(tags: [wpTag, iosTag], projectTags: [:])
    registry.toggleTag("wordpress", forProject: projectA)
    try ContextTags.save(registry)
    let reloaded = ContextTags.load()
    check(reloaded.slugs(forProject: projectA) == ["wordpress"], "project tag assignment persisted")

    let model = AppModel()
    var studio = Studio(name: "PlayCase Arcade", folder: root + "/studio-arcade")
    studio.tags = ["ios-app"]
    try fm.createDirectory(atPath: studio.folder, withIntermediateDirectories: true)
    model.studios = [studio]

    var recWP = ConversationRecord(model: "default", effort: "", personality: .neutral)
    recWP.projectFolder = projectA
    recWP.tags = ["ad-hoc-ui-pill"]
    let sessionWP = model.insertSession(recWP)

    var recPlain = ConversationRecord(model: "default", effort: "", personality: .neutral)
    recPlain.projectFolder = projectB
    recPlain.tags = ["random-filter-only"]
    let sessionPlain = model.insertSession(recPlain)

    var recStudio = ConversationRecord(model: "default", effort: "", personality: .neutral)
    recStudio.studioID = studio.id
    let sessionStudio = model.insertSession(recStudio)

    let wpResolved = ContextTags.resolvedTags(for: sessionWP)
    let plainResolved = ContextTags.resolvedTags(for: sessionPlain)
    let studioResolved = ContextTags.resolvedTags(for: sessionStudio)
    check(wpResolved.map(\.id) == ["wordpress"], "project session resolves curated #wordpress and ignores ad-hoc tag")
    check(plainResolved.isEmpty, "untagged project with ad-hoc UI tag resolves zero Context Tags")
    check(studioResolved.map(\.id) == ["ios-app"], "Studio session resolves Studio.tags (#ios-app)")

    let fullWP = Prompts.fullInstructions(.neutral, backend: .claude, projectFolder: projectA, contextTags: wpResolved)
    check(fullWP.contains("# Context Tags (read on demand)") && fullWP.contains(wpTag.contextFile), "fullInstructions injects Context Tag catalog pointer")

    // Mid-session diffing
    sessionWP.record.sentTagsKey = ContextTags.noteKey(for: [])
    let firstUpdate = sessionWP.takeContextTagsUpdate()
    check(firstUpdate?.contains("#wordpress") == true, "takeContextTagsUpdate emits <app_note> when tags appear")
    check(sessionWP.takeContextTagsUpdate() == nil, "takeContextTagsUpdate is silent when unchanged")
    registry.toggleTag("wordpress", forProject: projectA)
    try ContextTags.save(registry)
    let clearedUpdate = sessionWP.takeContextTagsUpdate()
    check(clearedUpdate?.contains("no longer has active Context Tags") == true, "takeContextTagsUpdate reports cleared tags")
    registry.toggleTag("wordpress", forProject: projectA)
    try ContextTags.save(registry)

    // 4. Tag-scoped Secrets
    let vault = SecretVault(directory: URL(fileURLWithPath: root))
    let wpSecret = SecretEntry(name: "RunCloud", variable: "RUNCLOUD", note: "WP servers", tags: ["wordpress"])
    try vault.save(wpSecret, value: "super-secret-runcloud-token")
    check(!wpSecret.isEverywhere, "tag-scoped secret is not everywhere")
    check(vault.entries(for: sessionWP).map(\.variable) == ["RUNCLOUD"], "#wordpress project receives #wordpress secret")
    check(vault.entries(for: sessionPlain).isEmpty, "untagged project does NOT receive #wordpress secret")
    check(vault.entries(for: sessionStudio).isEmpty, "#ios-app studio does NOT receive #wordpress secret")

    // 5. Tag-scoped ToolScopes + inheritance order
    let wpServer = ToolServer(name: "wp-cli-mcp", kind: .command, command: "wp-mcp")
    try ToolScopes.save([
        ToolScope.chatterbox.key: ToolSet(off: [ToolKey.skill("noisy")]),
        ToolScope.tag("wordpress").key: ToolSet(servers: [wpServer], on: [ToolKey.skill("noisy")]),
        ToolScope.project(projectA).key: ToolSet(off: [ToolKey.connector("Unused")]),
    ])
    let scopesWP = ToolScopes.scopes(for: sessionWP)
    check(scopesWP.contains(.tag("wordpress")), "ToolScopes.scopes includes .tag(wordpress)")
    let tagIdx = scopesWP.firstIndex(of: .tag("wordpress"))!
    let projIdx = scopesWP.firstIndex(of: .project(projectA))!
    check(tagIdx < projIdx, ".tag applies before .project so project overrides win")
    let effWP = ToolScopes.effective(for: sessionWP)
    let effPlain = ToolScopes.effective(for: sessionPlain)
    check(effWP.servers.map(\.name) == ["wp-cli-mcp"] && !effWP.isOff(ToolKey.skill("noisy")), "#wordpress session inherits tag server and tag 'on' override")
    check(effPlain.servers.isEmpty && effPlain.isOff(ToolKey.skill("noisy")), "untagged session does not inherit #wordpress tools")

    // 6. Render Settings → Context Tags view
    try await render(ContextTagsSettingsView().environment(model), NSSize(width: 780, height: 760), root + "/context-tags-settings.png")
    check(fm.fileExists(atPath: root + "/context-tags-settings.png"), "ContextTagsSettingsView rendered screenshot")

    if failures > 0 {
        print("\(failures) failed")
        exit(1)
    }
    print("All Phase 1 Context Tags checks passed.")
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
