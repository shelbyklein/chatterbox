import Foundation
import Darwin

// One version number on every device (scripts/test-app-version.sh): how it's read off What's New
// and compared, and how the service hears and tells it: the phone's list request, the Mac app's
// greeting and the other Mac's.

let port = ProcessInfo.processInfo.environment["CHATTERBOX_COMPANION_PORT"]!

func check(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL \(message)"); exit(1) }
    print("PASS \(message)")
}

/// A line-delimited JSON connection to the service's socket, as the Mac app has.
final class SocketClient: @unchecked Sendable {
    let fd: Int32
    var buffer = Data()
    init?(_ path: String) {
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un(); address.sun_family = sa_family_t(AF_UNIX)
        _ = withUnsafeMutablePointer(to: &address.sun_path) { $0.withMemoryRebound(to: CChar.self, capacity: 104) { strncpy($0, path, 103) } }
        let connected = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard fd >= 0, connected == 0 else { return nil }
        var timeout = timeval(tv_sec: 20, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }
    /// The reply's result; nil (and the error printed) when it failed.
    func call(_ operation: String, _ body: [String: Any]) -> Any? {
        let id = UUID().uuidString
        var line = try! JSONSerialization.data(withJSONObject: ["version": 1, "id": id, "operation": operation, "body": body])
        line.append(10)
        guard line.withUnsafeBytes({ write(fd, $0.baseAddress, $0.count) }) == line.count else { return nil }
        var chunk = [UInt8](repeating: 0, count: 1 << 16)
        while true {
            while let newline = buffer.firstIndex(of: 10) {
                let reply = buffer.subdata(in: buffer.startIndex..<newline); buffer.removeSubrange(buffer.startIndex...newline)
                guard let object = try? JSONSerialization.jsonObject(with: reply) as? [String: Any], object["id"] as? String == id else { continue }
                if let error = object["error"] { print("  \(operation) failed: \(error)"); return nil }
                return object["result"] ?? NSNull()
            }
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { return nil }
            buffer.append(contentsOf: chunk.prefix(n))
        }
    }
}

/// GET /v1/chats as a phone on `version` (nil: a build from before versions).
func phoneList(token: String, version: String?) -> [String: Any] {
    var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/chats")!)
    request.setValue(token, forHTTPHeaderField: Companion.tokenHeader)
    if let version { request.setValue(version, forHTTPHeaderField: AppVersion.header) }
    let done = DispatchSemaphore(value: 0)
    var data: Data?
    URLSession.shared.dataTask(with: request) { body, _, _ in data = body; done.signal() }.resume()
    done.wait()
    return data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
}

func logic() {
    let days = [Changelog.Day(id: "2026-12-23", changes: ["d", "c"]), Changelog.Day(id: "2026-12-22", changes: ["b", "a"])]
    let new = AppVersion(days)
    check(new.text == "2026.12.23.2", "the version is the newest day and how many changes it has")
    check(AppVersion(new.text) == new, "it reads back as it's sent")
    for bad in ["", "1.2", "2026.12.23", "2026.12.23.0", "2026.12.23.x", "26.12.23.1", "2026.12.23.1.1", "2026.12.23.-1"] {
        check(AppVersion(bad) == nil, "\"\(bad)\" isn't a version")
    }
    let old = AppVersion("2026.12.22.1")!, ten = AppVersion("2026.12.22.10")!, nine = AppVersion("2026.12.22.9")!
    check(old < new && nine < ten && AppVersion("2026.12.31.9")! < AppVersion("2027.01.01.1")!, "later changes and days are newer, the 10th after the 9th")
    check(AppVersion("0") == .unversioned && AppVersion.unversioned < old && AppVersion.unversioned.text == "0", "a build that doesn't say is older than any")
    check(old.missing(from: days) == ["d", "c", "b"] && new.missing(from: days).isEmpty, "it knows what an older one hasn't got")
    check(AppVersion.unversioned.missing(from: days).isEmpty, "and doesn't guess for one that doesn't say")
    check(AppVersion.current == AppVersion(Changelog.days) && AppVersion.current != .unversioned, "this build has a version")

    func device(_ name: String, _ version: AppVersion?, window: AppVersion? = nil) -> DeviceVersion {
        DeviceVersion(id: name, name: name, icon: "", version: version, window: window)
    }
    func summary(_ devices: [DeviceVersion]) -> String { DeviceVersion.summary(devices).text }
    check(summary([device("Duo", new), device("MacBook", new, window: new)]) == "All on the same version", "all the same")
    check(summary([device("Duo", new), device("MacBook", old)]) == "MacBook needs an update", "one behind")
    check(summary([device("Duo", old), device("MacBook", .unversioned), device("Mac Studio", new)]) == "Duo and MacBook need an update", "two behind, one from before versions")
    check(summary([device("Duo", new), device("Mac Studio", new, window: old)]) == "Reopen Chatterbox on Mac Studio", "installed, with the old window still open")
    check(summary([device("Duo", new), device("MacBook", nil)]) == "Haven’t heard from MacBook yet", "one that hasn't connected isn't called up to date")
    check(device("Mac Studio", old, window: new).state(newest: DeviceVersion.newest([device("Mac Studio", old, window: new)])) == .behind,
          "a service left on the old version shows too")
}

@MainActor func run() async throws {
    logic()
    let runtime = try ConversationRuntime()
    await runtime.resume()
    let server = RuntimeServer(runtime: runtime)
    try server.start()
    let model = DaemonContext(runtime) // the server doesn't keep it
    CompanionServer.shared.model = model
    CompanionServer.shared.start()
    for _ in 0..<100 where !CompanionServer.shared.isRunning { try await Task.sleep(for: .milliseconds(30)) }
    check(CompanionServer.shared.isRunning, "isolated phone server is listening")
    let token = CompanionServer.shared.issueToken(name: "Test Duo")
    let path = RuntimePaths.data.appendingPathComponent("daemon.sock").path
    let mine = AppVersion.current.text
    func phoneVersion() -> String? { CompanionServer.shared.devices.first { $0.name == "Test Duo" }?.version }
    func list(_ version: String?) async -> [String: Any] { await Task.detached { phoneList(token: token, version: version) }.value }

    check(phoneVersion() == nil, "a phone that hasn't connected has no version")
    var reply = await list("2026.12.22.4")
    check(phoneVersion() == "2026.12.22.4", "the Mac hears the phone's version")
    check(reply["version"] as? String == mine && reply["windowVersion"] == nil, "and tells its own; no window is open")
    _ = await list("made up")
    check(phoneVersion() == "0", "nonsense isn't kept as a version")
    _ = await list(mine); _ = await list(nil)
    check(phoneVersion() == "0", "a phone put back on an old build shows as old")

    var window: SocketClient? = await Task.detached { SocketClient(path) }.value
    let hello = await Task.detached { [window] in window?.call("hello", ["role": "ui", "appVersion": "2026.12.22.1"]) as? [String: Any] }.value
    check(hello?["appVersion"] as? String == mine, "the service tells the window its version")
    reply = await list(mine)
    check(reply["windowVersion"] as? String == "2026.12.22.1", "a phone sees the old window right away, past the cached list")
    close(window!.fd); window = nil
    try await Task.sleep(for: .milliseconds(300))
    reply = await list(mine)
    check(reply["windowVersion"] == nil, "and that it was closed")
    let olderWindow = await Task.detached { SocketClient(path) }.value
    _ = await Task.detached { olderWindow?.call("hello", ["role": "ui"]) != nil }.value
    reply = await list(mine)
    check(reply["windowVersion"] as? String == "0", "a window from before versions shows as old")
    let agent = await Task.detached { SocketClient(path) }.value
    _ = await Task.detached { agent?.call("hello", ["role": "agent", "appVersion": "2026.01.01.1"]) != nil }.value
    reply = await list(mine)
    check(reply["windowVersion"] as? String == "0", "a command-line tool isn't a window")

    let other = try ThreadReturn.respond(RuntimeRequest(version: 1, id: UUID().uuidString, operation: "hello", body: ["role": "agent"]), runtime: runtime)
    check(other["appVersion"]?.string == mine && other["computer"]?.string == "MacBook", "the MacBook tells the Studio its version")
    withExtendedLifetime(model) { server.stop() }
    exit(0)
}

Task { @MainActor in
    do { try await run() } catch { print("FAIL \(error)"); exit(1) }
}
RunLoop.main.run()
