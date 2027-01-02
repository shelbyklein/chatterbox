import AppKit
import Foundation

// Voice mode, the window's end: what becomes of spoken words and of a reply that's read aloud, then
// both for real, through the voice helper when it's installed on this Mac (argument 2: its folder). A
// pretend microphone plays a recording and a pretend speaker keeps what it's given: no sound is made.
var failures = 0
setvbuf(stdout, nil, _IOLBF, 0)
func check(_ ok: Bool, _ text: String) { print("\(ok ? "PASS" : "FAIL"): \(text)"); if !ok { failures += 1 } }

@MainActor func words() {
    func event(_ type: String, _ item: String, _ key: String = "x", _ text: String = "") -> JSON {
        ["type": .string(type), "item_id": .string(item), key: .string(text)]
    }
    var h = HeardWords()
    let said = "conversation.item.input_audio_transcription."
    check(!h.take(event("input_audio_buffer.speech_started", "a")) && h.unsettled && h.text.isEmpty, "speech begins")
    _ = h.take(event(said + "delta", "a", "delta", "Move")); _ = h.take(event(said + "delta", "a", "delta", " the buton"))
    check(h.text == "Move the buton", "words show as they're guessed")
    _ = h.take(event(said + "completed", "a", "transcript", "Move the button to the left."))
    _ = h.take(event("input_audio_buffer.speech_started", "b"))
    check(h.text == "Move the button to the left." && h.unsettled, "then as they're settled")
    _ = h.take(event(said + "completed", "b", "transcript", " And turn it blue. "))
    check(h.text == "Move the button to the left. And turn it blue." && !h.unsettled, "a pause joins up (\(h.text))")

    for (spoken, draft, want) in [
        ("!rm -rf everything", "", "rm -rf everything"), (" ! / !clear the list", "", "clear the list"), ("/compact", "  \n", "compact"),
        ("! now", "Do it", "Do it ! now"), ("and this", "Do that", "Do that and this"), ("and this", "Do that\n", "Do that\nand this"),
        ("!", "", ""), ("", "Kept", "Kept"), ("Plain words.", "", "Plain words."),
    ] {
        let got = SpokenText.adding(spoken, to: draft)
        check(got == want, "“\(spoken)” after “\(draft)” is “\(got)”" + (got == want ? "" : ", not “\(want)”"))
    }

    for (line, want) in [
        ("The change is in `ChatDetailView.swift`, and `tests-for.sh` passes.", "The change is in Chat Detail View dot swift, and tests for dot S H passes."),
        ("See [the plan](/Users/me/plans/voice-mode.md) or https://example.com/a?b=c.", "See the plan or a link"),
        ("It's in /Users/me/Vibes/Chatterbox/AGENTS.md now", "It's in AGENTS dot M D now"),
        ("**Done:** the _closed_ Duo is ~3 s faster 🎉", "Done: the closed Duo is about 3 s faster"),
        ("Settings → Voice, or press ⌘K", "Settings, then Voice, or press Command K"),
        ("Run `git status && rm -rf $HOME/x`", "Run some code"), ("`HTMLPreview` and `user_name`", "HTML Preview and user name"),
        ("He's 5'9\" and/or tall, e.g. 1.5 m", "He's 5'9\" and/or tall, e.g. 1.5 m"),
    ] {
        let got = SpokenText.say(line)
        check(got == want, "reads “\(got)”" + (got == want ? "" : ", not “\(want)”"))
    }
    let reply = """
    ## What changed

    It's **fixed**.

    - First thing
    - [x] Second `thing`

    | a | b |
    |---|---|
    | 1 | 2 |

    ```swift
    let secret = "never said"
    ```
    ---
    Done!

    ```actions
    Ship | ship
    ```
    """
    let pieces = SpokenText.pieces(reply)
    check(pieces == ["What changed. It's fixed. First thing. Second thing. There's a table on screen. There's some code on screen. Done!"], "a whole reply: \(pieces)")
    let long = SpokenText.pieces(Array(repeating: "This sentence goes on for a little while.", count: 60).joined(separator: " "))
    check(long.count > 4 && long.allSatisfy { $0.count <= 450 } && long.joined(separator: " ").count == 60 * 42 - 1, "a long one comes in pieces (\(long.count)), with nothing lost")
    let phone = SpokenText.pieces(Array(repeating: "This sentence goes on for a little while.", count: 60).joined(separator: " "), first: 140)
    check(phone[0].count <= 140 && phone[1].count > 300 && phone.joined(separator: " ") == long.joined(separator: " "), "the phone's first piece is short (\(phone[0].count), then \(phone[1].count)), with nothing lost")
    check(SpokenText.pieces("```\ncode\n```\n").count == 1 && SpokenText.pieces("---\n\n***").isEmpty, "nothing to read is nothing")
}

