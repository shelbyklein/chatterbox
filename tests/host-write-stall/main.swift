import Foundation

// HostClient never blocks its caller on a host that's slow to read (HostOutbox): a write to
// a host that takes nothing returns at once, the connection is let go once the host has taken
// nothing for CHATTERBOX_HOST_WRITE_STALL, and a host that reads gets every request whole and
// in order. The service once froze for every chat while it sat in a blocking write of a
// 120 MB Gemini prompt to a host that read it slowly.

// What HostClient uses from the rest of the app, stubbed.
struct ClaudeCodeError: Error { let message: String }
enum MacPressure {
    static var current = 0
    static func agentBuildEnvironment(level: Int, cores: Int) -> [String: String] { [:] }
}
@MainActor enum RuntimeHooks {
    static var notes: [String] = []
    static var note: (String) -> Void = { notes.append($0); print("note: \($0)") }
}

func check(_ condition: Bool, _ message: String) {
    if !condition { fputs("FAIL: \(message)\n", stderr); exit(1) }
}

/// A fake host on HostPaths.socket. `reading` false: it accepts and never reads.
final class FakeHost: @unchecked Sendable {
    let listener: Int32
    let lock = NSLock()
    var reading = false
    var received: [JSON] = []

    init() {
        try? FileManager.default.createDirectory(at: HostPaths.directory, withIntermediateDirectories: true)
        unlink(HostPaths.socket.path)
        listener = socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = sockaddr_un(); addr.sun_family = sa_family_t(AF_UNIX)
        let path = HostPaths.socket.path
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            path.utf8CString.withUnsafeBytes { raw.copyMemory(from: UnsafeRawBufferPointer(rebasing: $0.prefix(raw.count))) }
        }
        let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        check(ok == 0 && listen(listener, 8) == 0, "fake host listens")
        Thread { [self] in
            while true {
                let client = accept(listener, nil, nil)
                guard client >= 0 else { return }
                lock.lock(); let read = reading; lock.unlock()
                guard read else { continue }   // Accepted, never read.
                Thread { [self] in
                    var reader = HostFrameReader()
                    var buffer = [UInt8](repeating: 0, count: 65536)
                    while true {
                        let n = Darwin.read(client, &buffer, buffer.count)
                        guard n > 0 else { return }
                        let frames = reader.feed(Data(buffer[0..<n]))
                        // An installed host causes a version check before the outbox starts.
                        // Answer the handshake like the real host, then check every queued frame.
                        for frame in frames {
                            if frame.header["op"]?.string == "hello" {
                                let reply = HostWire.frame(["op": "hello", "current": true])
                                _ = reply.withUnsafeBytes { Darwin.write(client, $0.baseAddress!, $0.count) }
                            } else {
                                lock.lock(); received.append(frame.header); lock.unlock()
                            }
                        }
                    }
                }.start()
            }
        }.start()
    }
}

/// Runs the main queue until `done` or `seconds` pass.
@MainActor func runUntil(_ seconds: TimeInterval, _ done: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if done() { return true }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
    return done()
}

// A write that blocks never comes back: say so instead of hanging the run.
let watchdog = DispatchSemaphore(value: 0)
func guardAgainstBlocking(_ what: String) {
    DispatchQueue.global().async {
        if watchdog.wait(timeout: .now() + 10) == .timedOut { fputs("FAIL: \(what) blocked for 10 s\n", stderr); exit(1) }
    }
}

MainActor.assumeIsolated {
    let host = FakeHost()
    let client = HostClient.shared

    // 1. A host that takes nothing: 6 MB of writes return at once.
    do { try client.connect(launch: false) } catch { check(false, "connect: \(error)") }
    check(client.isConnected, "connected to the fake host")
    guardAgainstBlocking("writing to a host that takes nothing")
    let started = Date()
    let chunk = Data(repeating: UInt8(ascii: "x"), count: 1536 * 1024)
    for _ in 0..<4 { client.write(id: "stuck", chunk) }
    let took = Date().timeIntervalSince(started)
    watchdog.signal()
    check(took < 1, "6 MB of writes to a stuck host took \(took) s")
    print("PASS 6 MB of writes to a host that takes nothing returned in \(String(format: "%.3f", took)) s")

    // 2. Past the stall limit the connection is let go, and the main thread ran throughout.
    var ticks = 0
    let timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in ticks += 1 }
    let limit = HostClient.writeStallLimit
    let released = runUntil(limit + 8) { !client.isConnected }
    timer.invalidate()
    check(released, "the stuck connection wasn't let go within \(limit + 8) s")
    check(RuntimeHooks.notes.contains { $0.contains("letting its connection go") }, "no note about letting the host go")
    check(ticks >= Int(limit * 5), "the main thread stalled while waiting (\(ticks) ticks)")
    print("PASS after \(limit) s taking nothing, the connection is let go; the main thread kept running (\(ticks) ticks)")

    // 3. A host that reads gets every request, whole and in order.
    host.lock.lock(); host.reading = true; host.lock.unlock()
    do { try client.connect(launch: false) } catch { check(false, "reconnect: \(error)") }
    check(client.isConnected, "reconnected")
    let big = String(repeating: "y", count: 3 * 1024 * 1024)
    client.write(id: "a", Data("first".utf8))
    client.write(id: "a", Data(big.utf8))
    client.write(id: "a", Data("third".utf8))
    client.forget(id: "a")
    let all = runUntil(15) { host.lock.lock(); defer { host.lock.unlock() }; return host.received.count >= 4 }
    host.lock.lock(); let got = host.received; host.lock.unlock()
    check(all, "the reading host got \(got.count) of 4 requests")
    check(got.map { $0["op"]?.string ?? "?" } == ["write", "write", "write", "forget"], "order: \(got.map { $0["op"]?.string ?? "?" })")
    check(got[0]["data"]?.string == "first" && got[1]["data"]?.string == big && got[2]["data"]?.string == "third", "contents arrived whole")
    check(client.isConnected, "a host that reads stays connected")
    print("PASS a host that reads gets every request whole and in order")
}
print("PASS a host that stops reading never blocks HostClient's caller")
