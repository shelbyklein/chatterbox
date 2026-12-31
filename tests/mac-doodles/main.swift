@testable import Chatterbox
import AppKit
import SwiftUI
import WebKit
setbuf(stdout, nil)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)

func check(_ ok: Bool, _ text: String) throws {
    guard ok else { throw NSError(domain: text, code: 1) }; print("PASS: \(text)")
}
@MainActor func until(_ text: String, seconds: Double = 20, _ ok: () async throws -> Bool) async throws {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end { if try await ok() { return }; try await Task.sleep(for: .milliseconds(60)) }
    throw NSError(domain: "timed out: " + text, code: 1)
}
let samples = URL(fileURLWithPath: ProcessInfo.processInfo.environment["DOODLE_SAMPLES"]!)

/// A Mac's kept pages, as its service writes them.
struct Library {
    let data: URL
    var reports: [[String: Any]] = []
    static let iso = ISO8601DateFormatter()
    init(_ data: URL) { self.data = data }

    @discardableResult mutating func add(_ title: String, _ sample: String, days: Double, versions: Int = 1, chat: UUID = UUID(), pinned: Bool = false) throws -> UUID {
        let id = UUID(), folder = data.appendingPathComponent("Reports/\(id.uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let page = try Data(contentsOf: samples.appendingPathComponent(sample))
        var rows: [[String: Any]] = []
        for n in 1...versions {
            let bytes = page + Data("<!-- \(title) \(n) -->".utf8)
            try bytes.write(to: folder.appendingPathComponent("\(n).html"))
            rows.append(["number": n, "at": Self.iso.string(from: Date().addingTimeInterval(-days * 86400 - Double(versions - n) * 3600)), "bytes": bytes.count, "hash": "\(id)\(n)"])
        }
        var row: [String: Any] = ["id": id.uuidString, "path": data.appendingPathComponent("files/\(sample)").path, "title": title, "chat": chat.uuidString,
                                  "created": rows[0]["at"]!, "versions": rows]
        if pinned { row["pinned"] = rows[0]["at"]! }
        reports.append(row)
        return id
    }
    func save() throws {
        try JSONSerialization.data(withJSONObject: ["filled": true, "reports": reports]).write(to: data.appendingPathComponent("Reports/index.json"))
    }
}

/// A connection to one of the services, asked one thing at a time.
final class Peer: @unchecked Sendable {
    let socket: URL, role: String
    private var fd: Int32 = -1, buffer = Data()
    private(set) var events: Set<String> = []
    private let queue = DispatchQueue(label: "peer")
    init(_ socket: URL, role: String) { self.socket = socket; self.role = role }
    func ask(_ operation: String, _ body: JSON) async throws -> JSON {
        try await withCheckedThrowingContinuation { done in
            queue.async {
                do {
                    if self.fd < 0 {
                        guard let fd = UnixSocket.connect(to: self.socket) else { throw StudioLinkError.disconnected }
                        self.fd = fd
                        _ = try self.call("hello", ["role": .string(self.role)])
                    }
                    done.resume(returning: try self.call(operation, body))
                } catch { done.resume(throwing: error) }
            }
        }
    }
    private func call(_ operation: String, _ body: JSON) throws -> JSON {
        let id = UUID().uuidString
        var line = try JSON.object(["version": 1, "id": .string(id), "operation": .string(operation), "body": body]).encoded(); line.append(10)
        guard line.withUnsafeBytes({ write(fd, $0.baseAddress!, $0.count) }) == line.count else { throw StudioLinkError.disconnected }
        var bytes = [UInt8](repeating: 0, count: 1 << 16), scanned = 0
        while true {
            while let end = buffer[(buffer.startIndex + scanned)...].firstIndex(of: 10) {
                let reply = try JSON.parse(Data(buffer[..<end])); buffer = Data(buffer[(end + 1)...]); scanned = 0
                if let kind = reply["event"]?["kind"]?.string { events.insert(kind) }
                guard reply["id"]?.string == id else { continue }
                if let error = reply["error"]?.string { throw StudioLinkError.remote(error) }
                return reply["result"] ?? .null
            }
            scanned = buffer.count
            let n = read(fd, &bytes, bytes.count)
            guard n > 0 else { Darwin.close(fd); fd = -1; throw StudioLinkError.disconnected }
            buffer.append(contentsOf: bytes.prefix(n))
        }
    }
}

// MARK: Two real services, and the window's model over them

@MainActor func services(_ root: URL) async throws {
    let env = ProcessInfo.processInfo.environment, fm = FileManager.default
    let suite = env["DOODLE_SUITE"]!, defaults = UserDefaults(suiteName: suite + ".window")!
    let mine = root.appendingPathComponent("mine"), theirs = root.appendingPathComponent("theirs")
    var here = Library(mine), there = Library(theirs)
    let photo = try here.add("Homepage Photo Review", "homepage-photo-review.html", days: 0.1, versions: 3)
    try here.add("Old Plan", "launch-plan.html", days: 30)
    let wall = try there.add("Poster Wall", "poster-wall.html", days: 1, versions: 2)
    let pinned = try there.add("Monthly Numbers", "monthly-numbers.html", days: 40, pinned: true)
    try here.save(); try there.save()
    var running: [Process] = []
    defer { for p in running where p.isRunning { p.terminate(); p.waitUntilExit() } }
    for (data, name) in [(mine, "mine"), (theirs, "theirs")] {
        let p = Process(); p.executableURL = URL(fileURLWithPath: env["DOODLE_SERVICE"]!)
        p.environment = env.merging(["CHATTERBOX_DATA_DIR": data.path, "CHATTERBOX_HOST_DIR": root.appendingPathComponent(name + "-host").path, "CHATTERBOX_PREFERENCES_SUITE": suite + "." + name,
                                     "CHATTERBOX_COMPANION_PORT": "0", "CHATTERBOX_CONNECTOR_PORT": "0", "CHATTERBOX_TEST_TRUST_UI": "1"]) { $1 }
        let log = root.appendingPathComponent(name + ".log"); fm.createFile(atPath: log.path, contents: nil)
        p.standardOutput = try FileHandle(forWritingTo: log); p.standardError = p.standardOutput
        try p.run(); running.append(p)
    }
    let window = Peer(mine.appendingPathComponent("daemon.sock"), role: "ui"), link = Peer(theirs.appendingPathComponent("daemon.sock"), role: "agents-ui")
    for peer in [window, link] { try await until("a service starts") { (try? await peer.ask("health", [:])["state"]?.string) == "ready" } }

    // Who may ask, and what they're told.
    let agent = Peer(mine.appendingPathComponent("daemon.sock"), role: "agent")
    let refused = try? await agent.ask("doodles", ["action": "list"])
    try check(refused == nil, "an agent gets none of it")
    let mineList = try await window.ask("doodles", ["action": "list"]), theirList = try await link.ask("doodles", ["action": "list"])
    try check(mineList["paths"]?[photo.uuidString]?.string?.hasSuffix("homepage-photo-review.html") == true && theirList["paths"] == nil && theirList["reports"]?.array?.count == 2,
              "this Mac's window is told where the files are; the other Mac is not")
    let path = try? await window.ask("doodles", ["action": "page", "id": "../../index.json"])
    try check(path == nil, "a page is asked for by its id only")

    // The window's model.
    enum Way { case open, cut, old, cutAfter(Int) }
    var way = Way.open, asked = 0
    func make(_ data: URL) -> Doodles {
        Doodles(data: data, other: Flavor.otherComputer, defaults: defaults, here: { try await window.ask("doodles", $0) }, there: { body in
            asked += 1
            switch way {
            case .open: break
            case .cut: throw StudioLinkError.disconnected
            case .old: throw StudioLinkError.remote("unsupported_operation")
            case .cutAfter(let n): if n == 0 { throw StudioLinkError.disconnected }; way = .cutAfter(n - 1)
            }
            return try await link.ask("doodles", body)
        })
    }
    let doodles = make(mine)
    await doodles.refresh()
    func find(_ id: UUID) -> Doodles.Entry { doodles.entries.first { $0.report.id == id }! }
    try check(doodles.entries.map(\.report.title) == ["Homepage Photo Review", "Poster Wall", "Old Plan", "Monthly Numbers"] && doodles.away == nil
              && find(wall).computer == Flavor.otherComputer && !find(wall).isHere, "both Macs in one list, newest first, each saying where it is")
    try check(doodles.isNew(find(photo)) && doodles.isNew(find(wall)) && !doodles.isNew(find(pinned)), "never opened: new for its first week")
    try check(doodles.newestCopy(find(pinned)) != nil && doodles.newestCopy(find(wall)) == nil, "a pinned one is fetched ahead of time, others when opened")

    // Pages.
    let photoFile = try await doodles.page(find(photo), find(photo).report.versions[0])
    try check(try String(contentsOf: photoFile, encoding: .utf8).hasSuffix("<!-- Homepage Photo Review 1 -->"), "an earlier version of this Mac's own")
    let latest = find(wall).report.latest!, original = try Data(contentsOf: theirs.appendingPathComponent("Reports/\(wall.uuidString)/2.html"))
    way = .cutAfter(2)
    do { _ = try await doodles.page(find(wall), latest); throw NSError(domain: "a page cut off part way opened", code: 1) } catch is StudioLinkError {}
    try check(doodles.newestCopy(find(wall)) == nil && doodles.progress.isEmpty, "cut off part way: nothing half-saved")
    way = .open; asked = 0
    async let one = doodles.page(find(wall), latest)
    async let two = doodles.page(find(wall), latest)
    let files = try await [one, two]
    try check(try Data(contentsOf: files[0]) == original && files[0] == files[1] && asked == (original.count + 1048575) / 1048576, "a \(original.count / 1_000_000) MB page arrives whole, in pieces, fetched once")
    doodles.sawVersion(latest, of: find(wall))
    try check(!doodles.isNew(find(wall)) && !make(mine).isNew(find(wall)), "opened: the dot goes, and stays gone")

    // The other Mac away, or before this version.
    way = .cut; await doodles.refresh()
    try check(doodles.away == .offline && doodles.entries.count == 4, "away: its last list stays")
    let kept = try await doodles.page(find(wall), latest)
    try check(try Data(contentsOf: kept) == original, "and a saved copy still opens")
    do { try await doodles.change(find(wall), pinned: true); throw NSError(domain: "pinned while away", code: 1) } catch is StudioLinkError {}
    let restarted = make(mine)
    try check(restarted.entries.map(\.report.id) == [wall, pinned], "its list is there after a restart, before anything answers")
    way = .old; await doodles.refresh()
    try check(doodles.away == .outdated && doodles.entries.allSatisfy(\.isHere), "an earlier version there: its doodles are left out")
    way = .open; await doodles.refresh()
    try check(doodles.away == nil && doodles.entries.count == 4, "and back once it's updated")

    // Changes go to the Mac that has it.
    try await doodles.change(find(wall), pinned: true); try await doodles.change(find(photo), pinned: true)
    let theirIndex = ReportIndex(theirs), myIndex = ReportIndex(mine)
    try check(find(wall).report.pinned && find(photo).report.pinned && theirIndex.pinned(wall) && myIndex.pinned(photo), "pinned on the Mac it's on")
    // A pin made somewhere else, like the phone, is announced to this Mac's window.
    let listening = Peer(mine.appendingPathComponent("daemon.sock"), role: "ui")
    _ = try await listening.ask("subscribe", ["after": 0])
    _ = try await window.ask("doodles", ["action": "change", "id": .string(photo.uuidString), "pinned": true])
    try await until("the change is announced") { _ = try await listening.ask("health", [:]); return listening.events.contains("doodles.changed") }
    try check(true, "a change made elsewhere is announced")
    // As large as pages get.
    let big = Data("<title>Big</title>".utf8) + Data(repeating: 65, count: 30_000_000), id = pinned.uuidString, bigFile = theirs.appendingPathComponent("Reports/\(id)/1.html")
    let version = Companion.Report.Version(number: 1, at: Date(timeIntervalSince1970: 1), bytes: big.count)
    try big.write(to: bigFile)
    var updates = 0, slowest = 0.0, sending = true
    let threads = Task { while sending { let asked = Date(); _ = try await link.ask("list", ["summaryOnly": true]); updates += 1; slowest = max(slowest, Date().timeIntervalSince(asked)) } }
    let started = Date(), arrived = try await doodles.page(find(pinned), version), took = Date().timeIntervalSince(started)
    sending = false; try await threads.value
    try check(updates >= 5 && slowest < 0.5, "thread updates keep coming on the same connection while it does (\(updates), the slowest \(Int(slowest * 1000)) ms)")
    try check(try Data(contentsOf: arrived) == big, "a 30 MB page arrives whole (\(String(format: "%.1f", took)) s)")
    let sections = Doodles.sections(doodles.entries, bySpace: true)
    try check(sections.map(\.title) == ["Pinned", "Other Chats"] && sections[0].entries.count == 3, "pinned come first")
    try check(Doodles.matching(doodles.entries, "photo HOME").map(\.report.id) == [photo] && Doodles.matching(doodles.entries, "zebra").isEmpty, "search takes words in any order")
    doodles.open = .init(id: find(wall).id)
    try await doodles.change(find(wall), removed: true)
    try check(doodles.open == nil && !doodles.entries.contains { $0.report.id == wall } && !fm.fileExists(atPath: theirs.appendingPathComponent("Reports/\(wall.uuidString)").path)
              && !fm.fileExists(atPath: mine.appendingPathComponent("OtherMacDoodles/\(wall.uuidString)").path), "removed: its versions go there, and the copies here")
}
struct ReportIndex {
    let data: URL
    init(_ data: URL) { self.data = data }
    func pinned(_ id: UUID) -> Bool {
        guard let raw = try? Data(contentsOf: data.appendingPathComponent("Reports/index.json")), let json = try? JSON.parse(raw) else { return false }
        return json["reports"]?.array?.first { $0["id"]?.string == id.uuidString }?["pinned"]?.string != nil
    }
}

// MARK: Saved copies

@MainActor func copies(_ root: URL) throws {
    let store = DoodleCopies(root: root.appendingPathComponent("copies"), limit: 2500)
    func report(_ pinned: Bool = false, at: Date = Date()) -> Companion.Report {
        .init(id: UUID(), title: "x", name: "x.html", created: at, versions: [.init(number: 1, at: at, bytes: 1000)], pinned: pinned)
    }
    let a = report(true), b = report(), c = report(), d = report(), page = Data(count: 1000)
    store.save([a, b, c, d])
    for r in [a, b, c] {
        _ = store.save(page, for: r.id, r.versions[0])
        usleep(20_000)
        if r.id == b.id { _ = store.open(a.id, a.versions[0]) }
    }
    try check(store.has(a.id, a.versions[0]) && !store.has(b.id, b.versions[0]) && store.has(c.id, c.versions[0]), "past the limit, the one opened longest ago goes; a pinned one stays")
    var again = c; again.versions = [.init(number: 1, at: Date().addingTimeInterval(500), bytes: 1000)]
    store.save([a, again])
    try check(!store.has(c.id, again.versions[0]) && !store.has(c.id, c.versions[0]), "a list that started over doesn't bring back an old page")
}

// MARK: What it looks like

@MainActor func find<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
    (view as? T).map { [$0] } ?? view.subviews.flatMap { find(type, in: $0) }
}

