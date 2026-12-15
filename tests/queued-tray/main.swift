import AppKit
import SwiftUI

// The Mac's queued card (Shelby, 2026-12-08 & 2026-12-09): the header holds only the count,
// Auto-resume and Send All; each prompt has a red trashcan delete button on the far left,
// first-line text centered with the 26pt icon row, images in a compact horizontal row below,
// and top-right actions (Edit, Send Next, model-colored Send). Renders and saves pictures.

var failures = 0
func check(_ ok: Bool, _ what: String) { print((ok ? "PASS: " : "FAIL: ") + what); if !ok { failures += 1 } }

func png(_ url: URL) throws {
    let image = NSImage(size: NSSize(width: 1200, height: 800)); image.lockFocus()
    NSColor.systemTeal.setFill(); NSRect(x: 0, y: 0, width: 1200, height: 800).fill()
    NSColor.white.setFill(); NSRect(x: 100, y: 100, width: 500, height: 300).fill()
    image.unlockFocus()
    try NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: url)
}

@MainActor func render(_ view: some View, width: CGFloat, to path: String) throws -> CGImage {
    // In a real window, so the card can measure its rows and size to them.
    let host = NSHostingView(rootView: AnyView(view.padding(16).frame(width: width).background(Color(nsColor: .windowBackgroundColor))))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 1000), styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = host
    for _ in 0..<6 { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.15)) }
    let size = host.fittingSize
    host.frame = NSRect(origin: .zero, size: NSSize(width: width, height: size.height))
    host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw NSError(domain: "render", code: 1) }
    host.cacheDisplay(in: host.bounds, to: rep)
    try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
    return rep.cgImage!
}

@MainActor func run() throws {
    let folder = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
    let shot = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("queued-shot-\(UUID().uuidString).png")
    try png(shot)
    defer { try? FileManager.default.removeItem(at: shot) }
    var one = DisplayItem(kind: .user, text: "add an icon to delete an automation from here")
    one.attachments = [Attachment(name: "Automations.png", path: shot.path, mediaType: "image/png", kind: .image)]
    let meters = VStack(alignment: .leading, spacing: 12) {
        ForEach([18_200_000, 52_100_000, 58_300_000], id: \.self) { size in
            PromptUploadMeter(usage: PromptUpload(bytes: size), accent: .teal)
        }
    }
    let meter = try render(meters, width: 430, to: folder + "/prompt-upload-meter.png")
    check(meter.height > 90, "upload meter fits the total and over-limit message")

    let sparse = shot.appendingPathExtension("bin")
    try Data().write(to: sparse)
    defer { try? FileManager.default.removeItem(at: sparse) }
    let handle = try FileHandle(forWritingTo: sparse)
    try handle.truncate(atOffset: 28_000_000)
    try handle.close()
    let file = Attachment(name: "Example.bin", path: sparse.path, mediaType: "application/octet-stream", kind: .other)
    let session = ChatSession(record: ConversationRecord(title: "Queue", model: "opus", effort: "", personality: .neutral))
    session.enqueue("Too big", attachments: [file, file])
    check(session.queuedItems.isEmpty, "over-limit attachments cannot enter the queue")
    session.enqueue("One", attachments: [file])
    session.enqueue("Two", attachments: [file])
    session.sendAllQueued()
    check(session.queuedItems.count == 2 && !session.isRunning, "Send All keeps both prompts when combined files exceed the limit")
    func tray(_ items: [DisplayItem], running: Bool, expanded: Bool = true) -> QueuedMessagesTray {
        QueuedMessagesTray(items: items, isRunning: running, autoResume: false, autoResumePausedReason: nil, accent: .teal, sendColor: .purple, maxHeight: 900,
                           onToggleAutoResume: { _ in }, onSelectAllAutoSend: { _ in }, onReorder: { _ in }, onSend: { _ in }, onSendNext: { _ in },
                           onSendAll: {}, onEdit: { _ in }, onRemove: { _ in }, onClearAll: {}, expanded: expanded)
    }
    // Single item shows directly with no "1 queued" header even when expanded == false.
    let single = try render(tray([one], running: true, expanded: false), width: 900, to: folder + "/queued-single.png")
    check(single.height > 120 && single.height < 900, "one prompt with an image: shown directly with no header (\(single.width)x\(single.height))")
    let plainSingle = DisplayItem(kind: .user, text: "does the agent browser have to be headless if it's inside the app?")
    let singleLine = try render(tray([plainSingle], running: false, expanded: false), width: 900, to: folder + "/queued-single-line.png")
    check(singleLine.height > 60 && singleLine.height < 200, "one-line idle prompt: compact single row (\(singleLine.width)x\(singleLine.height))")
    var two = DisplayItem(kind: .user, text: "Then check the banner sizes"); two.sendNext = true
    let three = DisplayItem(kind: .user, text: "And the footer links")
    let several = try render(tray([one, two, three], running: true, expanded: true), width: 900, to: folder + "/queued-several.png")
    check(several.height > single.height, "several prompts: header (auto-resume on far left) + a row each (\(several.width)x\(several.height))")
    let collapsed = tray([one, two, three], running: true, expanded: false)
    let header = try render(collapsed, width: 900, to: folder + "/queued-collapsed.png")
    check(header.height < 220, "minimized (3 queued): just the header (\(header.height))")
    let docked = VStack(alignment: .leading, spacing: 0) {
        QueuedMessagesTray(items: [one, two, three], isRunning: true, autoResume: false, autoResumePausedReason: nil, accent: .teal, sendColor: .purple, maxHeight: 260,
                           onToggleAutoResume: { _ in }, onSelectAllAutoSend: { _ in }, onReorder: { _ in }, onSend: { _ in }, onSendNext: { _ in },
                           onSendAll: {}, onEdit: { _ in }, onRemove: { _ in }, onClearAll: {}, embedded: true, expanded: false)
        Divider().opacity(0.55)
        Text("Queue a message while it works…").foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 16)
    }
    .background(.background)
    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.purple.opacity(0.45), lineWidth: 1))
    let dockedShot = try render(docked, width: 900, to: folder + "/queued-docked.png")
    check(dockedShot.height > header.height && dockedShot.height < 300, "docked inside composer container (\(dockedShot.width)x\(dockedShot.height))")
    print(failures == 0 ? "All queued tray checks passed: \(folder)" : "\(failures) failed")
    exit(failures == 0 ? 0 : 1)
}
do { try MainActor.assumeIsolated { try run() } } catch { print("FAIL \(error)"); exit(1) }