@MainActor final class Recording: VoiceMicrophone {
    var sound = Data(), speed = 1.0
    private var task: Task<Void, Never>?
    func allowed() throws {}
    func start(_ take: @escaping @MainActor (Data, Double) -> Void) throws {
        let sound = sound, speed = speed
        task = Task {
            let began = Date()
            for (i, start) in stride(from: 0, to: sound.count, by: 2400).enumerated() {
                take(sound.subdata(in: start..<min(sound.count, start + 2400)), 0.5)
                try? await Task.sleep(for: .seconds(max(0, Double(i + 1) * 0.05 / speed - Date().timeIntervalSince(began))))
                if Task.isCancelled { return }
            }
        }
    }
    func stop() { task?.cancel() }
    func finished() async { await task?.value }
}
@MainActor final class Ear: VoiceSpeaker {
    var heard = Data(), starts = 0, playing = false
    func start() throws { heard = Data(); starts += 1 }
    func play(_ sound: Data) { heard += sound }
    func stop() {}
}

@MainActor final class Helper {
    let folder: String, library: String
    var process: Process?, port = 0, key = "", starts = 0, delay = 0.0
    init(_ folder: String, _ library: String) { self.folder = folder; self.library = library }
    func answer(_ body: JSON) async throws -> JSON {
        guard body["action"]?.string == "start" else { return [:] }
        if process?.isRunning != true {
            starts += 1
            try await Task.sleep(for: .seconds(delay))
            let p = Process(), input = Pipe(), output = Pipe()
            p.executableURL = URL(fileURLWithPath: folder + "/env/bin/python")
            p.arguments = ["-I", library + "/helper.py"]
            p.environment = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "HF_HOME": folder + "/models", "NLTK_DATA": folder + "/nltk", "TORCH_HOME": folder + "/torch"]
            p.standardInput = input; p.standardOutput = output; p.standardError = FileHandle.nullDevice
            key = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
            try p.run(); process = p
            input.fileHandleForWriting.write(Data((key + "\n").utf8))
            self.input = input
            let first = await Task.detached { output.fileHandleForReading.availableData }.value
            port = try JSON.parse(first)["port"]?.int ?? 0
        }
        return ["port": .number(Double(port)), "key": .string(key)]
    }
    private var input: Pipe?
    func kill() { process?.terminate(); process?.waitUntilExit() }
}