@MainActor func pictures(_ root: URL) async throws {
    let out = root.appendingPathComponent("pictures"); try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    UserDefaults.standard.setVolatileDomain(["companionEnabled": false, "notifyNeeds": false, "notifyFinished": false, "keepMacAwake": false], forName: UserDefaults.argumentDomain)
    let model = AppModel(), chat = model.newChat(); chat.setTitle("Landing page")
    chat.record.items = [DisplayItem(kind: .user, text: "Make the headline shorter and try the third photo wider."), DisplayItem(kind: .assistant, text: "Done. The page has a third version with both.", phase: .final)]
    var here = Library(root)
    let photo = try here.add("Homepage Photo Review", "homepage-photo-review.html", days: 0.09, versions: 3, chat: chat.id, pinned: true)
    let plan = try here.add("Arcade 1.2 Launch Plan", "launch-plan.html", days: 1, pinned: true)
    let arena = try here.add("Tiny Arena", "tiny-arena.html", days: 2, versions: 6)
    let walk = try here.add("Walk Cycle", "walk-cycle.html", days: 10)
    let numbers = try here.add("Monthly Numbers", "monthly-numbers.html", days: 12)
    let banners = try here.add("Fall Banner Options with a much longer name than fits on one line", "fall-banners.html", days: 18, versions: 2)
    try here.save()
    let places = [photo: ("Arcade", "Website"), plan: ("Arcade", "App"), arena: ("Arcade", "App"), walk: ("Arcade", "App"), numbers: ("Arcade", "App"), banners: ("Print Shop", "Fall Season")]
    let away = Set([numbers, banners])
    func reply(_ keep: (UUID) -> Bool, extra: Int = 0) throws -> JSON {
        var rows = here.reports.filter { keep(UUID(uuidString: $0["id"] as! String)!) }.map { row -> [String: Any] in
            let id = UUID(uuidString: row["id"] as! String)!
            var row = row; row["name"] = "page.html"; row["hub"] = places[id]?.0; row["space"] = places[id]?.1; row["pinned"] = row["pinned"] != nil
            if id == photo { row["chatTitle"] = "Landing page" }
            return row
        }
        for n in 0..<extra {
            var row = rows[n % rows.count]; row["id"] = UUID().uuidString; row["title"] = "Doodle \(n)"; row["pinned"] = false; row["space"] = "Space \(n % 12)"; rows.append(row)
        }
        return try JSON.parse(JSONSerialization.data(withJSONObject: ["reports": rows, "paths": [photo.uuidString: root.appendingPathComponent("q.html").path]]))
    }
    var mode = "full"
    let doodles = Doodles(data: root, other: Flavor.otherComputer, defaults: UserDefaults(suiteName: ProcessInfo.processInfo.environment["DOODLE_SUITE"]! + ".pictures")!, here: { _ in
        try reply({ mode != "none" && !away.contains($0) }, extra: mode == "many" ? 200 : 0)
    }, there: { body in
        if body["action"]?.string == "page" {
            let file = root.appendingPathComponent("Reports/\(body["id"]!.string!)/\(body["version"]!.int!).html"), data = try Data(contentsOf: file)
            return ["data": .string(data.dropFirst(body["offset"]!.int!).base64EncodedString()), "size": .number(Double(data.count))]
        }
        if mode == "away" { throw StudioLinkError.disconnected }
        return try reply({ mode != "none" && away.contains($0) })
    })
    doodles.pictures.calm = { true }
    func window(_ size: NSSize, dark: Bool, _ content: some View) -> NSWindow {
        let w = NSWindow(contentRect: NSRect(origin: NSPoint(x: 40, y: 40), size: size), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        w.contentView = NSHostingView(rootView: content.environment(model).environment(\.colorScheme, dark ? .dark : .light).background(Color(nsColor: .windowBackgroundColor)))
        w.orderFrontRegardless()
        return w
    }
    /// The window's own drawing, with the web page's put where it is (macOS draws that elsewhere).
    func capture(_ w: NSWindow, _ name: String, over: NSSize? = nil) async throws {
        let host = w.contentView!; host.layoutSubtreeIfNeeded()
        let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!; host.cacheDisplay(in: host.bounds, to: bitmap)
        let image = NSImage(size: host.bounds.size); image.addRepresentation(bitmap)
        for web in find(WKWebView.self, in: host) where web.window != nil {
            guard let page = try? await web.takeSnapshot(configuration: nil) else { continue }
            let frame = web.convert(web.bounds, to: host), flipped = host.isFlipped ? NSRect(x: frame.minX, y: host.bounds.height - frame.maxY, width: frame.width, height: frame.height) : frame
            let whole = NSImage(size: host.bounds.size)
            whole.lockFocus(); image.draw(at: .zero, from: .zero, operation: .copy, fraction: 1); page.draw(in: flipped)
            // What floats over the page, in its corner.
            if let over { let corner = NSRect(x: flipped.maxX - over.width, y: flipped.minY, width: over.width, height: over.height); image.draw(in: corner, from: corner, operation: .copy, fraction: 1) }
            whole.unlockFocus()
            try NSBitmapImageRep(data: whole.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name + ".png")); return
        }
        try bitmap.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name + ".png"))
    }

    let light = window(NSSize(width: 860, height: 760), dark: false, DoodlesView(doodles: doodles))
    try await until("the pictures are drawn") { doodles.entries.count == 6 && doodles.entries.allSatisfy { doodles.pictures.image($0) != nil } }
    try await Task.sleep(for: .milliseconds(300)); try await capture(light, "page-light")
    try check(true, "six cards, each with its picture")
    let dark = window(NSSize(width: 860, height: 760), dark: true, DoodlesView(doodles: doodles)); try await Task.sleep(for: .milliseconds(400)); try await capture(dark, "page-dark"); dark.contentView = nil; dark.close()
    let narrow = window(NSSize(width: 380, height: 700), dark: false, DoodlesView(doodles: doodles)); try await Task.sleep(for: .milliseconds(400)); try await capture(narrow, "page-narrow"); narrow.contentView = nil; narrow.close()
    let files = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("DoodlePictures").path)
    try check(files.count == 6, "a small file for each, for next time")

    // One open.
    func entry(_ id: UUID) -> Doodles.Entry { doodles.entries.first { $0.report.id == id }! }
    func web() -> WKWebView? { find(WKWebView.self, in: light.contentView!).first }
    func js(_ code: String) async -> Any? { guard let view = web() else { return nil }; return try? await view.evaluateJavaScript(code) }
    func says(_ marker: String) async -> Bool { await js("[...document.childNodes].some(n => n.nodeType == 8 && n.data.includes('\(marker)'))") as? Bool == true }
    doodles.open = .init(id: entry(photo).id)
    try await until("the page opens") { await js("document.title") as? String == "Homepage Photo Review" }
    try await Task.sleep(for: .milliseconds(500)); try await capture(light, "open-light", over: NSSize(width: 74, height: 74))
    try check(!doodles.isNew(entry(photo)), "opening one takes its dot away")
    try check(await says("Review 3"), "it opens at the newest")
    _ = await js("document.querySelector('a').click()"); try await Task.sleep(for: .milliseconds(200))
    let jumped = await js("window.scrollY") as? Double ?? 0
    try check(jumped > 50, "a link inside the page moves it")
    // An agent changes it while it's open: version 4.
    let folder = root.appendingPathComponent("Reports/\(photo.uuidString)"), next = try Data(contentsOf: folder.appendingPathComponent("3.html")) + Data("<!-- four -->".utf8)
    try next.write(to: folder.appendingPathComponent("4.html"))
    let index = here.reports.firstIndex { $0["id"] as? String == photo.uuidString }!
    var versions = here.reports[index]["versions"] as! [[String: Any]]; versions.append(["number": 4, "at": Library.iso.string(from: Date()), "bytes": next.count, "hash": "4"]); here.reports[index]["versions"] = versions
    await doodles.refreshHere()
    try await until("the open page moves to the new version") { await says("four") }
    try await until("and stays where you were reading") { abs((await js("window.scrollY") as? Double ?? 0) - jumped) < 3 }
    try check(true, "a new version takes its place, where you were reading")
    UserDefaults.standard.set(false, forKey: "doodleFloatingChatCollapsed"); defer { UserDefaults.standard.removeObject(forKey: "doodleFloatingChatCollapsed") }
    try await Task.sleep(for: .milliseconds(700)); try await capture(light, "open-chat", over: NSSize(width: 418, height: 578))
    try check(model.selectedID != nil && web() != nil, "its chat opens over the page")
    UserDefaults.standard.set(true, forKey: "doodleFloatingChatCollapsed")
    doodles.open?.version = 2
    try await until("an earlier version opens") { await says("Review 2") }
    try await Task.sleep(for: .milliseconds(300)); try await capture(light, "open-earlier")
    try check(!doodles.isNew(entry(photo)), "looking back doesn't make it new again")
    let named = Doodles.named(folder.appendingPathComponent("4.html"), entry(photo), entry(photo).report.latest!)
    try check(named?.lastPathComponent == "Homepage Photo Review.html" && FileManager.default.contentsEqual(atPath: named!.path, andPath: folder.appendingPathComponent("4.html").path), "shared as one file, by its name")
    try? FileManager.default.removeItem(at: named!.deletingLastPathComponent().deletingLastPathComponent())

    // A game keeps its score while it's open, and nothing outside its own page is readable.
    doodles.open = .init(id: entry(arena).id)
    try await until("the game opens") { await js("document.title") as? String == "Tiny Arena" }
    let score = await js("localStorage.setItem('best', 7); localStorage.getItem('best')") as? String
    try check(score == "7", "a game can keep its score")
    try await Task.sleep(for: .milliseconds(400)); try await capture(light, "open-game")
    _ = await js("location.href = 'file://\(folder.appendingPathComponent("4.html").path)'"); try await Task.sleep(for: .milliseconds(300))
    let title = await js("document.title") as? String
    try check(title == "Tiny Arena", "a page can't go to another file")
    doodles.open = nil; try await Task.sleep(for: .milliseconds(200))
    doodles.open = .init(id: entry(arena).id)
    try await until("the game opens again") { await js("document.title") as? String == "Tiny Arena" }
    let fresh = await js("localStorage.getItem('best')")
    try check(!(fresh is String), "and nothing is kept between openings")
    // Web links go to the browser; a page can't leave on its own.
    var outside: [String] = []; Doodles.openLink = { outside.append($0.absoluteString) }
    doodles.open = .init(id: entry(numbers).id)
    try await until("the page with a link opens") { await js("document.title") as? String == "Monthly Numbers" }
    _ = await js("document.querySelector('a').click()"); try await Task.sleep(for: .milliseconds(300))
    _ = await js("location.href = 'https://example.com/elsewhere'"); try await Task.sleep(for: .milliseconds(300))
    let still = await js("document.title") as? String
    try check(outside == ["https://example.com/orders"] && still == "Monthly Numbers", "a clicked web link opens in the browser, and the page stays")
    // From the other Mac, with it away.
    mode = "away"; await doodles.refresh()
    doodles.open = .init(id: entry(numbers).id)
    try await until("a copy from the other Mac opens") { await js("document.title") as? String == "Monthly Numbers" }
    doodles.open = nil; try await Task.sleep(for: .milliseconds(400)); try await capture(light, "page-away")

    // None, and two hundred.
    mode = "none"; await doodles.refresh(); try await Task.sleep(for: .milliseconds(400)); try await capture(light, "page-none")
    try check(doodles.entries.isEmpty, "none at all")
    mode = "many"
    let start = Date(); await doodles.refresh(); light.contentView!.layoutSubtreeIfNeeded()
    let took = Date().timeIntervalSince(start)
    try await Task.sleep(for: .milliseconds(1500)); try await capture(light, "page-many")
    try check(doodles.entries.count == 206 && took < 0.5, "two hundred lay out in \(Int(took * 1000)) ms")
    light.close()

    // In the window: beside the sidebar, and out of the way when a chat is chosen.
    model.showingHubs = true; model.showingDoodles = true
    try check(model.showingHubs && model.showingDoodles && !Attention.shared.isWatching(chat), "the sidebar stays as it was")
    for (name, set) in [("Agent Browser", { model.showingAgentBrowser = true }), ("Settings", { model.showingSettings = true }), ("Automations", { model.showingAutomations = true }),
                        ("Archived", { model.showingArchive = true }), ("Home", { model.showingHome = true }), ("Hubs", { model.showingHubs = true }), ("a chat", { model.selectedID = chat.id })] as [(String, () -> Void)] {
        model.showingDoodles = true; set()
        try check(!model.showingDoodles, "\(name) takes its place")
    }
    model.showingAgentBrowser = true; model.showingDoodles = true
    try check(!model.showingAgentBrowser && model.selectedID == chat.id, "and it takes theirs, the chat kept underneath")
    let whole = window(NSSize(width: 1240, height: 800), dark: false, ContentView()); try await Task.sleep(for: .milliseconds(1200))
    let bar = whole.toolbar?.items.first { $0.itemIdentifier.rawValue == "chatterbox.doodles" }
    try check(bar?.image != nil && whole.toolbar?.selectedItemIdentifier == bar?.itemIdentifier && whole.title == "Doodles", "its toolbar button is marked")
    NSApp.sendAction(bar!.action!, to: bar!.target, from: bar!); try await Task.sleep(for: .milliseconds(300))
    try check(!model.showingDoodles, "and puts it away")
    whole.close()
}

Task { @MainActor in
    let root = URL(fileURLWithPath: CommandLine.arguments[2])
    precondition(root.path.hasPrefix("/tmp/chatterbox-test-doodles."))
    do {
        switch CommandLine.arguments[1] {
        case "services": try copies(root); try await services(root)
        default: try await pictures(root)
        }
        print("ALL PASS: Mac doodles, \(CommandLine.arguments[1])"); exit(0)
    } catch { print("FAIL: \(error)"); exit(1) }
}
app.run()
