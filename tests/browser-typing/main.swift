import Foundation

// Typing on iOS's keyboard goes straight to the page (BrowserPageTyping). First against a pretend
// page: whatever iOS does to its field, the page ends up with the same text. Then what the phone
// sends, through the service, in a real page in headless Chrome.
var failures = 0
setvbuf(stdout, nil, _IOLBF, 0)
func check(_ ok: Bool, _ text: String) { print("\(ok ? "PASS" : "FAIL"): \(text)"); if !ok { failures += 1 } }

@MainActor final class Keyboard {
    var field = "", page: [Character] = [], strokes: [PageStroke] = []
    let typing = BrowserPageTyping(settle: .milliseconds(60))
    init(page text: String = "") {
        page = Array(text)
        typing.clearField = { [unowned self] in field = "" }
        typing.send = { [unowned self] stroke in
            strokes.append(stroke)
            switch stroke {
            case .backspace: if !page.isEmpty { page.removeLast() }
            case .enter: page.append("\n")
            case let .key(_, _, _, text?, _): page.append(contentsOf: text)
            case let .text(text): page.append(contentsOf: text)
            default: break
            }
        }
    }
    func becomes(_ text: String) { field = text; typing.changed(text) }
    func type(_ text: String) { for c in text { becomes(field + String(c)) } }
    func delete() { if field.isEmpty { typing.deleteOnPage() } else { becomes(String(field.dropLast())) } }
    func settled() async throws { try await Task.sleep(for: .milliseconds(140)) }
    var shown: String { String(page) }
}

@MainActor func pretendPage() async throws {
    var k = Keyboard(page: "old ")
    k.type("Hi!")
    check(k.shown == "old Hi!", "each letter is on the page at once (\(k.shown))")
    check(k.strokes == [.key("H", code: "KeyH", vk: 72, text: "H", shift: true), .key("i", code: "KeyI", vk: 73, text: "i", shift: false),
                        .key("!", code: "Digit1", vk: 49, text: "!", shift: true)], "as key presses")
    for _ in 0..<5 { k.delete() }
    check(k.shown == "ol", "Delete goes on into what the page already had (\(k.shown))")
    k.typing.press(.enter); k.type("a")
    check(k.shown == "ol\na" && k.field == "a", "Return starts afresh")

    // Dictation: iOS changes its mind as you talk.
    k = Keyboard()
    k.type("So ")
    for words in ["So eye", "So I scream", "So ice cream", "So ice cream is", "So ice cream is great."] { k.becomes(words) }
    check(k.shown == "So " && k.typing.preview == "ice cream is great.", "words being dictated show on the phone first (\(k.typing.preview ?? "none"))")
    try await k.settled()
    check(k.shown == "So ice cream is great." && k.typing.preview == nil, "then go to the page (\(k.shown))")
    check(!k.strokes.contains(.backspace), "without any of the wrong ones")
    k.becomes("So ice cream is great!"); k.becomes("So ice cream was great! Yes")
    try await k.settled()
    check(k.shown == "So ice cream was great! Yes", "a later correction reaches the page (\(k.shown))")

    // AutoFill: in one piece, and never shown.
    k = Keyboard()
    k.becomes("pa55 w0rd!")
    check(k.typing.preview == nil, "a filled-in password is never shown")
    try await k.settled()
    check(k.strokes == [.text("pa55 w0rd!")], "and goes in one piece")

    // Whatever's waiting goes before the next thing does.
    k = Keyboard()
    k.becomes("user name"); k.typing.press(.key("Tab", code: "Tab", vk: 9, text: nil, shift: false))
    check(k.strokes.first == .text("user name") && k.strokes.count == 2, "Tab right after waits its turn")
    k.becomes("for the old tab"); k.typing.forget(); try await k.settled()
    check(k.strokes.count == 2 && k.field.isEmpty, "another tab never gets words meant for the last one")

    k = Keyboard()
    k.type("hi  "); k.becomes("hi. ")
    try await k.settled()
    check(k.shown == "hi. ", "two spaces make a period (\(k.shown))")
    k.type("👩‍👩‍👧é日")
    check(k.shown == "hi. 👩‍👩‍👧é日", "emoji and accents"); k.delete(); k.delete(); k.delete()
    check(k.shown == "hi. ", "deleted whole")

    k = Keyboard(); k.type("ab")
    k.typing.slideBegan(at: .zero); k.typing.slid(to: CGPoint(x: -20, y: 0)); k.typing.slid(to: CGPoint(x: -30, y: 23)); k.typing.slideEnded()
    check(Array(k.strokes.dropFirst(2)) == [.left, .left, .down, .left] && k.field.isEmpty, "sliding on the space bar moves the page's cursor")

    // Anything at all, in any order.
    var random = SystemRandomNumberGenerator(), wrong = 0
    let bits = ["a", "B", " ", ".", "é", "👍🏽", "word", " two words", "\"", "ß"]
    for _ in 0..<300 {
        let k = Keyboard()
        for _ in 0..<40 {
            let bit = bits.randomElement(using: &random)!
            switch Int.random(in: 0..<10, using: &random) {
            case 0..<5: k.becomes(k.field + bit)
            case 5, 6: if !k.field.isEmpty { k.delete() }
            case 7: k.becomes(String(k.field.prefix(Int.random(in: 0...k.field.count, using: &random))) + bit)
            case 8: var t = Array(k.field); t.insert(contentsOf: bit, at: Int.random(in: 0...t.count, using: &random)); k.becomes(String(t))
            default: k.typing.flush()
            }
        }
        k.typing.flush()
        if k.shown != k.field { wrong += 1 }
    }
    check(wrong == 0, "300 runs of random edits all end up the same on the page (\(wrong) wrong)")
}

