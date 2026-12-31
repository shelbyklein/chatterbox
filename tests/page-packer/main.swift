import AppKit
import WebKit

// A page and what it uses, packed as the phone gets it, then loaded the way the phone does (as
// text, with no folder behind it): everything has to be in there.
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
func check(_ ok: Bool, _ what: String) { guard ok else { print("FAIL: \(what)"); exit(1) }; print("ok: \(what)") }

let work = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
let fm = FileManager.default
func write(_ path: String, _ data: Data) throws {
    let url = work.appendingPathComponent(path)
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
}
func write(_ path: String, _ text: String) throws { try write(path, Data(text.utf8)) }
func picture(_ width: Int, _ height: Int, _ type: NSBitmapImageRep.FileType = .png, alpha: Bool = false, noise: Bool = false) -> Data {
    let map = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: alpha ? 4 : 3, hasAlpha: alpha,
                               isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    if noise, let bytes = map.bitmapData { for i in 0..<(map.bytesPerRow * height) { bytes[i] = UInt8.random(in: 0...255) } }
    return map.representation(using: type, properties: [:])!
}
func pack(_ path: String) -> String { String(decoding: PagePacker.pack(work.appendingPathComponent(path))!, as: UTF8.self) }

@MainActor final class Loader: NSObject, WKNavigationDelegate {
    let view = WKWebView(frame: .init(x: 0, y: 0, width: 400, height: 800))
    var done: CheckedContinuation<Void, Never>?
    func load(_ html: String) async {
        view.navigationDelegate = self
        await withCheckedContinuation { done = $0; view.loadHTMLString(html, baseURL: nil) }
        try? await Task.sleep(for: .milliseconds(500))
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done?.resume(); done = nil }
    func ask(_ script: String) async -> String { "\((try? await view.evaluateJavaScript(script)) ?? "nil")" }
}

