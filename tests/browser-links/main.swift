import Foundation

// What the phone sends when a link opens a tab (MobileAgentBrowserView.follow), against the
// service's own browser bridge and real headless Chrome: the page isn't reloaded to fit the phone,
// so what was typed in it stays.
var failures = 0
setvbuf(stdout, nil, _IOLBF, 0)
func check(_ ok: Bool, _ text: String) { print("\(ok ? "PASS" : "FAIL"): \(text)"); if !ok { failures += 1 } }

@MainActor func run() async throws {
    let folder = URL(fileURLWithPath: CommandLine.arguments[1]), bridge = DaemonBrowserBridge.shared
    func page(_ name: String) throws -> String {
        let file = folder.appendingPathComponent("\(name).html")
        // The title says how often it loaded; a new load starts counting from what the tab remembers.
        try "<!doctype html><meta name=viewport content='width=device-width'><title>x</title><script>const n=1+Number(sessionStorage.n||0);sessionStorage.n=n;document.title='\(name) '+n</script>".write(to: file, atomically: true, encoding: .utf8)
        return file.absoluteString
    }
    func post<T: Encodable>(_ path: String, _ body: T) async throws -> Companion.BrowserStatus? {
        let reply = await bridge.handle(HTTPRequest(method: "POST", path: "/v1/browser/\(path)", query: [:], headers: [:], body: try JSONEncoder().encode(body)))
        check(reply.status == 200, "\(path) answers")
        return try Companion.decoder.decode(Companion.BrowserActionResponse.self, from: reply.body).status
    }
    func act(_ action: Companion.BrowserActionRequest) async throws -> Companion.BrowserStatus? { try await post("action", action) }
    func fit(reload: Bool) async throws { _ = try await post("viewport", Companion.BrowserViewportRequest(width: 390, height: 700, mobile: true, deviceScaleFactor: 2, reloadIfModeChanged: reload)) }
    func status() async throws -> Companion.BrowserStatus {
        try await Task.sleep(for: .seconds(1))
        let reply = await bridge.handle(HTTPRequest(method: "GET", path: "/v1/browser/status", query: [:], headers: [:], body: Data()))
        return try Companion.decoder.decode(Companion.BrowserStatus.self, from: reply.body)
    }
    func title(_ id: String) async throws -> String { try await status().tabs.first { $0.id == id }?.title ?? "" }

    let one = try page("one"), two = try page("two")
    let a = try await act(.init(kind: "newTab", url: one, sessionID: "chat-a", name: "A"))?.selectedTabID ?? ""
    let b = try await act(.init(kind: "newTab", url: two, sessionID: "chat-a", name: "A"))?.selectedTabID ?? ""
    try await fit(reload: true)
    let loads = try await title(a)
    check(loads == "one 1", "the first tab loaded once (\(loads))")

    _ = try await post("detach", [String: String]())
    let now = try await act(.init(kind: "selectTab", tabID: a, url: one))
    try await fit(reload: false)
    check(now?.selectedTabID == a, "the link's tab shows")
    check(try await title(a) == "one 1", "without being loaded again (\(try await title(a)))")
    check(try await status().isMobileViewport == true, "at the phone's size")

    // Away from the app and back.
    _ = try await post("detach", [String: String]())
    check(try await status().selectedTabID == a, "the phone finds the same tab when it's back")
    _ = try await act(.init(kind: "selectTab", tabID: a)); try await fit(reload: false)
    check(try await title(a) == "one 1", "still as it was")

    _ = try page("one")
    _ = try await act(.init(kind: "selectTab", tabID: a))
    check(try await title(a) == "one 1", "a tab named by its link stays, even when its file changed")
    _ = try await act(.init(kind: "selectTab", tabID: a, url: one))
    check(try await title(a) == "one 2", "a report found by its address is loaded again when its file changed (\(try await title(a)))")
    _ = try await act(.init(kind: "selectTab", tabID: a, url: one))
    check(try await title(a) == "one 2", "and only then")
    check(try await status().tabs.contains { $0.id == b }, "the other tab is still there")
    print(failures == 0 ? "All phone browser link checks passed." : "\(failures) phone browser link checks failed.")
}
Task { @MainActor in
    do { try await run(); exit(failures == 0 ? 0 : 1) } catch { print("FAIL: \(error)"); exit(1) }
}
DispatchQueue.global().asyncAfter(deadline: .now() + 60) { print("FAIL: stopped answering"); exit(1) }
RunLoop.main.run()
