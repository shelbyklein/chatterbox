@testable import ChatterboxTestEngine
import AppKit

// Clicks in the Mac's Agent Browser pane (AgentBrowserNSView) against real headless Chrome.
setvbuf(stdout, nil, _IOLBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
var failures = 0
func check(_ ok: Bool, _ text: String) { print("\(ok ? "PASS" : "FAIL"): \(text)"); if !ok { failures += 1 } }

@MainActor func run() async throws {
    let page = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("mac.html")
    try """
    <!doctype html><meta charset=utf-8><title>none</title><style>body{margin:0;height:2000px}button{position:absolute;left:20px;top:80px;width:120px;height:44px}</style>
    <button id=plain>Plain</button><script>const n={};const hit=k=>{n[k]=(n[k]||0)+1;document.title=Object.entries(n).map(e=>e.join('=')).join(' ')};
    const b=document.getElementById('plain');b.addEventListener('click',()=>hit('plain'));
    let over=false;b.addEventListener('mousemove',()=>over=true);b.addEventListener('mousedown',e=>{hit(over?'pointed':'unpointed')});
    addEventListener('mouseup',()=>hit('up'));addEventListener('mousedown',e=>{const t=e.clientX+','+e.clientY+'/'+innerWidth+'x'+innerHeight+'@'+devicePixelRatio;if(t!=window.last)hit('at:'+t);window.last=t});</script>
    """.write(to: page, atomically: true, encoding: .utf8)
    let client = AgentBrowserClient.shared, size = CGSize(width: 900, height: 600)
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    let view = AgentBrowserNSView(frame: NSRect(origin: .zero, size: size))
    view.client = client; view.viewportSize = size
    window.contentView = view
    client.attach()
    client.updateFitContainerSize(size, backingScale: 2)
    for _ in 0..<50 where !client.isRunning { try await Task.sleep(for: .milliseconds(100)) }
    try await Task.sleep(for: .seconds(1))
    /// An event over the point (x, y) of the page, at the size the pane shows it.
    func mouse(_ type: NSEvent.EventType, _ x: Double, _ y: Double) -> NSEvent {
        view.viewportSize = CGSize(width: client.viewportWidth, height: client.viewportHeight)
        let scale = min(size.width / view.viewportSize.width, size.height / view.viewportSize.height)
        let left = (size.width - view.viewportSize.width * scale) / 2, top = (size.height - view.viewportSize.height * scale) / 2
        return NSEvent.mouseEvent(with: type, location: NSPoint(x: left + x * scale, y: size.height - top - y * scale), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    func title() async throws -> [String: Int] {
        try await Task.sleep(for: .milliseconds(250))
        let (data, _) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(client.activePort)/json/list")!)
        let tabs = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []
        let text = tabs.first { ($0["url"] as? String)?.hasSuffix("mac.html") == true }?["title"] as? String ?? ""
        return Dictionary(text.split(separator: " ").compactMap { p in let kv = p.split(separator: "="); return kv.count == 2 ? (String(kv[0]), Int(kv[1]) ?? 0) : nil }, uniquingKeysWith: { a, _ in a })
    }
    client.navigate(to: page.absoluteString)
    try await Task.sleep(for: .seconds(1))
    print("The pane shows the page at \(client.viewportWidth) x \(client.viewportHeight).")
    check(view.acceptsFirstMouse(for: nil), "the click that brings Chatterbox forward reaches the page")
    view.mouseDown(with: mouse(.leftMouseDown, 80, 102)); view.mouseUp(with: mouse(.leftMouseUp, 80, 102))
    var got = try await title()
    check(got["pointed"] == 1 && got["plain"] == 1, "a first click points at the button, then presses it (\(got))")
    for _ in 0..<9 { view.mouseDown(with: mouse(.leftMouseDown, 80, 102)); view.mouseUp(with: mouse(.leftMouseUp, 80, 102)) }
    got = try await title()
    check(got["plain"] == 10, "every click lands (\(got["plain"] ?? 0) of 10)")
    view.mouseDown(with: mouse(.leftMouseDown, 80, 102)); view.mouseUp(with: mouse(.leftMouseUp, -400, 102))
    got = try await title()
    check(got["up"] == 11, "letting go outside the page still lets go on it (\(got["up"] ?? 0) of 11)")

    // Navigating while Chrome takes the pane's picture (after a resize) used to leave clicks off.
    var landed = 0
    for i in 0..<6 {
        client.updateFitContainerSize(CGSize(width: size.width - Double(10 * (i % 2 + 1)), height: size.height), backingScale: 2)
        try await Task.sleep(for: .milliseconds(200 + 15 * i))
        client.navigate(to: page.absoluteString)
        try await Task.sleep(for: .milliseconds(700))
        view.mouseDown(with: mouse(.leftMouseDown, 80, 102)); view.mouseUp(with: mouse(.leftMouseUp, 80, 102))
        if try await title()["plain"] == 1 { landed += 1 }
    }
    check(landed == 6, "clicks land after a page change right behind a resize (\(landed) of 6)")
    client.detach()
    try await Task.sleep(for: .milliseconds(200))
    print(failures == 0 ? "All Mac browser click checks passed." : "\(failures) Mac browser click checks failed.")
}
Task { @MainActor in
    do { try await run(); exit(failures == 0 ? 0 : 1) } catch { print("FAIL: \(error)"); exit(1) }
}
DispatchQueue.global().asyncAfter(deadline: .now() + 45) { print("FAIL: stopped answering"); exit(1) }
app.run()
