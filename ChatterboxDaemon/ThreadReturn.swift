import Foundation
import Darwin
import CryptoKit

/// The laptop initiates the connection. The Studio needs neither a login on
/// the laptop nor a forward to its daemon socket. Only a signed Studio window
/// can request the narrow set of operations below.
enum ThreadReturn {
    static func serveStudioApp() -> Int32 {
        let flavor = Flavor.current
        guard Flavor.onStudio else { return 1 }
        let url = flavor.returnSocket
        let lock = open(url.path + ".lock", O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0,
              let listener = UnixSocket.listen(at: url) else { return 1 }
        defer { close(listener); unlink(url.path); close(lock) }
        signal(SIGPIPE, SIG_IGN)
        var client: Int32 = -1
        defer { if client >= 0 { close(client) } }
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            var fds = [pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0),
                       pollfd(fd: listener, events: Int16(POLLIN), revents: 0),
                       pollfd(fd: client, events: Int16(POLLIN), revents: 0)]
            let count = poll(&fds, 3, -1)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return 1 }
            if fds[1].revents != 0 {
                let new = accept(listener, nil, nil)
                guard new >= 0 else { continue }
                var uid: uid_t = 0, gid: gid_t = 0
                if client == -1, getpeereid(new, &uid, &gid) == 0, uid == getuid(),
                   RuntimePeerIdentity.trustedUI(new, root: flavor.dataDirectory) {
                    client = new
                    flavor.threadLinkStatus("Studio app connected", component:"listener")
                } else {
                    flavor.threadLinkStatus(client == -1 ? "Rejected peer" : "Busy", component:"listener")
                    close(new)
                }
            }
            for i in [0,2] where fds[i].revents != 0 {
                let size = read(fds[i].fd, &buffer, buffer.count)
                if i == 0 {
                    // STDIN is the laptop SSH tunnel: EOF means the tunnel itself closed.
                    guard size > 0 else { return 0 }
                    guard client >= 0 else { continue }
                    let ok = buffer.withUnsafeBytes { bytes -> Bool in
                        var offset = 0
                        while offset < size {
                            let n = write(client, bytes.baseAddress!.advanced(by: offset), size - offset)
                            if n < 0 && errno == EINTR { continue }
                            guard n > 0 else { return false }
                            offset += n
                        }
                        return true
                    }
                    if !ok {
                        close(client)
                        client = -1
                        flavor.threadLinkStatus("Studio app disconnected", component: "listener")
                    }
                } else {
                    // Client is the local Studio UI: keep the SSH tunnel open if the UI disconnects.
                    guard size > 0 else {
                        if client >= 0 {
                            close(client)
                            client = -1
                            flavor.threadLinkStatus("Studio app disconnected", component: "listener")
                        }
                        continue
                    }
                    let ok = buffer.withUnsafeBytes { bytes -> Bool in
                        var offset = 0
                        while offset < size {
                            let n = write(STDOUT_FILENO, bytes.baseAddress!.advanced(by: offset), size - offset)
                            if n < 0 && errno == EINTR { continue }
                            guard n > 0 else { return false }
                            offset += n
                        }
                        return true
                    }
                    if !ok { return 0 }
                }
            }
        }
    }

    @MainActor static func start(runtime: ConversationRuntime) {
        Task.detached(priority: .utility) {
            var backoff = 8
            while !Task.isCancelled {
                let started = ContinuousClock.now
                do { try await serveLaptop(runtime) }
                catch { Flavor.current.threadLinkStatus("Connection interrupted", component:"service") }
                if ContinuousClock.now - started > .seconds(5) {
                    backoff = 8
                } else {
                    backoff = min(60, backoff * 2)
                }
                try? await Task.sleep(for: .seconds(backoff))
            }
        }
    }

    private static func serveLaptop(_ runtime: ConversationRuntime) async throws {
        let f = Flavor.current
        let command = """
        test "$(id -un)" = sk-mac-studio &&
        test "$(/usr/sbin/scutil --get LocalHostName)" = Shelbys-Mac-Studio &&
        test "$(/usr/bin/plutil -extract ChatterboxThreadLink raw -o - '/Applications/\(f.appName).app/Contents/Info.plist')" = 1 &&
        exec '/Applications/\(f.appName).app/Contents/MacOS/\(f.daemonName)' --macbook-threads
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        p.arguments = Flavor.studioSSHArguments(command)
        p.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        var fds: [Int32] = [-1,-1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else { throw RuntimeFailure("socketpair") }
        let channel = FileHandle(fileDescriptor: fds[0], closeOnDealloc: true)
        let child = FileHandle(fileDescriptor: fds[1], closeOnDealloc: true)
        var noSignal: Int32 = 1
        setsockopt(fds[0], SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 12, tv_usec: 0)
        setsockopt(fds[0], SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = fcntl(fds[0], F_SETFD, FD_CLOEXEC)
        p.standardOutput = child
        p.standardInput = child
        p.standardError = FileHandle.nullDevice
        try p.run()
        try child.close()
        defer {
            try? channel.close()
            if p.isRunning { p.terminate() }
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        var buffer = Data()
        // Only one request at a time. EOF invalidates the entire channel,
        // including any buffered response, before a new app can connect.
        while let bytes = try await readChunk(channel), !bytes.isEmpty {
            buffer.append(bytes)
            guard buffer.count <= 65536 else { return }
            while let end = buffer.firstIndex(of: 10) {
                let request = try decoder.decode(RuntimeRequest.self, from: buffer.prefix(upTo: end))
                buffer.removeSubrange(...end)
                f.threadLinkStatus("Received " + (["list", "get", "send", "hello", "health", "studio.newChat", "doodles"].contains(request.operation) ? request.operation : "unknown operation"), component:"service")
                let reply: RuntimeReply
                do { reply = RuntimeReply(id: request.id, result: try await respond(request, runtime: runtime)) }
                catch { reply = RuntimeReply(id: request.id, error: "unavailable") }
                var data = try encoder.encode(reply)
                guard data.count <= 16 * 1024 * 1024 else { return }
                data.append(10)
                try channel.write(contentsOf: data)
            }
        }
    }

    private static func readChunk(_ channel: FileHandle) async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                var bytes = [UInt8](repeating:0,count:65536)
                var size = 0
                repeat { size = Darwin.read(channel.fileDescriptor, &bytes, bytes.count) } while size < 0 && errno == EINTR
                continuation.resume(returning: size > 0 ? Data(bytes.prefix(size)) : nil)
            }
        }
    }

    @MainActor static func respond(_ r: RuntimeRequest, runtime: ConversationRuntime) throws -> JSON {
        guard r.version == 1, UUID(uuidString:r.id) != nil else { throw RuntimeFailure("invalid_request") }
        func active() throws -> ChatSession {
            guard let id = r.body["chatID"]?.string.flatMap(UUID.init(uuidString:)),
                  let s = runtime.session(id), s.record.archivedAt == nil else { throw RuntimeFailure("unavailable") }
            return s
        }
        switch r.operation {
        case "hello":
            guard r.body["role"]?.string == "agent" else { throw RuntimeFailure("permission_denied") }
            return ["version":1, "role":"agent", "navigationSummaries":true, "computer":"MacBook",
                    "appVersion":.string(AppVersion.current.text)]
        case "health":
            return ["state": .string(runtime.hostsResumed ? "ready" : "starting")]
        case "list":
            guard r.body["summaryOnly"]?.bool == true else { throw RuntimeFailure("summaries_only") }
            let places = DaemonContext(runtime).threadPlaces()
            return .array(try runtime.sessions.filter { $0.record.archivedAt == nil }.map {
                try project($0, runtime: runtime).adding("place", places[$0.id])
            })
        case "get":
            let limit = r.body["summaryOnly"]?.bool == true ? 0 : min(500, max(40, r.body["limit"]?.int ?? 100))
            return try project(active(), runtime: runtime, limit: limit)
        case "doodles":
            return try ReportLibrary.answer(r.body, model: DaemonContext(runtime), paths: false)
        case "send", "studio.newChat":
            let fingerprint = SHA256.hash(data:try r.body.encoded()).map { String(format:"%02x",$0) }.joined()
            return try runtime.execute(id:r.id, operation:"threadLink." + r.operation, fingerprint:fingerprint) {
                if r.operation == "studio.newChat" {
                    let context = DaemonContext(runtime)
                    let chat = try context.createStudioThread(r.body)
                    return try project(chat, runtime:runtime).adding("place", context.threadPlaces()[chat.id])
                }
                let session = try active()
                guard let text = r.body["text"]?.string?.trimmingCharacters(in:.whitespacesAndNewlines),
                      !text.isEmpty, text.utf8.count <= 16000, !text.hasPrefix("!"),
                      session.ensureHistory(), !session.isRunning, !session.isWaitingOnYou, !session.awaitingHostResume
                else { throw RuntimeFailure("unavailable") }
                session.send(text)
                return ["ok":true]
            }
        default: throw RuntimeFailure("permission_denied")
        }
    }

    @MainActor private static let iso8601 = ISO8601DateFormatter()

    /// Never transmit drafts, settings, tool arguments, or saved provider identifiers.
    @MainActor private static func project(_ s: ChatSession, runtime: ConversationRuntime, limit: Int = 0) throws -> JSON {
        if limit > 0, !s.ensureHistory() { throw RuntimeFailure("history_unavailable") }
        let record = s.record
        let items: [JSON] = (limit == 0 ? [] : Array(record.items.suffix(limit))).filter { $0.kind != .thought && $0.queued != true }.map { item in
            var row: [String:JSON] = ["id": .string(item.id.uuidString), "kind": .string(item.kind.rawValue),
                                     "text": .string(item.text), "phase": .string(item.phase.rawValue)]
            if item.isContextEdit { row["detail"] = .string(ContextEdit.marker + ":") }
            if let date = item.timestamp { row["timestamp"] = .string(iso8601.string(from: date)) }
            return .object(row)
        }
        var info: [String:JSON] = ["id":.string(s.id.uuidString), "title":.string(s.title),
            "activeBackend":.string(record.backend.rawValue), "updatedAt":.string(iso8601.string(from: record.updatedAt)), "items":.array(items)]
        if let agent = record.agentID { info["assistantID"] = .string(agent.uuidString) }
        if let hub = record.hubID { info["hubID"] = .string(hub.uuidString) }
        var result: [String:JSON] = ["record":.object(info),"running":.bool(s.isRunning),
            "revision":.number(Double(runtime.state.revisions[s.id.uuidString] ?? 0))]
        if limit > 0 { result["totalCount"] = .number(Double(s.items.count)) }
        if s.isWaitingOnYou {
            result["pendingItems"] = [["id":.string(s.id.uuidString),"kind":"pending","text":"Waiting for you"]]
        }
        return .object(result)
    }
}

extension JSON {
    /// A thread's row with one more field (its place), leaving the row alone when there's none.
    func adding(_ key: String, _ value: ThreadPlace?) throws -> JSON {
        guard let value, case .object(var row) = self else { return self }
        row[key] = try JSON.value(value)
        return .object(row)
    }
}
