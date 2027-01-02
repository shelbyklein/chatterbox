import AVFoundation
import Darwin
import Foundation

/// Voice mode's helper (bin/voice-lib/helper.py), which listens and speaks on this Mac. Installed
/// separately, into the data folder's Voice; started when the app first needs it and stopped after ten
/// idle minutes, which gives back its 4 GB of memory. Only the app is ever told where it listens, with
/// the key it takes (a new one each time). When this service goes, its standard input closes and it
/// leaves too.
@MainActor final class VoiceHelper {
    static let shared = VoiceHelper()
    /// The voice alone, for replies read on the phone: about 1 GB, and apart from the window's.
    static let speaker = VoiceHelper(speakOnly: true)

    private var process: Process?
    private var input: Pipe?
    private var port: Int?
    private var key = ""
    private var starting: Task<Void, Error>?
    private var lastUse = Date()
    private var idle: Timer?
    private var installer: Process?
    private var step: String?
    private var problem: String?
    private let idleAfter: TimeInterval
    private let folder: URL
    private let library: URL
    private let speakOnly: Bool

    init(folder: URL = RuntimePaths.data.appendingPathComponent("Voice", isDirectory: true), library: URL? = nil, idleAfter: TimeInterval = 600, speakOnly: Bool = false) {
        self.speakOnly = speakOnly
        self.folder = folder
        self.idleAfter = idleAfter
        self.library = library ?? (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
            .resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/bin/voice-lib", isDirectory: true)
    }

    func handle(_ body: JSON) async throws -> JSON {
        switch body["action"]?.string ?? "status" {
        case "status": break
        case "start": try await start()
        case "touch": lastUse = Date()
        case "stop": stop()
        case "install": install()
        case "remove": try remove()
        default: throw RuntimeFailure("Unknown voice request")
        }
        var reply: [String: JSON] = ["installed": .bool(installed), "running": .bool(port != nil)]
        if let step { reply["installing"] = .string(step) }
        if let problem { reply["problem"] = .string(problem) }
        if body["action"]?.string == "start", let port {
            reply["port"] = .number(Double(port)); reply["key"] = .string(key)
        }
        return .object(reply)
    }

    /// Of the version this Chatterbox uses.
    var installed: Bool {
        func version(_ url: URL) -> String? {
            (try? String(contentsOf: url, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let wanted = version(library.appendingPathComponent("VERSION")) else { return false }
        return version(folder.appendingPathComponent("installed")) == wanted
    }

    private var environment: [String: String] {
        ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory(), "TMPDIR": NSTemporaryDirectory(), "LANG": "en_US.UTF-8",
         "HF_HOME": folder.appendingPathComponent("models").path, "NLTK_DATA": folder.appendingPathComponent("nltk").path,
         "TORCH_HOME": folder.appendingPathComponent("torch").path, "HF_HUB_DISABLE_TELEMETRY": "1", "DO_NOT_TRACK": "1"]
    }

    private func start() async throws {
        lastUse = Date()
        if port != nil { return }
        if let starting { return try await starting.value }
        guard installed else { throw RuntimeFailure("Voice isn't installed yet: Settings → Voice.") }
        guard PressureMonitor.shared?.snapshot?.level != "overloaded" else {
            throw RuntimeFailure("This Mac is overloaded right now. Try voice again in a few minutes.")
        }
        let task = Task { try await launch() }
        starting = task
        defer { starting = nil }
        try await task.value
    }

    private func launch() async throws {
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = folder.appendingPathComponent("env/bin/python")
        process.arguments = ["-I", library.appendingPathComponent("helper.py").path] + (speakOnly ? ["--speak"] : [])
        process.environment = environment
        process.currentDirectoryURL = folder
        process.standardInput = input
        process.standardOutput = output
        // Its own log, started afresh each time. What's said never goes in it.
        let log = folder.appendingPathComponent(speakOnly ? "speaker.log" : "helper.log")
        FileManager.default.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600])
        process.standardError = (try? FileHandle(forWritingTo: log)) ?? .nullDevice
        let key = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        process.terminationHandler = { [weak self] ended in
            Task { @MainActor in self?.ended(ended) }
        }
        do { try process.run() } catch { throw RuntimeFailure("Voice couldn't start: \(error.localizedDescription)") }
        self.process = process
        self.input = input
        self.key = key
        // The helper may already have failed: writing to it must not take the service down.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try? input.fileHandleForWriting.write(contentsOf: Data((key + "\n").utf8))

        let lines = output.fileHandleForReading
        let deadline = Task { try? await Task.sleep(for: .seconds(40)); if !Task.isCancelled { process.terminate() } }
        let first: String? = await Task.detached {
            var data = Data()
            while !data.contains(10) {
                let more = lines.availableData
                if more.isEmpty { return nil }
                data.append(more)
            }
            return String(decoding: data, as: UTF8.self)
        }.value
        deadline.cancel()
        guard self.process === process, let first, let port = (try? JSON.parse(first))?["port"]?.int else {
            if self.process === process { stop() }
            throw RuntimeFailure("Voice couldn't start. Details are in \(log.lastPathComponent), in \(folder.path).")
        }
        self.port = port
        lastUse = Date()
        RuntimeHooks.note("Voice helper started (pid \(process.processIdentifier))")
        idle?.invalidate()
        idle = Timer.scheduledTimer(withTimeInterval: min(30, idleAfter / 4), repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, Date().timeIntervalSince(self.lastUse) > self.idleAfter else { return }
                RuntimeHooks.note("Voice helper stopped: not used for \(Int(self.idleAfter / 60)) minutes")
                self.stop()
            }
        }
    }

