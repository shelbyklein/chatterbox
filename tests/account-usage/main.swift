import AppKit
import SwiftUI
let app = NSApplication.shared
app.setActivationPolicy(.accessory)

// Account Usage (AccountUsageView, Shelby 2026-12-09; EasyCLIProxy removed): one compact block
// per agent — Claude, Codex, Gemini — with its account and a slim bar per limit reading
// "82% left · resets in 2h". Checks the wording and renders it at three widths.
@MainActor func run() throws {
    func check(_ ok: Bool, _ what: String) throws { if !ok { print("FAIL \(what)"); exit(1) }; print("PASS \(what)") }
    let now = Date()
    let five = UsageWindow(id: "five_hour", label: "5-hour", utilization: 0.18, resetsAt: now.addingTimeInterval(2 * 3600 + 60))
    try check(UsageBar.detail(five, now: now) == "82% left · resets in 2h", "left and relative reset (\(UsageBar.detail(five, now: now)))")
    let soon = UsageWindow(id: "x", label: "5-hour", utilization: 1, resetsAt: now.addingTimeInterval(25 * 60))
    try check(UsageBar.detail(soon, now: now) == "0% left · resets in 25m", "minutes under an hour")
    let weekly = UsageWindow(id: "w", label: "Weekly", utilization: 0.42, resetsAt: now.addingTimeInterval(3 * 86_400))
    try check(UsageBar.detail(weekly, now: now).hasPrefix("58% left · resets ") && !UsageBar.detail(weekly, now: now).contains(" in "),
              "a weekday past a day (\(UsageBar.detail(weekly, now: now)))")
    var burning = five
    burning.burn = UsageBurn(perHour: 0.5, runsOutAt: now.addingTimeInterval(3600 + 60), beforeReset: true)
    try check(UsageBar.detail(burning, now: now) == "82% left · runs out in 1h", "warns when it runs out before resetting")

    UsageLimits.shared.show(claude: [five, weekly], codex: [
        UsageWindow(id: "seven_day", label: "Weekly", utilization: 0.05, resetsAt: now.addingTimeInterval(5 * 86_400)),
    ], gemini: [
        UsageWindow(id: "5h", label: "5-hour", utilization: 0.25, resetsAt: now.addingTimeInterval(3 * 3600)),
        UsageWindow(id: "weekly", label: "Weekly", utilization: 0.6, resetsAt: now.addingTimeInterval(4 * 86_400)),
    ], claudeAccount: "you@example.com", claudePlan: "Max 20x")
    let model = AppModel()
    let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "account-usage.png")
    for width in [420.0, 340.0, 640.0] {
        let view = AccountUsageView(compact: width < 500).environment(model).padding(16).frame(width: width)
            .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .dark)
        // In a real window (not ImageRenderer, which draws AppKit-backed buttons as 🚫).
        let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: width, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: view)
        window.contentView = host
        window.setContentSize(host.fittingSize)
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        host.layoutSubtreeIfNeeded()
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        guard rep.pixelsHigh > 200 else { throw NSError(domain: "render", code: 1) }
        let destination = width == 420 ? out : out.deletingPathExtension().appendingPathExtension("\(Int(width)).png")
        try rep.representation(using: .png, properties: [:])!.write(to: destination)
        window.orderOut(nil)
        let image = (width: rep.pixelsWide, height: rep.pixelsHigh)
        print("PASS Account Usage renders at \(Int(width))pt (\(image.width)x\(image.height)): \(destination.path)")
    }
}
do { try MainActor.assumeIsolated { try run() } } catch { print("FAIL \(error)"); exit(1) }