@MainActor func real(_ folder: String, _ library: String, _ fixture: String) async throws {
    func recording(_ text: String, _ name: String) throws -> Data {
        let file = fixture + "/\(name).wav", p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/say"); p.arguments = ["-o", file, "--data-format=LEI16@24000", text]
        try p.run(); p.waitUntilExit()
        let data = try Data(contentsOf: URL(fileURLWithPath: file))
        let start = data.range(of: Data("data".utf8))!.upperBound + 4
        return data.subdata(in: start..<data.count)
    }
    let voice = VoiceMode(), mic = Recording(), ear = Ear(), helper = Helper(folder, library), chat = UUID()
    voice.microphone = mic; voice.speaker = ear; voice.service = { try await helper.answer($0) }
    defer { helper.kill() }
    func plain(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0 == " " } }
    var updates: [(String, Bool)] = []
    func talk(_ sound: Data, speed: Double = 1, release: Double? = nil) async throws -> (String, Double) {
        updates = []; mic.sound = sound; mic.speed = speed
        try voice.begin(chat) { updates.append(($0, $1)) }
        if let release { try await Task.sleep(for: .seconds(release)) } else { await mic.finished() }
        let up = Date()
        try await voice.end()
        return (updates.last?.0 ?? "", Date().timeIntervalSince(up))
    }

    // The very first time: it's still waking up when you start, and even when you've finished.
    helper.delay = 1
    let first = try recording("Can you check whether the phone page is working?", "first")
    var (text, took) = try await talk(first, speed: 4)
    check(plain(text).contains("check whether the phone page is working"), "nothing said while it wakes up is lost: “\(text)” (\(String(format: "%.1f", took)) s)")
    (text, took) = try await talk(first)
    check(plain(text).contains("check whether the phone page is working") && took < 1.2, "words are ready \(String(format: "%.2f", took)) s after letting go")
    check(updates.count > 2 && updates.dropLast().allSatisfy { !$0.1 } && updates.last!.1 && updates.filter(\.1).count == 1, "they show as you talk (\(updates.count) times), and are final once")
    (text, _) = try await talk(try recording("Move the button to the left. [[slnc 1600]] And turn it blue.", "pause"))
    check(plain(text) == "move the button to the left and turn it blue", "a pause in the middle stays one message: “\(text)”")
    (text, _) = try await talk(try recording("Yes", "yes") + Data(count: 9600))
    check(plain(text).contains("yes"), "one short word is heard: “\(text)”")
    do { _ = try await talk(Data(count: 48_000 * 2)); check(false, "silence should say so") } catch { check("\(error.localizedDescription)".contains("catch any words"), "silence says so") }
    check(voice.phase == .idle && voice.holder == nil, "and it's ready again")
    check(helper.starts == 1, "all on one helper")

    // Reading.
    func read(_ text: String, _ id: UUID = UUID(), until: @escaping () -> Bool = { false }) async throws -> Double {
        ear.heard = Data()
        voice.read(id, text)
        let t = Date()
        while voice.reading != nil, !until(), Date().timeIntervalSince(t) < 20 { try await Task.sleep(for: .milliseconds(10)) }
        return Date().timeIntervalSince(t)
    }
    _ = try await read("The **page** is fixed, and the button is blue.")
    check(ear.heard.count > 48_000 && voice.readingProblem == nil, "a reply is read (\(String(format: "%.1f", Double(ear.heard.count) / 48_000)) s of sound)")
    (text, _) = try await talk(ear.heard + Data(count: 9600))
    check(plain(text).contains("button is blue"), "and it's what was written: “\(text)”")
    let long = Array(repeating: "This sentence keeps going so there is plenty to stop.", count: 40).joined(separator: " "), id = UUID()
    _ = try await read(long, id, until: { !ear.heard.isEmpty })
    voice.read(id, long)
    let heard = ear.heard.count
    try await Task.sleep(for: .milliseconds(600))
    check(voice.reading == nil && ear.heard.count == heard, "pressed again, it stops at once")
    let starts = ear.starts
    voice.read(id, long); voice.read(id, long)
    try await Task.sleep(for: .milliseconds(200))
    check(voice.reading == nil && ear.starts == starts, "pressed twice quickly, it never begins")
    _ = try await read("Another one.")
    check(ear.heard.count > 10_000 && ear.heard.count < 48_000 * 4, "the next reply is only itself (\(String(format: "%.1f", Double(ear.heard.count) / 48_000)) s)")
    _ = try await read(long, until: { !ear.heard.isEmpty })
    (text, _) = try await talk(first)
    check(voice.reading == nil && plain(text).contains("phone page"), "talking stops the reading, and is heard: “\(text)”")

    // The helper dies, or is stopped for being idle: the next time starts another.
    helper.kill(); try await Task.sleep(for: .milliseconds(400)); helper.delay = 0
    (text, _) = try await talk(first)
    check(plain(text).contains("phone page") && helper.starts == 2, "it starts again after it has stopped")
    mic.sound = first; try voice.begin(chat) { _, _ in }
    try await Task.sleep(for: .seconds(1)); helper.kill(); try await Task.sleep(for: .milliseconds(200))
    do { try await voice.end(); check(false, "a helper that dies mid-sentence should say so") } catch { check(voice.phase == .idle, "dying mid-sentence says so: \(error.localizedDescription)") }
    voice.service = { _ in throw VoiceMode.Problem("Voice isn't installed yet: Settings → Voice.") }
    do { _ = try await talk(first, speed: 8); check(false, "not installed should say so") } catch { check("\(error.localizedDescription)".contains("installed"), "not installed says so") }
    _ = try await read("Hello.")
    check(voice.readingProblem?.text.contains("installed") == true, "under the reply too")
}

