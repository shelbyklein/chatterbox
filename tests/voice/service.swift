import AVFoundation
import Foundation

// Voice mode, the service's end (VoiceHelper): installed or not, started when asked, stopped when idle,
// gone by itself, and never told to anyone but the app. A pretend helper stands in for the real one.
var failures = 0
setvbuf(stdout, nil, _IOLBF, 0)
func check(_ ok: Bool, _ text: String) { print("\(ok ? "PASS" : "FAIL"): \(text)"); if !ok { failures += 1 } }

@MainActor func run() async throws {
    let root = URL(fileURLWithPath: CommandLine.arguments[1]), fm = FileManager.default
    let folder = root.appendingPathComponent("Voice"), library = root.appendingPathComponent("voice-lib")
    try fm.createDirectory(at: library, withIntermediateDirectories: true)
    func write(_ url: URL, _ text: String, run: Bool = false) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        if run { try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
    }
    func failure(_ helper: VoiceHelper, _ action: String) async -> String {
        do { _ = try await helper.handle(["action": .string(action)]); return "" } catch { return error.localizedDescription }
    }
    func alive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 }
    func pid() -> Int32 { Int32((try? String(contentsOf: root.appendingPathComponent("pid"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? 0 }
    try write(library.appendingPathComponent("VERSION"), "7\n")

    let helper = VoiceHelper(folder: folder, library: library, idleAfter: 2)
    var status = try await helper.handle(["action": "status"])
    check(status["installed"]?.bool == false && status["running"]?.bool == false, "not installed at first")
    let missing = await failure(helper, "start")
    check(missing.contains("isn't installed"), "starting says so: \(missing)")

    // Installing: the steps show, a failure says why, and trying again works.
    try write(library.appendingPathComponent("install.sh"), "echo 'STEP 2/5 Getting the voice software'; sleep 1; echo 'No room on this Mac.' >&2; exit 1")
    status = try await helper.handle(["action": "install"])
    check(status["installing"]?.string != nil, "installing shows")
    try await Task.sleep(for: .milliseconds(500))
    status = try await helper.handle(["action": "status"])
    check(status["installing"]?.string == "Step 2 of 5: Getting the voice software", "with its step: \(status["installing"]?.string ?? "none")")
    try await Task.sleep(for: .seconds(1))
    status = try await helper.handle(["action": "status"])
    check(status["installing"] == nil && status["problem"]?.string?.contains("No room on this Mac.") == true, "a failure says why: \(status["problem"]?.string ?? "nothing")")
    try write(library.appendingPathComponent("install.sh"), "mkdir -p \"$1\"; echo 7 > \"$1/installed\"")
    _ = try await helper.handle(["action": "install"]); try await Task.sleep(for: .milliseconds(500))
    status = try await helper.handle(["action": "status"])
    check(status["installed"]?.bool == true && status["problem"] == nil, "trying again installs it")

    // Running. The stand-in for its Python: takes the key, says its port, leaves when its input closes.
    let python = folder.appendingPathComponent("env/bin/python")
    try write(python, """
    #!/bin/bash
    echo $$ > "\(root.path)/pid"; env > "\(root.path)/env"; echo "$@" > "\(root.path)/arguments"
    read -r key; echo "$key" >> "\(root.path)/keys"; sleep 0.3; echo '{"port": 4321}'
    cat > /dev/null
    """, run: true)
    async let one = helper.handle(["action": "start"])
    async let two = helper.handle(["action": "start"])
    let (a, b) = try await (one, two)
    let key = a["key"]?.string ?? ""
    check(a["port"]?.int == 4321 && key.count == 64 && a == b, "asked twice at once, it starts once")
    status = try await helper.handle(["action": "status"])
    check(status["running"]?.bool == true && status["key"] == nil && status["port"] == nil, "only starting it tells where it is")
    let started = pid(), environment = try String(contentsOf: root.appendingPathComponent("env"), encoding: .utf8)
    check(["HF_HOME", "NLTK_DATA", "TORCH_HOME"].allSatisfy { environment.contains("\($0)=\(folder.path)/") } && !environment.contains("CHATTERBOX_"), "its files stay in its own folder, and it's given nothing of Chatterbox's")
    let arguments = try String(contentsOf: root.appendingPathComponent("arguments"), encoding: .utf8)
    check(!environment.contains(key) && !arguments.contains(key), "the key isn't where other programs can see it")
    for _ in 0..<3 { try await Task.sleep(for: .seconds(1)); _ = try await helper.handle(["action": "touch"]) }
    check(alive(started), "in use, it stays")
    try await Task.sleep(for: .seconds(3.2))
    status = try await helper.handle(["action": "status"])
    check(status["running"]?.bool == false && !alive(started), "left alone, it stops")
    let again = try await helper.handle(["action": "start"])
    check(again["key"]?.string != key && pid() != started, "the next one has a new key")
    kill(pid(), SIGKILL); try await Task.sleep(for: .milliseconds(300))
    status = try await helper.handle(["action": "status"])
    check(status["running"]?.bool == false, "crashed, it isn't running")
    _ = try await helper.handle(["action": "start"]); check(alive(pid()), "and starts again when asked")

    let last = pid()
    _ = try await helper.handle(["action": "remove"]); try await Task.sleep(for: .milliseconds(400))
    status = try await helper.handle(["action": "status"])
    check(!fm.fileExists(atPath: folder.path) && !alive(last) && status["installed"]?.bool == false, "removing stops it and leaves nothing")

    try write(folder.appendingPathComponent("installed"), "7"); try write(python, "#!/bin/bash\nexit 3\n", run: true)
    let broken = await failure(helper, "start")
    check(broken.contains("couldn't start"), "one that can't start says so: \(broken.prefix(60))")
    try write(folder.appendingPathComponent("installed"), "6")
    status = try await helper.handle(["action": "status"])
    check(status["installed"]?.bool == false, "an older one has to be installed again")
}

/// The voice alone, for the phone, for real.
@MainActor func speaking(_ folder: String, _ library: String) async throws {
    let speaker = VoiceHelper(folder: URL(fileURLWithPath: folder), library: URL(fileURLWithPath: library), speakOnly: true)
    func timed(_ words: String) async throws -> (Double, Double, Int) {
        let t = Date(), sound = try await speaker.speech(words), took = Date().timeIntervalSince(t)
        let file = CommandLine.arguments[1] + "/spoken.m4a"
        try sound.write(to: URL(fileURLWithPath: file))
        return (took, try AVAudioPlayer(data: sound).duration, sound.count)
    }
    let first = try await timed("The page is fixed, and the button is blue.")
    check(first.0 < 10 && first.1 > 1.5 && first.1 < 6, String(format: "from asleep, a sentence takes %.1f s, and lasts %.1f", first.0, first.1))
    let long = try await timed(Array(repeating: "This sentence goes on for a little while, and says what changed.", count: 6).joined(separator: " "))
    check(long.0 < long.1 / 4 && long.2 < Int(long.1 * 9_000), String(format: "%.0f s of speech takes %.1f s to make, and is %d KB", long.1, long.0, long.2 / 1000))
    async let a = timed("One."), b = timed("Two, at the same time.")
    let both = try await (a, b)
    check(both.0.1 > 0.2 && both.1.1 > both.0.1, "two at once both come back")
    _ = try await speaker.handle(["action": "stop"])
    do { let status = try await speaker.handle(["action": "status"]); check(status["running"]?.bool == false, "and it stops") }
}

Task { @MainActor in
    let args = CommandLine.arguments
    if args.count > 3, !args[2].isEmpty {
        do { try await speaking(args[2], args[3]) } catch { check(false, "speaking stopped: \(error)") }
    } else { print("SKIP: the voice helper isn't installed here, so nothing was said for real") }
    do { try await run() } catch { check(false, "stopped: \(error)") }
    print(failures == 0 ? "All voice service checks passed." : "\(failures) voice service checks failed.")
    exit(failures == 0 ? 0 : 1)
}
DispatchQueue.global().asyncAfter(deadline: .now() + 60) { print("FAIL: stopped answering"); exit(1) }
RunLoop.main.run()
