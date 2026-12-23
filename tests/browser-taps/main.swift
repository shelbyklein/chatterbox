import Foundation

// Taps from the phone (POST /v1/browser/action) against real headless Chrome: each has to reach
// the button under the finger, on touch-only controls and on pages Chrome shrinks to fit.
// The page counts what it got in its title, which GET /v1/browser/status lists.
var failures = 0
setvbuf(stdout, nil, _IOLBF, 0)
func check(_ ok: Bool, _ text: String) { print("\(ok ? "PASS" : "FAIL"): \(text)"); if !ok { failures += 1 } }

let page = { (meta: String) in """
<!doctype html><html><head>\(meta)<title>none</title><style>body{margin:0;height:3000px}
button,input{position:absolute;left:20px;width:120px;height:44px}</style></head><body>
<button id=touch style="top:20px">Touch only</button><button id=plain style="top:80px">Plain</button>
<input id=field style="top:140px"><button id=alert style="top:200px">Alert</button>
<button id=far style="top:500px;left:240px">Far</button><button id=slow style="top:260px">Slow</button><button id=ask style="top:320px">Ask</button>
<script>const n={};const hit=k=>{n[k]=(n[k]||0)+1;document.title=Object.entries(n).map(e=>e.join('=')).join(' ')};
const on=(id,e,f)=>document.getElementById(id).addEventListener(e,f);
let down=false;on('touch','touchstart',()=>down=true);on('touch','touchend',()=>{if(down)hit('touch');down=false});
on('plain','click',()=>hit('plain'));on('plain','dblclick',()=>hit('double'));on('plain','contextmenu',()=>hit('right'));
on('far','click',()=>hit('far'));on('field','input',()=>hit('typed'));on('alert','click',()=>{hit('alert');alert(1)});on('ask','click',()=>hit(confirm('Delete?')?'agreed':'cancelled'));
on('slow','click',()=>{hit('slow');const t=Date.now();while(Date.now()-t<1500);});
addEventListener('scroll',()=>{if(scrollY>100&&!n.scrolled)hit('scrolled')});</script></body></html>
""" }

