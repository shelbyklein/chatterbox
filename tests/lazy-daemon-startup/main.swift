import Foundation
import Darwin

// T1–T5 integration & performance suite for plans/lazy-daemon-startup.md (#73).
// Launches the real build/runtime/chatterboxd binary against an isolated 900-chat (>= 85 MB)
// fixture and verifies:
//   1. Warm startup answers `health` and connector `/.well-known/oauth-authorization-server` < 2.0s.
//   2. Only chats needing history load at startup (0 on a settled warm start; exact set for
//      host-linked / needsSettle / stale chats), and listing loads 0 histories.
//   3. Metadata edits on unloaded chats preserve `items` byte-for-byte; UI & phone reads return
//      full history.
//   4. Quiet restart rewrites 0 chat files.
//   5. Missing, corrupted, and single-file-stale index recovery works cleanly.

struct TestFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

final class SocketRPC {
    private let fd: Int32
    private var buffer = Data()

    init(path: String) throws {
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw TestFailure("socket() failed") }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            Darwin.close(fd); throw TestFailure("socket path too long")
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: bytes.count + 1) { dst in
                for i in 0..<bytes.count { dst[i] = CChar(bitPattern: bytes[i]) }
                dst[bytes.count] = 0
            }
        }
        var timeout = timeval(tv_sec: 15, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let res = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard res == 0 else {
            let err = errno
            Darwin.close(fd)
            throw TestFailure("connect(\(path)) failed: errno \(err)")
        }
    }

    deinit { Darwin.close(fd) }

    @discardableResult
    func call(_ operation: String, body: [String: Any] = [:]) throws -> [String: Any] {
        let reqID = UUID().uuidString
        let payload: [String: Any] = ["version": 1, "id": reqID, "operation": operation, "body": body]
        var data = try JSONSerialization.data(withJSONObject: payload)
        data.append(10)
        try data.withUnsafeBytes { raw in
            var sent = 0
            while sent < data.count {
                let n = Darwin.write(fd, raw.baseAddress!.advanced(by: sent), data.count - sent)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { throw TestFailure("write failed for \(operation)") }
                sent += n
            }
        }
        while true {
            if let nl = buffer.firstIndex(of: 10) {
                let line = buffer.subdata(in: buffer.startIndex..<nl)
                buffer.removeSubrange(buffer.startIndex...nl)
                guard let obj = try JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                if obj["id"] as? String == reqID {
                    if let err = obj["error"] as? String { throw TestFailure("\(operation) error: \(err)") }
                    return obj
                }
                continue
            }
            var chunk = [UInt8](repeating: 0, count: 65536)
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { throw TestFailure("EOF waiting for \(operation)") }
            buffer.append(contentsOf: chunk.prefix(n))
        }
    }
}

func httpRequest(port: UInt16, method: String = "GET", path: String, headers: [String: String] = [:], body: Data? = nil, timeout: TimeInterval = 5) -> (Int, Data)? {
    let url = URL(string: "http://127.0.0.1:\(port)\(path)")!
    var req = URLRequest(url: url, timeoutInterval: timeout)
    req.httpMethod = method
    for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
    if let body {
        req.httpBody = body
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }
    let sem = DispatchSemaphore(value: 0)
    var out: (Int, Data)?
    let task = URLSession.shared.dataTask(with: req) { data, resp, _ in
        if let http = resp as? HTTPURLResponse {
            out = (http.statusCode, data ?? Data())
        }
        sem.signal()
    }
    task.resume()
    _ = sem.wait(timeout: .now() + timeout + 1)
    return out
}

func isoString(_ date: Date) -> String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f.string(from: date)
}