@MainActor func run() async throws {
    try write("report/images/chart one.png", picture(40, 20))
    try write("report/images/photo.jpg", picture(3000, 2000, .jpeg, noise: true))
    try write("report/images/clear.png", picture(30, 30, alpha: true))
    try write("report/images/wide@2x.png", picture(80, 10))
    try write("report/images/later-1.png", picture(11, 11))
    try write("report/images/later-2.png", picture(12, 12))
    try write("report/drawing.svg", "<svg xmlns='http://www.w3.org/2000/svg' width='17' height='9'><rect width='17' height='9'/></svg>")
    try write("report/css/theme.css", "@import 'more.css'; @font-face{font-family:Rep;src:url('../fonts/rep.ttf')} #a{color:rgb(1,2,3);background:url(\"../images/clear.png\")}")
    try write("report/css/more.css", "#b{color:rgb(4,5,6)}")
    try write("report/fonts/rep.ttf", try Data(contentsOf: URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Courier New.ttf")))
    try write("report/app.js", "window.fromFile = 7; // </script> in a comment")
    try write("elsewhere/named.png", picture(21, 21))
    try write("elsewhere/secret.js", "window.stolen = 1")
    try write("report/.hidden.png", picture(5, 5))
    let named = work.appendingPathComponent("elsewhere/named.png").path
    let page = """
    <!doctype html>
    <html lang="en"><head><title>Größe</title>
    <link rel="stylesheet" href="css/theme.css"><script src="app.js" defer></script><script src="\(work.path)/elsewhere/secret.js"></script>
    <style>#c{background-image:url(images/clear.png)}</style></head><body>
    <!-- <img src="images/photo.jpg"> -->
    <img id="space" src="images/chart%20one.png"><img id=bare src=images/photo.jpg><img id="set" src="images/chart%20one.png" srcset="images/chart%20one.png 1x, images/wide@2x.png 2x">
    <picture><source srcset="images/clear.png"><img id="pic" src="images/photo.jpg"></picture>
    <img id="svg" src='drawing.svg?v=2'><img id="abs" src="\(named)"><img id="file" src="file://\(named)"><img id="hidden" src=".hidden.png"><img id="gone" src="images/none.png">
    <p id="a">a</p><p id="b">b</p><p id="c" style="background:url('images/clear.png')">c</p>
    <a id="link" href="images/photo.jpg">open</a><pre id="code">&lt;img src="images/photo.jpg"&gt;</pre><div id="late"></div>
    <script>
      const list = [{src: "images/later-1.png", caption: "images/later-1.png"}], names = ["later-2.png"];
      document.getElementById('late').innerHTML = list.map(x => `<img class="l" src="${x.src}"><b id="cap">${x.caption}</b>`).join('');
      const i = new Image(); i.className = 'l'; i.src = './images/' + names[0]; document.getElementById('late').append(i);
    </script></body></html>
    """
    try write("report/index.html", page)
    let packed = pack("report/index.html")
    check(packed.hasPrefix("<!doctype html>"), "the doctype stays first")
    check(packed.contains("<!-- <img src=\"images/photo.jpg\"> -->"), "comments are left alone")
    check(packed.utf8.count < 6_000_000, "a 3000 pixel photo is made phone size (\(packed.utf8.count / 1024) KB)")
    let web = Loader()
    await web.load(packed)
    func width(_ id: String) async -> String { await web.ask("document.getElementById('\(id)').naturalWidth") }
    for (id, wide) in [("space", "40"), ("bare", "1600"), ("set", "40"), ("pic", "30"), ("svg", "17"), ("abs", "21"), ("file", "21")] {
        let got = await width(id); check(got == wide, "picture '\(id)' shows (\(got))")
    }
    for id in ["hidden", "gone"] { let got = await width(id); check(got == "0", "'\(id)' doesn't") }
    let late = await web.ask("[...document.querySelectorAll('.l')].map(x=>x.naturalWidth).join()")
    check(late == "11,12", "pictures a script adds show, their names put together or not (\(late))")
    let caption = await web.ask("document.getElementById('cap').textContent"); check(caption == "images/later-1.png", "the text a script writes stays")
    let colors = await web.ask("getComputedStyle(a).color+getComputedStyle(b).color".replacingOccurrences(of: "(a)", with: "(document.getElementById('a'))").replacingOccurrences(of: "(b)", with: "(document.getElementById('b'))"))
    check(colors == "rgb(1, 2, 3)rgb(4, 5, 6)", "styles, and the ones they import (\(colors))")
    let backs = await web.ask("['a','c'].map(x=>getComputedStyle(document.getElementById(x)).backgroundImage.slice(0,14)).join()")
    check(backs == "url(\"data:imag,url(\"data:imag", "pictures in styles (\(backs))")
    _ = await web.ask("document.fonts.load('12px Rep').then(f=>window.fonts=f.length),1"); try await Task.sleep(for: .milliseconds(300))
    let fonts = await web.ask("window.fonts"); check(fonts == "1", "fonts")
    let scripts = await web.ask("window.fromFile+'/'+window.stolen"); check(scripts == "7/undefined", "its own script runs; one from another folder isn't taken (\(scripts))")
    let title = await web.ask("document.title"); check(title == "Größe", "accents")
    let link = await web.ask("document.getElementById('link').getAttribute('href')"); check(link == "images/photo.jpg", "links stay links")

    // A site: "/" is the web folder. And a page that needs nothing is sent exactly as it is.
    try write("site/public/pages/about.html", "<img src=\"/logo.png\"><img src=\"../logo.png\"><img src=\"https://example.test/a.png\">")
    try write("site/public/logo.png", picture(9, 9))
    let site = pack("site/public/pages/about.html")
    check(site.components(separatedBy: "data:image/png").count == 3 && site.contains("https://example.test/a.png"), "a website's own paths; the web's pictures stay links")
    let plain = "<html><body><h1>Plain</h1><img src=\"data:image/gif;base64,R0lGOD\"><script>let a = '<img src=x>'</script></body></html>"
    try write("plain.html", plain); check(pack("plain.html") == plain, "a page that needs nothing is unchanged")
    // Styles that import each other, and a very long page.
    try write("loop/a.css", "@import 'b.css';i{}"); try write("loop/b.css", "@import 'a.css';b{}"); try write("loop/p.html", "<link rel=stylesheet href=a.css>")
    check(pack("loop/p.html").contains("data:text/css"), "styles that import each other end")
    try write("long.html", "<body>" + String(repeating: "<p class='x' title=\"y\">text 'quoted' > here</p>\n", count: 60_000) + "<img src=\"data:image/png;base64,\(String(repeating: "A", count: 6_000_000))\"><img src=\"site/public/logo.png\"")
    let started = Date(); let long = pack("long.html")
    check(long.utf8.count > 8_000_000 && Date().timeIntervalSince(started) < 5, "a 9 MB page takes \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
    check(PagePacker.pack(work.appendingPathComponent("nothing.html")) == nil, "a page that's gone")
}
Task { @MainActor in do { try await run(); print("PASS: page packer"); exit(0) } catch { print("FAIL: \(error)"); exit(1) } }
app.run()