@MainActor func run() async throws {
    let folder = URL(fileURLWithPath: CommandLine.arguments[1])
    let phone = folder.appendingPathComponent("phone.html"), wide = folder.appendingPathComponent("wide.html")
    try page("<meta name=viewport content=\"width=device-width,initial-scale=1\">").write(to: phone, atomically: true, encoding: .utf8)
    try page("").write(to: wide, atomically: true, encoding: .utf8)
    let bridge = DaemonBrowserBridge.shared

    func post<T: Encodable>(_ path: String, _ body: T) async throws -> HTTPResponse {
        await bridge.handle(HTTPRequest(method: "POST", path: "/v1/browser/\(path)", query: [:], headers: [:], body: try JSONEncoder().encode(body)))
    }
    func act(_ kind: String, _ x: Double = 0, _ y: Double = 0, _ edit: (inout Companion.BrowserActionRequest) -> Void = { _ in }) async throws {
        var action = Companion.BrowserActionRequest(kind: kind); action.x = x; action.y = y; edit(&action)
        let reply = try await post("action", action)
        if reply.status != 200 { check(false, "\(kind) answered \(reply.status)") }
    }
    func hits() async throws -> [String: Int] {
        try await Task.sleep(for: .milliseconds(250))
        let reply = await bridge.handle(HTTPRequest(method: "GET", path: "/v1/browser/status", query: [:], headers: [:], body: Data()))
        let status = try Companion.decoder.decode(Companion.BrowserStatus.self, from: reply.body)
        let title = status.tabs.first { $0.id == status.selectedTabID }?.title ?? ""
        return Dictionary(title.split(separator: " ").compactMap { part in
            let pair = part.split(separator: "="); return pair.count == 2 ? (String(pair[0]), Int(pair[1]) ?? 0) : nil
        }, uniquingKeysWith: { a, _ in a })
    }
    func open(_ url: URL, mobile: Bool, settle: Int = 900) async throws {
        _ = try await post("viewport", Companion.BrowserViewportRequest(width: 390, height: 700, mobile: mobile, deviceScaleFactor: 2))
        try await Task.sleep(for: .milliseconds(400))   // a changed mode reloads the page first
        try await act("navigate") { $0.url = url.absoluteString }
        try await Task.sleep(for: .milliseconds(settle))
    }
    func count(_ got: [String: Int], _ key: String, _ want: Int, _ text: String) {
        check(got[key] ?? 0 == want, "\(text) (\(got[key] ?? 0) of \(want))" + (got[key] ?? 0 == want ? "" : ", the page got \(got)"))
    }

    // Mobile site: real touches.
    try await open(phone, mobile: true)
    for _ in 0..<10 { try await act("tap", 80, 42); try await act("tap", 80, 102) }
    var got = try await hits()
    count(got, "touch", 10, "a touch-only button gets every tap")
    count(got, "plain", 10, "an ordinary button gets each tap once")
    count(got, "double", 0, "taps on two buttons in turn are never a double-click")
    try await act("tap", 80, 162); try await Task.sleep(for: .milliseconds(150)); try await act("insertText") { $0.text = "a" }
    try await act("rightClick", 80, 102)
    got = try await hits()
    count(got, "typed", 1, "tapping a field puts typing in it")
    count(got, "right", 1, "right-click still works on a mobile site")

    // The sharp picture taken once a page settles (about 350 ms after it last changed): Chrome
    // misplaces taps made while it's taken, so they wait for it.
    var landed = 0
    let waits = [150, 200, 250, 300, 350, 400, 450, 500]
    for settle in waits {
        try await open(phone, mobile: true, settle: settle)
        try await act("tap", 80, 102)
        got = try await hits()
        if got == ["plain": 1] { landed += 1 }
    }
    check(landed == waits.count, "the first tap lands however soon after the page appears (\(landed) of \(waits.count))")

    // A still page: one sharp picture (two pixels to the point), then nothing more to send. The
    // picture used to bring on the next one, without end, and taps kept running into them.
    try await open(phone, mobile: true, settle: 2500)
    func frame(after: Int) async -> HTTPResponse {
        await bridge.handle(HTTPRequest(method: "GET", path: "/v1/browser/frame", query: ["after": "\(after)"], headers: [:], body: Data()))
    }
    let still = await frame(after: 0), seq = Int(still.headers["X-Frame-Seq"] ?? "") ?? 0
    let wide2x = still.body.count > 24 ? still.body[still.body.startIndex + 16 ..< still.body.startIndex + 20].reduce(0) { $0 << 8 | Int($1) } : 0
    check(still.contentType == "image/png" && wide2x == 780, "a settled page is shown sharp (\(still.contentType), \(wide2x) wide)")
    check(still.headers["X-Viewport-Width"] == "390", "…at its own size (\(still.headers["X-Viewport-Width"] ?? "none"))")
    let next = await frame(after: seq)
    check(next.status == 204, "and a page that isn't changing sends nothing more (\(next.status))")

    // The trackpad's double-tap: a click, then one with clickCount 2.
    try await open(phone, mobile: true)
    try await act("tap", 80, 102) { $0.clickCount = 1 }
    try await Task.sleep(for: .milliseconds(120))
    try await act("tap", 80, 102) { $0.clickCount = 2 }
    got = try await hits()
    count(got, "double", 1, "the trackpad's double-tap double-clicks")

    // Page that isn't made for phones: Chrome lays it out 980 wide and shrinks it to 390.
    try await open(wide, mobile: true)
    let scale = 390.0 / 980
    for _ in 0..<5 {
        try await act("tap", 80 * scale, 42 * scale); try await act("tap", 80 * scale, 102 * scale)
        try await act("tap", 300 * scale, 522 * scale)
    }
    got = try await hits()
    count(got, "touch", 5, "on a shrunk page, taps land on the button under the finger")
    count(got, "plain", 5, "…and on the next one down")
    count(got, "far", 5, "…and across the page")
    try await act("mouseDown", 300 * scale, 522 * scale); try await act("mouseUp", 300 * scale, 522 * scale)
    got = try await hits()
    count(got, "far", 6, "the trackpad's click bar lands there too")
    try await act("scroll", 195, 350) { $0.deltaX = 0; $0.deltaY = 600 }
    try await Task.sleep(for: .milliseconds(400))   // Chrome scrolls smoothly
    got = try await hits()
    count(got, "scrolled", 1, "it still scrolls")

    // Desktop site: a mouse.
    try await open(phone, mobile: false)
    for _ in 0..<10 { try await act("tap", 80, 102); try await act("tap", 300, 522) }
    got = try await hits()
    count(got, "plain", 10, "desktop site: every click lands")
    count(got, "far", 10, "…on both buttons")

    // A page that's busy or showing an alert doesn't hold up the phone's next actions.
    for mobile in [true, false] {
        try await open(phone, mobile: mobile)
        let start = Date()
        try await act("tap", 80, 282); try await act("tap", 80, 102)
        // The page is busy for 1.5 s: the phone gets its answers before that is over.
        check(Date().timeIntervalSince(start) < 1.3, "a busy page doesn't hold the phone (\(mobile ? "mobile" : "desktop"), \(Int(Date().timeIntervalSince(start) * 1000)) ms)")
        try await Task.sleep(for: .milliseconds(1700))
        got = try await hits()
        count(got, "slow", 1, "the busy button got its tap"); count(got, "plain", 1, "and the tap made meanwhile arrives after")
    }
    // Nobody can answer a page's own pop-up from the phone: it's closed (never agreed to), so the
    // page doesn't freeze with every later tap lost.
    try await open(phone, mobile: true)
    let start = Date()
    try await act("tap", 80, 222); try await act("tap", 80, 102)
    check(Date().timeIntervalSince(start) < 2, "a page showing an alert doesn't hold the phone (\(Int(Date().timeIntervalSince(start) * 1000)) ms)")
    got = try await hits()
    count(got, "plain", 1, "the page still takes taps after an alert")
    try await act("tap", 80, 342); try await act("tap", 80, 102)
    got = try await hits()
    count(got, "cancelled", 1, "a page's OK/Cancel question is cancelled, not agreed to")
    count(got, "plain", 2, "…and it still takes taps")
    bridge.detach()
    try await Task.sleep(for: .milliseconds(200))
    print(failures == 0 ? "All browser tap checks passed." : "\(failures) browser tap checks failed.")
}

Task { @MainActor in
    do { try await run(); exit(failures == 0 ? 0 : 1) } catch { print("FAIL: \(error)"); exit(1) }
}
// A page that never answers must fail the test, not hang it.
DispatchQueue.global().asyncAfter(deadline: .now() + 60) { print("FAIL: stopped answering (a frozen page)"); exit(1) }
RunLoop.main.run()