@MainActor func realPage() async throws {
    let file = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("typing.html")
    try """
    <!doctype html><html><head><meta name=viewport content="width=device-width"><title>none</title><style>body{margin:0}
    input,textarea{position:absolute;left:20px;width:300px;height:44px}</style></head><body>
    <form onsubmit="n++;show();return false"><input id=one style="top:20px"><input id=two type=password style="top:80px"><button style="position:absolute;top:300px">Go</button></form>
    <textarea id=area style="top:140px;height:90px"></textarea>
    <script>let n=0,keys=0,codes='';const v=i=>document.getElementById(i).value;
    const show=()=>document.title=btoa(unescape(encodeURIComponent(JSON.stringify({one:v('one'),two:v('two'),area:v('area'),sent:''+n,keys:''+keys,codes}))));
    addEventListener('keydown',e=>{keys++;codes=(codes+' '+e.code+(e.shiftKey?'+':'')).split(' ').slice(-4).join(' ').trim();show()});
    addEventListener('input',show);addEventListener('load',show)</script></body></html>
    """.write(to: file, atomically: true, encoding: .utf8)
    let bridge = DaemonBrowserBridge.shared
    func post<T: Encodable>(_ path: String, _ body: T) async throws {
        let reply = await bridge.handle(HTTPRequest(method: "POST", path: "/v1/browser/\(path)", query: [:], headers: [:], body: try JSONEncoder().encode(body)))
        if reply.status != 200 { check(false, "\(path) answered \(reply.status)") }
    }
    func tap(_ y: Double) async throws {
        var action = Companion.BrowserActionRequest(kind: "tap"); action.x = 100; action.y = y
        try await post("action", action); try await Task.sleep(for: .milliseconds(150))
    }
    func shown() async throws -> [String: String] {
        try await Task.sleep(for: .milliseconds(300))
        let reply = await bridge.handle(HTTPRequest(method: "GET", path: "/v1/browser/status", query: [:], headers: [:], body: Data()))
        let status = try Companion.decoder.decode(Companion.BrowserStatus.self, from: reply.body)
        let title = status.tabs.first { $0.id == status.selectedTabID }?.title ?? ""
        return (try? JSONDecoder().decode([String: String].self, from: Data(base64Encoded: title) ?? Data())) ?? ["title": title]
    }
    var strokes: [PageStroke] = []
    let typing = BrowserPageTyping(settle: .milliseconds(20))
    var field = ""
    typing.clearField = { field = "" }
    typing.send = { strokes.append($0) }
    func type(_ text: String) { for c in text { field.append(c); typing.changed(field) } }
    func send() async throws {
        typing.flush()
        for stroke in strokes {
            switch stroke {
            case let .key(key, code, vk, text, shift):
                try await post("action", Companion.BrowserActionRequest(kind: "key", text: text, key: key, code: code, vk: vk, modifiers: shift ? 8 : 0))
            case let .text(text):
                try await post("action", Companion.BrowserActionRequest(kind: "insertText", text: text))
            }
        }
        strokes = []
    }

    try await post("viewport", Companion.BrowserViewportRequest(width: 390, height: 700, mobile: true, deviceScaleFactor: 2))
    try await Task.sleep(for: .milliseconds(400))
    try await post("action", Companion.BrowserActionRequest(kind: "navigate", url: file.absoluteString))
    // On a busy Mac the page takes a while, and a tap before it's drawn lands by the last one's measure.
    for _ in 0..<40 where try await shown()["one"] == nil {}
    try await Task.sleep(for: .milliseconds(900))

    try await tap(42)
    let every = #"The quick Brown fox, 0123456789 `-=[]\;',./ ~!@#$%^&*()_+{}|:"<>?"#
    type(every); try await send()
    var got = try await shown()
    check(got["one"] == every, "every key types its own character, once (\(got["one"] ?? "\(got)"))")
    check(got["keys"] == String(every.count), "and the page sees each key press (\(got["keys"] ?? "none") of \(every.count))")
    for _ in 0..<(every.count - 3) { field.removeLast(); typing.changed(field) }
    try await send(); got = try await shown()
    check(got["one"] == "The", "Delete (\(got["one"] ?? ""))")
    typing.slideBegan(at: .zero); typing.slid(to: CGPoint(x: -18, y: 0)); typing.slideEnded(); type("X"); try await send()
    got = try await shown()
    check(got["one"] == "TXhe", "the cursor moves, and typing goes in there (\(got["one"] ?? ""))")
    typing.deleteOnPage(); typing.press(.key("Tab", code: "Tab", vk: 9, text: nil, shift: false)); field = "pa55 wörd"; typing.changed(field)
    try await send(); got = try await shown()
    check(got["one"] == "The" && got["two"] == "pa55 wörd", "Tab, then a password filled in (\(got["two"] ?? ""))")
    typing.press(.enter); try await send(); got = try await shown()
    check(got["sent"] == "1", "Return sends a form, once (\(got["sent"] ?? "0"))")
    try await tap(180)
    type("one"); typing.press(.enter); type("two é👍"); try await send(); got = try await shown()
    check(got["area"] == "one\ntwo é👍", "Return makes one new line in a bigger box (\(got["area"]?.debugDescription ?? ""))")
    bridge.detach()
    try await Task.sleep(for: .milliseconds(200))
}

Task { @MainActor in
    do { try await pretendPage(); try await realPage() } catch { print("FAIL: \(error)"); failures += 1 }
    print(failures == 0 ? "All browser typing checks passed." : "\(failures) browser typing checks failed.")
    exit(failures == 0 ? 0 : 1)
}
DispatchQueue.global().asyncAfter(deadline: .now() + 60) { print("FAIL: stopped answering"); exit(1) }
RunLoop.main.run()
