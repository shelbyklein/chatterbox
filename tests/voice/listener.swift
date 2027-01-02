import AVFoundation
import Foundation

// Hold-to-talk on the phone: Apple's recognizer, through the phone's own SpeechListener, given recordings
// made with `say` in place of a microphone. It runs the same on a Mac; simulators don't have it.
var failures = 0
setvbuf(stdout, nil, _IOLBF, 0)
func check(_ ok: Bool, _ text: String) { print("\(ok ? "PASS" : "FAIL"): \(text)"); if !ok { failures += 1 } }

@available(macOS 26, *) @MainActor func run() async throws {
    let folder = CommandLine.arguments[1]
    func plain(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0 == " " } }
    func recording(_ text: String, _ name: String) throws -> [AVAudioPCMBuffer] {
        let url = URL(fileURLWithPath: folder + "/\(name).wav"), p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/say"); p.arguments = ["-o", url.path, "--data-format=LEF32@48000", text]
        try p.run(); p.waitUntilExit()
        let file = try AVAudioFile(forReading: url)
        var out: [AVAudioPCMBuffer] = []
        while file.framePosition < file.length {
            let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 2400)!
            try file.read(into: b); out.append(b)
        }
        return out
    }
    func talk(_ sound: [AVAudioPCMBuffer], live: Bool = true) async throws -> (String, Double, Int) {
        let listener = SpeechListener(locale: Locale(identifier: "en_US"))
        var changes = 0
        listener.onWords = { _ in changes += 1 }
        for b in sound { listener.take(b); if live { try await Task.sleep(for: .milliseconds(48)) } }
        let up = Date(), text = try await listener.finish()
        return (text, Date().timeIntervalSince(up), changes)
    }
    let first = try recording("Can you check whether the phone page is working?", "first")
    var (text, took, changes) = try await talk(first, live: false)
    check(plain(text) == "can you check whether the phone page is working", String(format: "all at once, before it's ready: “%@” (%.1f s)", text, took))
    (text, took, changes) = try await talk(first)
    check(plain(text) == "can you check whether the phone page is working" && took < 1.5, String(format: "as it's said: settled %.2f s after letting go", took))
    check(changes > 2, "words show as you talk (\(changes) times)")
    (text, _, _) = try await talk(try recording("Move the button to the left. [[slnc 1600]] And turn it blue.", "pause"))
    check(plain(text) == "move the button to the left and turn it blue", "a pause stays one message: “\(text)”")
    (text, _, _) = try await talk(try recording("Yes.", "yes"))
    check(plain(text).contains("yes"), "one short word: “\(text)”")
    let quiet = AVAudioPCMBuffer(pcmFormat: first[0].format, frameCapacity: 48_000)!; quiet.frameLength = 48_000
    (text, took, _) = try await talk([quiet], live: false)
    check(text.isEmpty && took < 3, "silence is no words")
    let none = SpeechListener(locale: Locale(identifier: "en_US")); let nothing = try await none.finish()
    check(nothing.isEmpty, "nothing at all is no words")
    let stopped = SpeechListener(locale: Locale(identifier: "en_US")); var late = 0
    stopped.onWords = { _ in late += 1 }
    first.forEach(stopped.take); stopped.cancel(); try await Task.sleep(for: .seconds(1.5))
    check(late == 0, "cancelled, it says no more")
    (text, _, _) = try await talk(first, live: false)
    check(plain(text).contains("phone page"), "and the next time works")
}

Task { @MainActor in
    if #available(macOS 26, *), SpeechListener.available {
        do { try await run() } catch { check(false, "stopped: \(error)") }
    } else { print("SKIP: this Mac has no on-device recognizer") }
    print(failures == 0 ? "All listening checks passed." : "\(failures) listening checks failed.")
    exit(failures == 0 ? 0 : 1)
}
DispatchQueue.global().asyncAfter(deadline: .now() + 90) { print("FAIL: stopped answering"); exit(1) }
RunLoop.main.run()