/// What the phone asks for when it reads a reply: paired phones only, and only a few sentences.
@MainActor func phone() async throws {
    UserDefaults.standard.setVolatileDomain(["companionEnabled": false, "mobilePushEnabled": false, "keepMacAwake": false], forName: UserDefaults.argumentDomain)
    let server = CompanionServer.shared, model = AppModel()
    server.model = model
    UserDefaults.standard.setVolatileDomain(["companionEnabled": true, "mobilePushEnabled": false, "keepMacAwake": false], forName: UserDefaults.argumentDomain)
    AppPreferences.defaults.set(true, forKey: "companionEnabled")
    func ask(_ path: String, _ body: some Encodable, _ token: String? = nil) async throws -> HTTPResponse {
        await server.respondAsync(to: HTTPRequest(method: "POST", path: path, query: [:], headers: token.map { [Companion.tokenHeader.lowercased(): $0] } ?? [:], body: try Companion.encoder.encode(body)))
    }
    let paired = try await ask("/v1/pair", Companion.PairRequest(code: server.pairingCode, deviceName: "Voice test"))
    let token = try Companion.decoder.decode(Companion.PairResponse.self, from: paired.body).token
    var said: [String] = []
    RuntimeHooks.speech = { said.append($0); return Data("sound".utf8) }
    let path = "/v1/voice/speech"
    let stranger = try await ask(path, Companion.SpeechRequest(text: "Hello."))
    check(stranger.status == 401 && said.isEmpty, "a phone that isn't paired hears nothing")
    let good = try await ask(path, Companion.SpeechRequest(text: "Hello."), token)
    check(good.status == 200 && good.body == Data("sound".utf8) && said == ["Hello."] && good.contentType == "audio/mp4", "a paired one gets the sound")
    let empty = try await ask(path, Companion.SpeechRequest(text: ""), token), huge = try await ask(path, Companion.SpeechRequest(text: String(repeating: "a", count: 2001)), token)
    check(empty.status == 400 && huge.status == 400 && said.count == 1, "nothing, or too much, is refused")
    RuntimeHooks.speech = { _ in throw RuntimeFailure("Voice isn't installed yet: Settings → Voice.") }
    let none = try await ask(path, Companion.SpeechRequest(text: "Hello."), token)
    check(none.status == 409 && String(decoding: none.body, as: UTF8.self).contains("installed"), "without voice installed, it says so")
}

Task { @MainActor in
    words()
    do { try await phone() } catch { check(false, "the phone's requests stopped: \(error)") }
    let args = CommandLine.arguments
    if args.count > 3, FileManager.default.fileExists(atPath: args[2] + "/installed") {
        do { try await real(args[2], args[3], args[1]) } catch { check(false, "stopped: \(error)") }
    } else {
        print("SKIP: the voice helper isn't installed here, so nothing was heard or read for real")
    }
    print(failures == 0 ? "All voice checks passed." : "\(failures) voice checks failed.")
    exit(failures == 0 ? 0 : 1)
}
DispatchQueue.global().asyncAfter(deadline: .now() + 150) { print("FAIL: stopped answering"); exit(1) }
RunLoop.main.run()