func seedChats(in dataDir: URL, count: Int, targetBytes: Int) throws -> (
    allIDs: [UUID],
    activeIDs: [UUID],
    archivedIDs: [UUID],
    hostLinkedIDs: [UUID],
    pendingIDs: [UUID],
    streamingIDs: [UUID],
    totalBytes: Int
) {
    let fm = FileManager.default
    let convDir = dataDir.appendingPathComponent("Conversations", isDirectory: true)
    try fm.createDirectory(at: convDir, withIntermediateDirectories: true)

    // Enable CompanionServer in runtime preferences so phone/connector APIs run in tests too.
    let prefs: [String: Any] = ["companionEnabled": true, "mobilePushEnabled": false, "easyCLIProxyEnabled": false]
    let prefsData = try PropertyListSerialization.data(fromPropertyList: prefs, format: .binary, options: 0)
    try prefsData.write(to: dataDir.appendingPathComponent("runtime-preferences.plist"), options: .atomic)

    let now = Date()
    // Realistic multi-item transcripts (~144,000 DisplayItems across 900 chats, >= 85 MB)
    // so JSON decode cost matches real Chatterbox history instead of 2 giant strings per file.
    let itemBody = String(repeating: "Verified lazy daemon startup history integrity across multiple transcript rows. ", count: 6)
    let rowsPerChat = 165
    let perChatTarget = max(96_000, (targetBytes / count) + 2_000)

    var allIDs: [UUID] = []
    var activeIDs: [UUID] = []
    var archivedIDs: [UUID] = []
    var hostLinkedIDs: [UUID] = []
    var pendingIDs: [UUID] = []
    var streamingIDs: [UUID] = []
    var totalBytes = 0

    let baseTimestamp = isoString(now.addingTimeInterval(-7200))
    let sharedMiddleRows: [[String: Any]] = (0..<(rowsPerChat - 2)).map { r in
        [
            "id": UUID().uuidString,
            "kind": r % 2 == 0 ? "user" : "assistant",
            "timestamp": baseTimestamp,
            "text": "Row \(r): " + itemBody,
            "phase": "final",
            "steered": false,
            "toolState": "done",
            "planSteps": []
        ]
    }
    _ = perChatTarget

    for i in 0..<count {
        let id = UUID()
        allIDs.append(id)
        let isHostLinked = (i == 0 || i == 1)
        let isPending = (i == 2 || i == 3)
        let isStreaming = (i == 4 || i == 5)
        let isArchived = (i >= 200) // 700 archived, 200 active (mirrors real 699/888 ratio)

        if isHostLinked { hostLinkedIDs.append(id) }
        if isPending { pendingIDs.append(id) }
        if isStreaming { streamingIDs.append(id) }
        if isArchived { archivedIDs.append(id) } else { activeIDs.append(id) }

        let updated = now.addingTimeInterval(-Double(i * 60 + 120))
        let created = updated.addingTimeInterval(-3600)
        var items: [[String: Any]] = [
            [
                "id": UUID().uuidString,
                "kind": "user",
                "timestamp": isoString(created),
                "text": "Seed user message #\(i) unique-\(id.uuidString)",
                "phase": "final",
                "steered": false,
                "toolState": "done",
                "planSteps": []
            ]
        ]
        items.append(contentsOf: sharedMiddleRows)
        items.append([
            "id": UUID().uuidString,
            "kind": "assistant",
            "timestamp": isoString(updated),
            "text": "Seed reply #\(i) marker-\(id.uuidString). " + itemBody,
            "phase": isStreaming ? "streaming" : "final",
            "steered": false,
            "toolState": "done",
            "planSteps": []
        ])
        if isPending {
            items.append([
                "id": UUID().uuidString,
                "kind": "approval",
                "timestamp": isoString(updated.addingTimeInterval(1)),
                "text": "Run shell command for chat #\(i)",
                "approvalState": "pending",
                "phase": "final",
                "steered": false,
                "toolState": "done",
                "planSteps": []
            ])
        }
        if isStreaming {
            items.append([
                "id": UUID().uuidString,
                "kind": "tool",
                "timestamp": isoString(updated.addingTimeInterval(1)),
                "text": "Running long tool in chat #\(i)",
                "toolState": "running",
                "phase": "final",
                "steered": false,
                "planSteps": []
            ])
        }

        var record: [String: Any] = [
            "id": id.uuidString,
            "title": "Seed Chat \(i)",
            "createdAt": isoString(created),
            "updatedAt": isoString(updated),
            "model": "default",
            "effort": "",
            "personality": "friendly",
            "activeBackend": "claude",
            "items": items
        ]
        if isArchived {
            record["archivedAt"] = isoString(updated.addingTimeInterval(10))
        }
        if isHostLinked {
            record["claudeHost"] = [
                "processID": "dead-host-\(i)-\(UUID().uuidString)",
                "offset": 0,
                "running": true
            ]
        }

        let fileURL = convDir.appendingPathComponent("\(id.uuidString).json")
        let encoded = try JSONSerialization.data(withJSONObject: record)
        try encoded.write(to: fileURL, options: .atomic)
        totalBytes += encoded.count
    }

    return (allIDs, activeIDs, archivedIDs, hostLinkedIDs, pendingIDs, streamingIDs, totalBytes)
}

