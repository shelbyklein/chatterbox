import Foundation

func check(_ ok: @autoclosure () throws -> Bool, _ text: String) throws {
    guard try ok() else { throw RuntimeFailure(text) }; print("PASS: \(text)")
}

@MainActor func run() async throws {
    let root = RuntimePaths.data, fm = FileManager.default
    precondition(root.path.hasPrefix("/tmp/chatterbox-test-reports."))
    AppPreferences.defaults.setVolatileDomain(["companionEnabled": true, "mobilePushEnabled": false, "codexFolder": root.path], forName: UserDefaults.argumentDomain)
    let runtime = try ConversationRuntime(root: root), model = DaemonContext(runtime), server = CompanionServer.shared
    server.model = model
    let work = root.deletingLastPathComponent().appendingPathComponent("work").resolvingSymlinksInPath()
    try fm.createDirectory(at: work.appendingPathComponent("images"), withIntermediateDirectories: true)
    func write(_ name: String, _ text: String) throws -> String {
        let url = work.appendingPathComponent(name)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8); return url.path
    }
    _ = try write("images/dot.svg", "<svg xmlns='http://www.w3.org/2000/svg'/>")
    var hub = Hub(name: "Studio Hub"); hub.ensureFolderStructure()
    let space = hub.folder + "/website"; try fm.createDirectory(atPath: space, withIntermediateDirectories: true)
    hub.spokes = [HubSpoke(kind: .project, target: space, label: "Website")]
    try runtime.updateHubs([hub])

    let chat = try model.newChat(in: hub, spaceFolder: space, backend: .claude)
    chat.setTitle("Quarterly numbers")
    let library = ReportLibrary.shared
    func turn(_ items: [DisplayItem]) async {
        let started = Date(); chat.record.items += items.map { var i = $0; i.timestamp = Date(); return i }
        library.turnEnded(chat, since: started); await library.work?.value
    }
    func wrote(_ path: String) -> DisplayItem { DisplayItem(kind: .image, text: "x", attachments: [Attachments.reference(URL(fileURLWithPath: path))]) }

    // Keeping.
    let report = try write("q4.html", "<html><head><title>Q4 &amp;\n  Results</title></head><body><img src=\"images/dot.svg\">one</body></html>")
    await turn([wrote(report), DisplayItem(kind: .assistant, text: "Here: [Q4](<\(report)>)")])
    try check(library.reports.count == 1 && library.reports[0].title == "Q4 & Results" && library.reports[0].versions.count == 1, "a page a turn wrote is kept once, by its title")
    let id = library.reports[0].id
    let first = try String(contentsOf: library.page(id)!, encoding: .utf8)
    try check(first.contains("data:image/svg+xml;base64,") && !first.contains("images/dot.svg"), "its copy has its picture in it")
    await turn([wrote(report)])
    try check(library.reports[0].versions.count == 1, "the same page again isn't a new version")
    _ = try write("q4.html", "<html><head><title>Q4 Final</title></head><body>two</body></html>")
    await turn([DisplayItem(kind: .assistant, text: "Updated [Q4](<\(report)>)")])
    try check(library.reports[0].versions.map(\.number) == [1, 2] && library.reports[0].title == "Q4 Final", "a change is the next version, linked or written")
    try check((try String(contentsOf: library.page(id, version: 1)!, encoding: .utf8)) == first, "the first one still opens as it was")

    // What isn't a report.
    let site = work.appendingPathComponent("site"); let source = try write("site/index.html", "<h1>Site</h1>"), loose = try write("site/out.html", "<h1>Loose <b>page</b></h1>")
    for arguments in [["init", "-q"], ["add", "index.html"]] {
        let git = Process(); git.executableURL = URL(fileURLWithPath: "/usr/bin/git"); git.arguments = ["-C", site.path] + arguments; try git.run(); git.waitUntilExit()
    }
    let template = try write("mail.template.html", "x"), plain = try write("notes.txt", "x")
    await turn([wrote(source), wrote(loose), wrote(template), wrote(plain), wrote(work.path + "/missing.html"), DisplayItem(kind: .assistant, text: "in `\(source)`")])
    try check(Set(library.reports.map(\.title)) == ["Q4 Final", "Loose page"], "not a repository's own page, a template, another file or a missing one: \(library.reports.map(\.title))")

    // The phone.
    func request(_ path: String, _ method: String = "GET", _ body: Data = Data(), _ query: [String: String] = [:], _ headers: [String: String] = [:]) -> HTTPResponse {
        server.respond(to: HTTPRequest(method: method, path: path, query: query, headers: headers, body: body))
    }
    let pair = request("/v1/pair", "POST", try Companion.encoder.encode(Companion.PairRequest(code: server.pairingCode, deviceName: "Reports fixture")))
    let signedIn = [Companion.tokenHeader.lowercased(): try Companion.decoder.decode(Companion.PairResponse.self, from: pair.body).token]
    try check(request("/v1/reports").status == 401 && request("/v1/reports/\(id.uuidString)/page").status == 401, "an unpaired phone gets nothing")
    func list(_ response: HTTPResponse) throws -> [Companion.Report] { try Companion.decoder.decode(Companion.Reports.self, from: response.body).reports }
    let listed = try list(request("/v1/reports", "GET", Data(), [:], signedIn))
    let q4 = listed.first { $0.id == id }
    try check(q4?.name == "q4.html" && q4?.hub == "Studio Hub" && q4?.space == "Website" && q4?.chat == chat.id && q4?.chatTitle == "Quarterly numbers" && q4?.versions.count == 2,
              "the list says what it is, and whose")
    func page(_ version: String?) -> String? {
        let response = request("/v1/reports/\(id.uuidString)/page", "GET", Data(), version.map { ["version": $0] } ?? [:], signedIn)
        return response.fileURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }
    try check(page(nil)?.contains("two") == true && page("1") == first && page("9") == nil && page("../2") == nil, "its newest page, or the one asked for")
    let shown = CompanionMapper.item(DisplayItem(kind: .image, text: "q4.html", attachments: [Attachments.reference(URL(fileURLWithPath: report)), Attachments.reference(URL(fileURLWithPath: source))]))
    try check(shown.attachments.map(\.report) == [id, nil], "the chat's page says which report it is")
    func change(_ change: Companion.ReportChange, _ target: UUID) throws -> HTTPResponse { request("/v1/reports/\(target.uuidString)", "POST", try Companion.encoder.encode(change), [:], signedIn) }
    let pinned = try list(change(.init(pinned: true), id))
    try check(pinned.first { $0.id == id }?.pinned == true, "pinned")
    let other = library.reports.first { $0.title == "Loose page" }!.id
    let left = try list(change(.init(removed: true), other))
    try check(left.map(\.id) == [id] && library.page(other) == nil && fm.fileExists(atPath: loose), "removed: its copies go, the page stays")
    _ = try write("site/out.html", "<h1>Loose again</h1>"); await turn([wrote(loose)])
    try check(library.reports.map(\.id) == [id], "and it doesn't come back")
    let unknown = try change(.init(pinned: true), UUID()); try check(unknown.status == 404, "an unknown report")

    // The Mac windows' own request.
    var told = 0; library.onChange = { told += 1 }
    func ask(_ body: JSON, paths: Bool = true) throws -> JSON { try ReportLibrary.answer(body, model: model, paths: paths) }
    let mac = try ask(["action": "list"]), away = try ask(["action": "list"], paths: false)
    try check(mac["paths"]?[id.uuidString]?.string == report && away["paths"] == nil && mac["reports"] == away["reports"] && away["reports"]?.array?.first?["space"]?.string == "Website",
              "a window on this Mac also gets where each file is")
    let big = "<title>Big</title>" + String(repeating: "0123456789abcdef", count: 160_000); _ = try write("big.html", big); await turn([wrote(work.path + "/big.html")])
    let bigID = library.reports.first { $0.title == "Big" }!.id
    var whole = Data(), pieces = 0
    while true {
        let piece = try ask(["action": "page", "id": .string(bigID.uuidString), "version": 1, "offset": .number(Double(whole.count))])
        whole.append(Data(base64Encoded: piece["data"]!.string!)!); pieces += 1
        if whole.count >= piece["size"]!.int! { break }
    }
    try check(whole == (try Data(contentsOf: library.page(bigID)!)) && pieces == 3 && told == 1, "a large page comes whole in 1 MB pieces, and its arrival was announced")
    let past = try ask(["action": "page", "id": .string(bigID.uuidString), "offset": 99_000_000])
    try check(past["data"]?.string == "", "nothing past the end")
    for bad: JSON in [["action": "page", "id": "../index.json"], ["action": "page", "id": .string(UUID().uuidString)], ["action": "page", "id": .string(bigID.uuidString), "version": 7],
                      ["action": "change", "id": .string(UUID().uuidString), "pinned": true], ["action": "path"], [:]] {
        let answer = try? ask(bad)
        try check(answer == nil, "refused: \(bad)")
    }
    let after = try ask(["action": "change", "id": .string(bigID.uuidString), "removed": true])
    try check(after["reports"]?.array?.count == 1 && library.page(bigID) == nil && told == 2, "removed from the window")
    library.onChange = nil

    // Ten versions, and another start.
    for n in 3...13 { _ = try write("q4.html", "<title>Q4 Final</title>\(n)"); await turn([wrote(report)]) }
    try check(library.reports[0].versions.map(\.number) == Array(4...13) && library.page(id, version: 3) == nil, "the newest ten are kept")
    let again = ReportLibrary(root: root)
    try check(again.reports.map(\.id) == [id] && again.reports[0].pinned != nil && again.reports[0].versions.count == 10 && again.page(id) != nil, "all there after a restart")

    // Chats from before the library.
    chat.onChange?(chat); try runtime.flush()
    let before = root.appendingPathComponent("before"), old = ReportLibrary(root: before)
    old.fill(from: root.appendingPathComponent("Conversations")); await old.work?.value
    try check(Set(old.reports.map(\.title)) == ["Q4 Final", "Loose again", "Big"] && old.reports.allSatisfy { $0.versions.count == 1 && $0.chat == chat.id }, "earlier chats' pages, as they are now: \(old.reports.map(\.title))")
    _ = old.set(old.reports.first { $0.title == "Loose again" }!.id, removed: true)
    let twice = ReportLibrary(root: before); twice.fill(from: root.appendingPathComponent("Conversations")); await twice.work?.value
    try check(twice.reports.count == 2, "looked for only once")
    try Data("not json".utf8).write(to: before.appendingPathComponent("Reports/index.json"))
    let broken = ReportLibrary(root: before)
    let aside = try fm.contentsOfDirectory(atPath: before.appendingPathComponent("Reports").path).contains { $0.hasPrefix("index.unreadable") }
    try check(broken.reports.isEmpty && aside, "a list that can't be read is set aside")
}
setvbuf(stdout, nil, _IOLBF, 0)
Task { @MainActor in do { try await run(); print("ALL PASS: reports"); exit(0) } catch { print("FAIL: \(error)"); exit(1) } }
RunLoop.main.run()
