import AppKit
import SwiftUI

// Account Usage (ProxyQuotaView): Gemini's limits show beside the proxy's Claude and Codex
// accounts, from the same numbers as the usage meter. Renders it and saves a picture.
@MainActor func run() throws {
    let now = Date()
    UsageLimits.shared.show(claude: [
        UsageWindow(id: "five_hour", label: "5-hour", utilization: 0.18, resetsAt: now.addingTimeInterval(2 * 3600)),
        UsageWindow(id: "seven_day", label: "Weekly", utilization: 0.42, resetsAt: now.addingTimeInterval(3 * 86_400)),
    ], codex: [
        UsageWindow(id: "seven_day", label: "Weekly", utilization: 0.05, resetsAt: now.addingTimeInterval(5 * 86_400)),
    ], gemini: [
        UsageWindow(id: "5h", label: "5-hour", utilization: 0.25, resetsAt: now.addingTimeInterval(3 * 3600)),
        UsageWindow(id: "weekly", label: "Weekly", utilization: 0.6, resetsAt: now.addingTimeInterval(4 * 86_400)),
    ], claudeAccount: "shelbykleindesign@gmail.com", claudePlan: "Max 20x")
    let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "proxy-quota.png")
    for width in [580.0, 420.0, 800.0] {
        let view = ProxyQuotaView(route: "Claude · Direct (shelbykleindesign@gmail.com)").padding(20).frame(width: width).background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.cgImage, image.height > 200 else { throw NSError(domain: "render", code: 1) }
        let destination = width == 580 ? out : out.deletingPathExtension().appendingPathExtension("\(Int(width)).png")
        let rep = NSBitmapImageRep(cgImage: image)
        try rep.representation(using: .png, properties: [:])!.write(to: destination)
        print("PASS Account Usage renders at \(Int(width))pt (\(image.width)x\(image.height)): \(destination.path)")
    }
}
do { try MainActor.assumeIsolated { try run() } } catch { print("FAIL \(error)"); exit(1) }
