import Foundation
import Darwin

// The phone's New Space: POST /v1/hubs/<id>/spaces on the background service (DaemonContext),
// which makes the Space the way the Mac's Add Space does (Hub.createSpace) and saves the Hubs.
func check(_ ok: @autoclosure () throws -> Bool, _ text: String) throws {
    guard try ok() else { throw RuntimeFailure(text) }; print("PASS: \(text)")
}

@MainActor func run() async throws {
    let root = RuntimePaths.data
    precondition(root.path.hasPrefix("/tmp/chatterbox-test-hub-spaces."))
    AppPreferences.defaults.setVolatileDomain(["companionEnabled": true, "mobilePushEnabled": false, "codexFolder": root.path],
                                              forName: UserDefaults.argumentDomain)
    let fm = FileManager.default
    let runtime = try ConversationRuntime(root: root), model = DaemonContext(runtime), server = CompanionServer.shared
    server.model = model

    var playcase = Hub(name: "PlayCase", summary: "Retro handheld cases")
    playcase.ensureFolderStructure()
    try check(playcase.folder.hasPrefix(root.path), "the Hub lives in the test's own data folder")
    let product = playcase.folder + "/product"
    try fm.createDirectory(atPath: product, withIntermediateDirectories: true)
    playcase.spokes = [HubSpoke(kind: .project, target: product, label: "Product Line", domainFile: "domains/product.md")]
    // A folder already in the Hub but not one of its Spaces, with a guide that must survive.
    let blog = playcase.folder + "/blog"
    try fm.createDirectory(atPath: blog, withIntermediateDirectories: true)
    try "Keep me".write(toFile: blog + "/CONTEXT.md", atomically: true, encoding: .utf8)
    let playbook = Hub(name: "WordPress Sites", kind: .tagBacked, tagSlug: "wordpress")
    var archived = Hub(name: "Old Hub"); archived.archivedAt = Date()
    try runtime.updateHubs([playcase, playbook, archived])

    func request(_ path: String, _ method: String = "POST", _ body: Data = Data("{}".utf8), _ headers: [String: String] = [:]) -> HTTPRequest {
        HTTPRequest(method: method, path: path, query: [:], headers: headers, body: body)
    }
    let paired = server.respond(to: request("/v1/pair", "POST", try Companion.encoder.encode(
        Companion.PairRequest(code: server.pairingCode, deviceName: "Hub Spaces fixture"))))
    try check(paired.status == 200, "paired fixture phone")
    let token = try Companion.decoder.decode(Companion.PairResponse.self, from: paired.body).token
    let headers = [Companion.tokenHeader.lowercased(): token]
    func create(_ hub: UUID, _ name: String, role: String? = nil, signedIn: Bool = true) throws -> HTTPResponse {
        let body = try Companion.encoder.encode(Companion.HubSpaceCreateRequest(name: name, role: role))
        return server.respond(to: request("/v1/hubs/\(hub.uuidString)/spaces", "POST", body, signedIn ? headers : [:]))
    }
    func message(_ response: HTTPResponse) -> String {
        (try? Companion.decoder.decode(Companion.ErrorResponse.self, from: response.body))?.error ?? ""
    }
    func savedSpokes() -> [HubSpoke] { Hubs.load(from: root).first { $0.id == playcase.id }?.spokes ?? [] }

    try check(try create(playcase.id, "Website", signedIn: false).status == 401, "an unpaired phone can't make a Space")
    try check(fm.fileExists(atPath: playcase.folder + "/website") == false, "nothing was made for it")

    // A new Space: folder, its CONTEXT.md, its guide in domains/, saved and listed.
    let sequence = runtime.state.sequence
    let made = try create(playcase.id, "  Website ", role: " Client Site ")
    try check(made.status == 200, "POST /v1/hubs/<id>/spaces makes a Space")
    let created = try Companion.decoder.decode(Companion.HubSpaceCreated.self, from: made.body)
    let website = RuntimePaths.normalize(playcase.folder + "/website")
    try check(created.space.name == "Website" && created.space.role == "Client Site" && created.space.folder == website,
              "the reply names the new Space, trimmed, with its role and folder")
    try check(fm.fileExists(atPath: website + "/CONTEXT.md"), "its folder has a starter CONTEXT.md")
    let guide = playcase.folder + "/domains/website.md"
    try check(fm.fileExists(atPath: guide) && (try String(contentsOfFile: guide, encoding: .utf8)).contains("# Space: Website (Client Site)"),
              "its guide is in the Hub's domains/")
    let spoke = savedSpokes().first { $0.normalizedTarget == website }
    try check(spoke?.label == "Website" && spoke?.role == "Client Site" && spoke?.domainFile == "domains/website.md",
              "the Space is saved in Hubs.json")
    try check(runtime.hubs.first { $0.id == playcase.id }?.spokes.contains { $0.normalizedTarget == website } == true,
              "the service's own Hubs have it")
    try check(runtime.state.sequence > sequence && runtime.state.events.last?.kind == "runtime.configuration",
              "the Mac app is told the Hubs changed")
    try check(created.hubs.hubs.first { $0.id == playcase.id }?.spaces.contains { $0.id == created.space.id } == true,
              "the reply's Hubs list it")
    let listed = server.respond(to: request("/v1/hubs", "GET", Data(), headers))
    let hubs = try Companion.decoder.decode(Companion.HubList.self, from: listed.body)
    try check(hubs.hubs.first { $0.id == playcase.id }?.spaces.contains { $0.name == "Website" } == true, "GET /v1/hubs lists it")

    // A second Space whose folder name is already a Space gets -2, with its own guide.
    let productTwo = try create(playcase.id, "Product")
    let second = try Companion.decoder.decode(Companion.HubSpaceCreated.self, from: productTwo.body).space
    try check(productTwo.status == 200 && second.folder == RuntimePaths.normalize(playcase.folder + "/product-2"),
              "a folder already used by a Space gets a -2 folder")
    try check(savedSpokes().first { $0.label == "Product" }?.domainFile == "domains/product-2.md"
              && fm.fileExists(atPath: playcase.folder + "/domains/product-2.md"),
              "…and its own guide, not the other Space's")

    // A folder already on disk that isn't a Space is adopted; its CONTEXT.md is kept.
    let adopted = try create(playcase.id, "Blog")
    try check(adopted.status == 200 && (try Companion.decoder.decode(Companion.HubSpaceCreated.self, from: adopted.body)).space.folder
              == RuntimePaths.normalize(blog), "an existing folder that isn't a Space becomes the Space")
    try check((try String(contentsOfFile: blog + "/CONTEXT.md", encoding: .utf8)) == "Keep me", "its CONTEXT.md isn't overwritten")

    // Refusals, each with a message the phone shows and nothing saved.
    let before = savedSpokes().count
    let duplicate = try create(playcase.id, "website")
    try check(duplicate.status == 400 && message(duplicate).contains("already has a Space"), "a name already used in the Hub is refused")
    let blank = try create(playcase.id, "   ")
    try check(blank.status == 400 && message(blank) == "Give the Space a name.", "a blank name is refused")
    let long = try create(playcase.id, String(repeating: "x", count: 81))
    try check(long.status == 400 && message(long).contains("too long"), "a very long name is refused")
    let view = try create(playbook.id, "Plugins")
    try check(view.status == 400 && message(view).contains("Playbook"), "a By Playbook view can't get Spaces")
    try check(try create(archived.id, "Notes").status == 404 && fm.fileExists(atPath: archived.folder + "/notes") == false,
              "an archived Hub is gone")
    try check(try create(UUID(), "Notes").status == 404, "an unknown Hub is gone")
    let garbage = server.respond(to: request("/v1/hubs/\(playcase.id.uuidString)/spaces", "POST", Data("nope".utf8), headers))
    try check(garbage.status == 400, "a malformed request is refused")
    try check(savedSpokes().count == before, "no refusal saved anything")

    // Folder names the sync between Macs won't carry (one stops all of it), or the Hub's own.
    for (name, slug) in [("Notes", "notes-space"), ("Work", "work-space"), ("Domains", "domains-space")] {
        let reserved = try Companion.decoder.decode(Companion.HubSpaceCreated.self, from: try create(playcase.id, name).body).space
        try check(reserved.name == name && reserved.folder == RuntimePaths.normalize(playcase.folder + "/" + slug)
                  && savedSpokes().first { $0.label == name }?.domainFile == "domains/\(slug).md", "\(name) gets the folder \(slug)")
    }

    // The sync rewrites Hubs.json under the running service when a Space is made on another Mac.
    try check(runtime.refreshHubs() == false, "the service's own save isn't taken for a synced change")
    func syncIn(_ name: String) throws {
        var hubs = Hubs.load(from: root)
        let at = hubs.firstIndex { $0.id == playcase.id }!
        hubs[at].spokes.append(HubSpoke(kind: .project, target: playcase.folder + "/" + name.lowercased(), label: name))
        try Hubs.save(hubs, to: root)
    }
    func lists(_ name: String) throws -> Bool {
        let reply = server.respond(to: request("/v1/hubs", "GET", Data(), headers))
        return try Companion.decoder.decode(Companion.HubList.self, from: reply.body).hubs
            .first { $0.id == playcase.id }?.spaces.contains { $0.name == name } == true
    }
    try syncIn("Synced")
    try check(try lists("Synced") == false, "a synced Space isn't known before the service looks")
    let beforeSync = runtime.state.sequence
    try check(runtime.refreshHubs() && (try lists("Synced")), "a synced Space is listed without a restart")
    try check(runtime.state.sequence > beforeSync && runtime.state.events.last?.kind == "runtime.configuration",
              "the Mac app and phone are told")
    try check(runtime.refreshHubs() == false, "nothing more to take in")
    try syncIn("Arrived")
    try check(try create(playcase.id, "Made Here").status == 200, "a Space made right after a sync")
    try check(["Synced", "Arrived", "Made Here"].allSatisfy { name in savedSpokes().contains { $0.label == name } },
              "keeps the synced ones, it doesn't save over them")
    let hubsFile = root.appendingPathComponent("Hubs.json"), good = try Data(contentsOf: hubsFile)
    try Data("[{".utf8).write(to: hubsFile)
    try check(runtime.refreshHubs() == false && (try lists("Synced")), "an unreadable Hubs.json changes nothing")
    try fm.removeItem(at: hubsFile)
    try check(runtime.refreshHubs() == false && (try lists("Synced")), "a missing Hubs.json changes nothing")
    try good.write(to: hubsFile)

    // The Mac app's own Add Space (the same Hub.createSpace) makes the same layout.
    var direct = Hub(name: "Direct")
    let shared = try direct.createSpace(named: "Docs")
    try check(shared.domainFile == "domains/docs.md" && fm.fileExists(atPath: direct.folder + "/docs/CONTEXT.md")
              && direct.spokes == [shared], "Hub.createSpace links the Space and makes its files")
    print("All Hub Spaces service checks passed.")
}

Task { @MainActor in
    do { try await run(); exit(0) } catch { print("FAIL: \(error)"); exit(1) }
}
RunLoop.main.run()