func mtimes(in convDir: URL) throws -> [String: Date] {
    let fm = FileManager.default
    var map: [String: Date] = [:]
    let files = try fm.contentsOfDirectory(at: convDir, includingPropertiesForKeys: [.contentModificationDateKey])
    for f in files where f.pathExtension == "json" {
        let vals = try f.resourceValues(forKeys: [.contentModificationDateKey])
        map[f.lastPathComponent] = vals.contentModificationDate ?? .distantPast
    }
    return map
}

func readItemsCanonical(_ url: URL) throws -> Data {
    let data = try Data(contentsOf: url)
    guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let items = obj["items"] else {
        throw TestFailure("Missing items in \(url.lastPathComponent)")
    }
    return try JSONSerialization.data(withJSONObject: items, options: [.sortedKeys])
}

final class RunningDaemon {
    let process: Process
    let dataDir: URL
    let logFile: URL

    init(binary: String, dataDir: URL, logFile: URL, envOverrides: [String: String] = [:]) throws {
        self.dataDir = dataDir
        self.logFile = logFile
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: binary)
        var env = ProcessInfo.processInfo.environment
        env["CHATTERBOX_DATA_DIR"] = dataDir.path
        for (k, v) in envOverrides { env[k] = v }
        proc.environment = env
        FileManager.default.createFile(atPath: logFile.path, contents: nil)
        let fh = try FileHandle(forWritingTo: logFile)
        proc.standardOutput = fh
        proc.standardError = fh
        try proc.run()
        self.process = proc
    }

    func waitUntilListening(connectorPort: UInt16, timeout: TimeInterval = 30) throws -> (elapsed: TimeInterval, health: [String: Any], rpc: SocketRPC) {
        let start = Date()
        let sockPath = dataDir.appendingPathComponent("daemon.sock").path
        var rpc: SocketRPC?
        var healthResult: [String: Any]?
        var connectorOK = false

        while Date().timeIntervalSince(start) < timeout {
            if !process.isRunning {
                let log = (try? String(contentsOf: logFile, encoding: .utf8)) ?? ""
                throw TestFailure("chatterboxd exited early (status \(process.terminationStatus)):\n\(log)")
            }
            if rpc == nil, FileManager.default.fileExists(atPath: sockPath) {
                if let conn = try? SocketRPC(path: sockPath) {
                    if (try? conn.call("hello", body: ["role": "ui"])) != nil {
                        rpc = conn
                    }
                }
            }
            if let conn = rpc, healthResult == nil {
                if let resp = try? conn.call("health"), let result = resp["result"] as? [String: Any] {
                    healthResult = result
                }
            }
            if !connectorOK {
                if let (status, _) = httpRequest(port: connectorPort, path: "/.well-known/oauth-authorization-server", timeout: 1), status == 200 {
                    connectorOK = true
                }
            }
            if let healthResult, let rpc, connectorOK {
                return (Date().timeIntervalSince(start), healthResult, rpc)
            }
            usleep(25_000)
        }
        throw TestFailure("Timed out waiting for daemon health + connector 200 (rpc=\(rpc != nil), health=\(healthResult != nil), connector=\(connectorOK))")
    }

    func waitForReady(rpc: SocketRPC, timeout: TimeInterval = 30) throws -> [String: Any] {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let resp = try rpc.call("health")
            if let res = resp["result"] as? [String: Any], res["state"] as? String == "ready" {
                return res
            }
            usleep(50_000)
        }
        throw TestFailure("Timed out waiting for health state == ready")
    }

    func stop() {
        if process.isRunning {
            process.terminate()
            let deadline = Date().addingTimeInterval(15)
            while process.isRunning && Date() < deadline { usleep(50_000) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }
}

var failures: [String] = []
func check(_ ok: Bool, _ msg: String) {
    if ok {
        print("PASS: \(msg)")
    } else {
        print("FAIL: \(msg)")
        failures.append(msg)
    }
}

do {
    let env = ProcessInfo.processInfo.environment
    guard let dataPath = env["CHATTERBOX_DATA_DIR"],
          let daemonBin = env["CHATTERBOX_DAEMON_BIN"],
          let compPortStr = env["CHATTERBOX_COMPANION_PORT"], let compPort = UInt16(compPortStr),
          let connPortStr = env["CHATTERBOX_CONNECTOR_PORT"], let connPort = UInt16(connPortStr) else {
        throw TestFailure("Missing required test environment variables")
    }
    let dataDir = URL(fileURLWithPath: dataPath)
    let convDir = dataDir.appendingPathComponent("Conversations", isDirectory: true)
    let indexFile = dataDir.appendingPathComponent("conversation-index.json")

    // Seed 900 chats >= 85 MB
    let seedStart = Date()
    let seeded = try seedChats(in: dataDir, count: 900, targetBytes: 86 * 1024 * 1024)
    let seedMB = Double(seeded.totalBytes) / (1024 * 1024)
    print(String(format: "Seeded %d chats (%.1f MB) in %.2fs", seeded.allIDs.count, seedMB, Date().timeIntervalSince(seedStart)))
    check(seeded.totalBytes >= 85 * 1024 * 1024, String(format: "fixture is >= 85 MB (%.1f MB)", seedMB))

    // Capture original items for sample chats we'll verify byte-for-byte
    let renameChat = seeded.activeIDs[10]
    let archiveChat = seeded.activeIDs[11]
    let modelChat = seeded.activeIDs[12]
    let metaChat = seeded.activeIDs[13]
    let openActiveChat = seeded.activeIDs[14]
    let openArchivedChat = seeded.archivedIDs[0]
    let companionReadChat = seeded.activeIDs[15]
    let sampleIDs = [renameChat, archiveChat, modelChat, metaChat, openActiveChat, openArchivedChat, companionReadChat]
    var originalItems: [UUID: Data] = [:]
    for id in sampleIDs {
        originalItems[id] = try readItemsCanonical(convDir.appendingPathComponent("\(id.uuidString).json"))
    }

    // --- Launch #1: Cold start (builds index + settles the 6 initial host-linked/pending/streaming chats) ---
    let d1 = try RunningDaemon(binary: daemonBin, dataDir: dataDir, logFile: dataDir.appendingPathComponent("daemon-1.log"))
    defer { d1.stop() }
    let l1 = try d1.waitUntilListening(connectorPort: connPort)
    let h1 = try d1.waitForReady(rpc: l1.rpc)
    print(String(format: "Launch #1 (cold): listening+connector200 in %.3fs, health=%@", l1.elapsed, "\(h1)"))
    d1.stop()

    check(FileManager.default.fileExists(atPath: indexFile.path), "conversation-index.json exists outside Conversations/")
    let convJSONs = try FileManager.default.contentsOfDirectory(at: convDir, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
    check(convJSONs.count == 900, "Conversations/ still contains only the 900 chat files (got \(convJSONs.count))")

    // Snapshot mtimes right before quiet warm restart (Criterion 4)
    usleep(1_100_000) // ensure >1s resolution so any rewrite changes mtime cleanly
    let beforeWarmMtimes = try mtimes(in: convDir)

    // --- Launch #2: Warm start with fresh index (Criteria 1, 2, 4) ---
    let d2 = try RunningDaemon(binary: daemonBin, dataDir: dataDir, logFile: dataDir.appendingPathComponent("daemon-2.log"))
    defer { d2.stop() }
    let l2 = try d2.waitUntilListening(connectorPort: connPort)
    let h2 = try d2.waitForReady(rpc: l2.rpc)
    print(String(format: "Launch #2 (warm): listening+connector200 in %.3fs, health=%@", l2.elapsed, "\(h2)"))

    // Criterion 1: < 2.0s warm startup
    check(l2.elapsed < 2.0, String(format: "Criterion 1: warm startup (health + connector 200) < 2.0s (measured %.3fs)", l2.elapsed))

    // Criterion 2: load counter reports 0 decoded & 0 loaded on settled warm start
    let warmDecoded = h2["startupDecodedCount"] as? Int
    let warmLoaded = h2["loadedHistoryCount"] as? Int
    check(warmDecoded == 0, "Criterion 2: warm start decoded 0 chat files (got \(warmDecoded.map(String.init) ?? "missing"))")
    check(warmLoaded == 0, "Criterion 2: warm start loaded 0 histories (got \(warmLoaded.map(String.init) ?? "missing"))")

    // Listing (socket summaryOnly + Companion GET /v1/chats) must load 0 histories
    let listResp = try l2.rpc.call("list", body: ["summaryOnly": true])
    let listArr = listResp["result"] as? [[String: Any]] ?? []
    check(listArr.count == 900, "list(summaryOnly: true) returns all 900 chats (got \(listArr.count))")

    // Pair with CompanionServer and call GET /v1/chats
    let compStatus = try l2.rpc.call("companionStatus")
    let pairCode = (compStatus["result"] as? [String: Any])?["pairingCode"] as? String ?? ""
    let pairBody = try JSONSerialization.data(withJSONObject: ["code": pairCode, "deviceName": "LazyTestPhone"])
    let pairHTTP = httpRequest(port: compPort, method: "POST", path: "/v1/pair", body: pairBody)
    let phoneToken: String? = pairHTTP.flatMap { status, data in
        guard status == 200, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj["token"] as? String
    }
    check(phoneToken != nil, "paired test phone with CompanionServer")
    if let phoneToken {
        let chatsHTTP = httpRequest(port: compPort, path: "/v1/chats", headers: ["X-Chatterbox-Token": phoneToken])
        check(chatsHTTP?.0 == 200, "Companion GET /v1/chats returns 200")
    }
    let afterListHealth = (try l2.rpc.call("health"))["result"] as? [String: Any] ?? [:]
    let afterListLoaded = afterListHealth["loadedHistoryCount"] as? Int
    check(afterListLoaded == 0, "listing chats (UI + phone) loaded 0 histories (got \(afterListLoaded.map(String.init) ?? "missing"))")

    // Stop cleanly with zero mutations and check Criterion 4: 0 chat files rewritten
    d2.stop()
    let afterWarmMtimes = try mtimes(in: convDir)
    let rewrittenCount = beforeWarmMtimes.filter { afterWarmMtimes[$0.key] != $0.value }.count
    check(rewrittenCount == 0, "Criterion 4: quiet warm restart rewrites 0 chat files (rewrote \(rewrittenCount))")

    // --- Launch #3: On-demand history loading + Metadata edits on unloaded chats (Criterion 3) ---
    let d3 = try RunningDaemon(binary: daemonBin, dataDir: dataDir, logFile: dataDir.appendingPathComponent("daemon-3.log"))
    defer { d3.stop() }
    let l3 = try d3.waitUntilListening(connectorPort: connPort)
    _ = try d3.waitForReady(rpc: l3.rpc)

    // Open one active chat via UI `get` -> loads exactly 1 chat and returns full history
    let expectedRows = 165
    let getActive = try l3.rpc.call("get", body: ["chatID": openActiveChat.uuidString])
    let activeRec = ((getActive["result"] as? [String: Any])?["record"] as? [String: Any])
    let activeItems = activeRec?["items"] as? [[String: Any]] ?? []
    check(activeItems.count == expectedRows, "opening active chat returns its full \(expectedRows) items (got \(activeItems.count))")
    let loadedAfter1 = ((try l3.rpc.call("health"))["result"] as? [String: Any])?["loadedHistoryCount"] as? Int
    check(loadedAfter1 == 1, "opening active chat loaded exactly 1 history (got \(loadedAfter1.map(String.init) ?? "missing"))")

    // Open one archived chat via UI `get` -> loads exactly 1 more
    let getArchived = try l3.rpc.call("get", body: ["chatID": openArchivedChat.uuidString])
    let archRec = ((getArchived["result"] as? [String: Any])?["record"] as? [String: Any])
    let archItems = archRec?["items"] as? [[String: Any]] ?? []
    check(archItems.count == expectedRows, "opening archived chat returns its full \(expectedRows) items (got \(archItems.count))")
    let loadedAfter2 = ((try l3.rpc.call("health"))["result"] as? [String: Any])?["loadedHistoryCount"] as? Int
    check(loadedAfter2 == 2, "opening archived chat increased loaded count to 2 (got \(loadedAfter2.map(String.init) ?? "missing"))")

    // Companion GET /v1/chats/<id> (phone + connector read_session) -> loads exactly 1 more and returns full history
    if let phoneToken {
        let detailHTTP = httpRequest(port: compPort, path: "/v1/chats/\(companionReadChat.uuidString)", headers: ["X-Chatterbox-Token": phoneToken])
        var phoneItemsCount = 0
        if let (status, data) = detailHTTP, status == 200,
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let items = obj["items"] as? [[String: Any]] {
            phoneItemsCount = items.count
        }
        check(phoneItemsCount == expectedRows, "Companion GET /v1/chats/<id> returns full \(expectedRows) items (got \(phoneItemsCount))")
        let loadedAfter3 = ((try l3.rpc.call("health"))["result"] as? [String: Any])?["loadedHistoryCount"] as? Int
        check(loadedAfter3 == 3, "phone/connector read_session increased loaded count to 3 (got \(loadedAfter3.map(String.init) ?? "missing"))")
    }

    // Metadata edits on UNLOADED chats (rename, archive, model change, metadata fields)
    _ = try l3.rpc.call("rename", body: ["chatID": renameChat.uuidString, "title": "Renamed Unloaded Chat"])
    _ = try l3.rpc.call("archive", body: ["chatID": archiveChat.uuidString, "archived": true])
    _ = try l3.rpc.call("settings", body: ["chatID": modelChat.uuidString, "model": "opus"])
    _ = try l3.rpc.call("metadata", body: ["chatID": metaChat.uuidString, "fields": ["tags": ["important"]]])

    // T4 hard save guard: if an unloaded chat's file cannot be read on disk, saving MUST refuse
    // and never overwrite the file with empty items.
    let guardChat = seeded.activeIDs[16]
    let guardURL = convDir.appendingPathComponent("\(guardChat.uuidString).json")
    let guardBackup = try Data(contentsOf: guardURL)
    let guardMtime = (try FileManager.default.attributesOfItem(atPath: guardURL.path)[.modificationDate]) as? Date
    let guardSentinel = Data("{unreadable-while-unloaded".utf8)
    try guardSentinel.write(to: guardURL, options: .atomic)
    var guardRefused = false
    do {
        _ = try l3.rpc.call("rename", body: ["chatID": guardChat.uuidString, "title": "Should Refuse Save"])
    } catch {
        guardRefused = true
    }
    let guardAfter = try Data(contentsOf: guardURL)
    check(guardRefused, "T4: save guard returns error when unloaded chat history cannot be read")
    check(guardAfter == guardSentinel, "T4: save guard refused to overwrite unreadable unloaded chat with empty items")

    d3.stop()
    try guardBackup.write(to: guardURL, options: .atomic)
    if let guardMtime {
        try? FileManager.default.setAttributes([.modificationDate: guardMtime], ofItemAtPath: guardURL.path)
    }

    // Verify Criterion 3: byte-for-byte identical `items` on disk AND metadata persisted
    for (label, id) in [("rename", renameChat), ("archive", archiveChat), ("metadata", metaChat)] {
        let afterItems = try readItemsCanonical(convDir.appendingPathComponent("\(id.uuidString).json"))
        check(afterItems == originalItems[id], "Criterion 3: \(label) on unloaded chat preserved items byte-for-byte")
    }
    // Changing model appends a settings-change notice row; all original items must stay intact byte-for-byte.
    do {
        let data = try Data(contentsOf: convDir.appendingPathComponent("\(modelChat.uuidString).json"))
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let items = obj?["items"] as? [[String: Any]] ?? []
        let prefixCanonical = try JSONSerialization.data(withJSONObject: Array(items.prefix(expectedRows)), options: [.sortedKeys])
        check(items.count >= expectedRows && prefixCanonical == originalItems[modelChat],
              "Criterion 3: model change on unloaded chat preserved all \(expectedRows) original items byte-for-byte (count=\(items.count))")
    }
    let renamedJSON = try JSONSerialization.jsonObject(with: Data(contentsOf: convDir.appendingPathComponent("\(renameChat.uuidString).json"))) as? [String: Any]
    check(renamedJSON?["title"] as? String == "Renamed Unloaded Chat", "rename persisted to disk")
    let archivedJSON = try JSONSerialization.jsonObject(with: Data(contentsOf: convDir.appendingPathComponent("\(archiveChat.uuidString).json"))) as? [String: Any]
    check(archivedJSON?["archivedAt"] != nil, "archive persisted to disk")
    let modelJSON = try JSONSerialization.jsonObject(with: Data(contentsOf: convDir.appendingPathComponent("\(modelChat.uuidString).json"))) as? [String: Any]
    check(modelJSON?["model"] as? String == "opus", "model change persisted to disk")

    // --- Launch #4: Single stale file + host-linked/needsSettle exact startup load set (T2 & Criterion 2) ---
    usleep(1_100_000)
    // Touch 1 chat file by appending a character to its title on disk (making its size + mtime stale)
    let staleID = seeded.activeIDs[20]
    let staleURL = convDir.appendingPathComponent("\(staleID.uuidString).json")
    var staleObj = try JSONSerialization.jsonObject(with: Data(contentsOf: staleURL)) as! [String: Any]
    staleObj["title"] = "Externally Edited Chat 20"
    try JSONSerialization.data(withJSONObject: staleObj).write(to: staleURL, options: .atomic)

    // Also add 2 brand-new chats that require startup loading: 1 host-linked, 1 with pending approval (needsSettle)
    let newHostID = UUID()
    let newPendingID = UUID()
    let nowStr = isoString(Date())
    let newHostRec: [String: Any] = [
        "id": newHostID.uuidString, "title": "Fresh Host Linked", "createdAt": nowStr, "updatedAt": nowStr,
        "model": "default", "effort": "", "personality": "friendly", "activeBackend": "claude",
        "claudeHost": ["processID": "dead-host-fresh", "offset": 0, "running": true],
        "items": [["id": UUID().uuidString, "kind": "user", "timestamp": nowStr, "text": "hi", "phase": "final", "steered": false, "toolState": "done", "planSteps": []]]
    ]
    let newPendingRec: [String: Any] = [
        "id": newPendingID.uuidString, "title": "Fresh Needs Settle", "createdAt": nowStr, "updatedAt": nowStr,
        "model": "default", "effort": "", "personality": "friendly", "activeBackend": "claude",
        "items": [["id": UUID().uuidString, "kind": "approval", "timestamp": nowStr, "text": "Approve?", "approvalState": "pending", "phase": "final", "steered": false, "toolState": "done", "planSteps": []]]
    ]
    try JSONSerialization.data(withJSONObject: newHostRec).write(to: convDir.appendingPathComponent("\(newHostID.uuidString).json"), options: .atomic)
    try JSONSerialization.data(withJSONObject: newPendingRec).write(to: convDir.appendingPathComponent("\(newPendingID.uuidString).json"), options: .atomic)

    let d4 = try RunningDaemon(binary: daemonBin, dataDir: dataDir, logFile: dataDir.appendingPathComponent("daemon-4.log"))
    defer { d4.stop() }
    let l4 = try d4.waitUntilListening(connectorPort: connPort)
    let h4 = try d4.waitForReady(rpc: l4.rpc)
    let staleDecoded = h4["startupDecodedCount"] as? Int
    let staleLoaded = h4["loadedHistoryCount"] as? Int
    check(staleDecoded == 3, "T2: changing 1 file + adding 2 files decoded exactly 3 files (got \(staleDecoded.map(String.init) ?? "missing"))")
    check(staleLoaded == 2, "Criterion 2: only the 2 chats needing startup work (host-linked + needsSettle) stayed loaded (got \(staleLoaded.map(String.init) ?? "missing"))")
    d4.stop()

    // --- Launch #5: Corrupt index recovery (T2) ---
    try Data("{ not valid json !!!".utf8).write(to: indexFile, options: .atomic)
    let d5 = try RunningDaemon(binary: daemonBin, dataDir: dataDir, logFile: dataDir.appendingPathComponent("daemon-5.log"))
    defer { d5.stop() }
    let l5 = try d5.waitUntilListening(connectorPort: connPort)
    let h5 = try d5.waitForReady(rpc: l5.rpc)
    check(h5["state"] as? String == "ready", "T2: corrupted conversation-index.json recovers cleanly")
    check((h5["startupDecodedCount"] as? Int) == 902, "T2: corrupted index rebuilt from all 902 files (got \(String(describing: h5["startupDecodedCount"])))")
    d5.stop()

    // --- Launch #6: Deleted index recovery (T2) ---
    try? FileManager.default.removeItem(at: indexFile)
    let d6 = try RunningDaemon(binary: daemonBin, dataDir: dataDir, logFile: dataDir.appendingPathComponent("daemon-6.log"))
    defer { d6.stop() }
    let l6 = try d6.waitUntilListening(connectorPort: connPort)
    let h6 = try d6.waitForReady(rpc: l6.rpc)
    check(h6["state"] as? String == "ready", "T2: deleted conversation-index.json recovers cleanly")
    check(FileManager.default.fileExists(atPath: indexFile.path), "T2: deleted index was recreated")
    d6.stop()

    print("\nSummary: \(failures.isEmpty ? "ALL CHECKS PASSED" : "\(failures.count) FAILED")")
    exit(failures.isEmpty ? 0 : 1)
} catch {
    fputs("FATAL: \(error.localizedDescription)\n", stderr)
    exit(1)
}