    private func ended(_ process: Process) {
        guard self.process === process else { return }
        if port != nil { RuntimeHooks.note("Voice helper ended by itself (\(process.terminationStatus))") }
        forget()
    }

    private func forget() {
        idle?.invalidate(); idle = nil
        process = nil; input = nil; port = nil; key = ""
    }

    func stop() {
        guard let process else { return }
        try? input?.fileHandleForWriting.close()
        forget()
        Task {
            try? await Task.sleep(for: .seconds(3))
            if process.isRunning { process.terminate() }
        }
    }

    /// These words in the Mac's voice, as a small sound file (AAC).
    func speech(_ words: String) async throws -> Data {
        try await start()
        guard let port else { throw RuntimeFailure("Voice stopped.") }
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/say")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.httpBody = Data(words.utf8)
        let (sound, response) = try await Self.session.data(for: request)
        lastUse = Date()
        guard (response as? HTTPURLResponse)?.statusCode == 200, !sound.isEmpty else { throw RuntimeFailure("The voice couldn't say that.") }
        return try await Task.detached(priority: .userInitiated) { try Self.packed(sound) }.value
    }

    private static let session = URLSession(configuration: .ephemeral)

    /// An eighth of the size, for the trip to the phone.
    private nonisolated static func packed(_ sound: Data) throws -> Data {
        let count = sound.count / 2
        guard let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24_000, channels: 1, interleaved: true),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)), let samples = buffer.int16ChannelData?[0] else {
            throw RuntimeFailure("The voice couldn't say that.")
        }
        sound.withUnsafeBytes { UnsafeMutableRawBufferPointer(start: samples, count: count * 2).copyMemory(from: UnsafeRawBufferPointer(rebasing: $0[0..<count * 2])) }
        buffer.frameLength = AVAudioFrameCount(count)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("chatterbox-speech-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        // Closed, and so finished, when it's let go.
        try autoreleasepool {
            let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 24_000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 48_000],
                                       commonFormat: .pcmFormatInt16, interleaved: true)
            try file.write(from: buffer)
        }
        return try Data(contentsOf: url)
    }

    private func install() {
        guard installer == nil, !installed else { return }
        problem = nil
        step = "Starting…"
        let process = Process(), output = Pipe(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [library.appendingPathComponent("install.sh").path, folder.path]
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            let steps = String(decoding: data, as: UTF8.self).split(separator: "\n").filter { $0.hasPrefix("STEP ") }
            guard let last = steps.last else { return }
            // "STEP 2/5 Getting the voice software"
            let parts = last.dropFirst(5).split(separator: " ", maxSplits: 1)
            guard parts.count == 2 else { return }
            let text = "Step \(parts[0].replacingOccurrences(of: "/", with: " of ")): \(parts[1])"
            Task { @MainActor in if self?.installer != nil { self?.step = text } }
        }
        let tail = Tail()
        errors.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { tail.add(data) }
        }
        process.terminationHandler = { [weak self] ended in
            Task { @MainActor in
                guard let self else { return }
                self.installer = nil
                self.step = nil
                if ended.terminationStatus != 0 { self.problem = "Voice didn't install. " + tail.lastLine }
                RuntimeHooks.note("Voice install ended (\(ended.terminationStatus))")
            }
        }
        do { try process.run(); installer = process } catch { step = nil; problem = error.localizedDescription }
    }

    private func remove() throws {
        guard installer == nil else { throw RuntimeFailure("Voice is still installing.") }
        stop()
        if self === Self.shared { Self.speaker.stop() }
        problem = nil
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
    }

    /// The end of what the installer said went wrong.
    private final class Tail: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func add(_ more: Data) { lock.withLock { data = (data + more).suffix(4000) } }
        var lastLine: String {
            lock.withLock { String(decoding: data, as: UTF8.self) }
                .split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
        }
    }
}
