import AppKit
import SwiftUI

// Run through scripts/test-home-thumbnails.sh: copies of your chats, nothing resumed.
// Renders the Studios page on one Studio's inspector and checks that threads with images show them.
let app = NSApplication.shared
app.setActivationPolicy(.regular)
typealias CaptureFn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
let capture = unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"), to: CaptureFn.self)

func png(_ color: NSColor) throws -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 640, pixelsHigh: 400, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    color.setFill()
    NSRect(x: 0, y: 0, width: 640, height: 400).fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

@MainActor
func run() async throws {
    guard let root = ProcessInfo.processInfo.environment["CHATTERBOX_DATA_DIR"], root.hasPrefix("/tmp/chatterbox-perf.") else { fatalError("Use the isolated runner") }
    let out = ProcessInfo.processInfo.environment["THUMB_OUT"] ?? "/tmp"
    UserDefaults.standard.setVolatileDomain(["companionEnabled": false, "notifyNeeds": false, "notifyFinished": false, "keepMacAwake": false,
        "macHomePage": ProcessInfo.processInfo.environment["THUMB_PAGE"] ?? "Studios",
        "themeBackground": ProcessInfo.processInfo.environment["THUMB_THEME"] ?? "standard",
        "sidebarTagFilter": ProcessInfo.processInfo.environment["THUMB_TAGS"] ?? "",
        "sidebarLineSpacing": Double(ProcessInfo.processInfo.environment["THUMB_LINES"] ?? "2") ?? 2,
        "sidebarRowSpacing": Double(ProcessInfo.processInfo.environment["THUMB_ROWS"] ?? "0") ?? 0,
        "sidebarProjectSort": ProcessInfo.processInfo.environment["THUMB_SORT"] ?? "recent",
        "macSidebarCards": ProcessInfo.processInfo.environment["THUMB_CARDS"] != nil], forName: UserDefaults.argumentDomain)
    let model = AppModel()
    // A Studio whose threads all have an image, so the check doesn't depend on whose Mac this is.
    // THUMB_STUDIO opens one of yours instead.
    let sample = Studio(name: "Thumbnail test", folder: root + "/thumbnail-test")
    try FileManager.default.createDirectory(atPath: sample.folder, withIntermediateDirectories: true)
    model.studios.append(sample)
    for (i, color) in [NSColor.systemRed, .systemBlue, .systemOrange].enumerated() {
        let url = URL(fileURLWithPath: sample.folder + "/picture-\(i).png")
        try png(color).write(to: url)
        var item = DisplayItem(kind: .image)
        item.attachments = [Attachment(name: url.lastPathComponent, path: url.path, mediaType: "image/png", kind: .image)]
        var record = ConversationRecord(model: "default", effort: "", personality: .neutral)
        record.title = "Picture \(i + 1)"
        record.studioID = sample.id
        record.items = [DisplayItem(kind: .user, text: "Draw picture \(i + 1)"), item]
        _ = model.insertSession(record)
    }
    let wanted = ProcessInfo.processInfo.environment["THUMB_STUDIO"]
    guard let studio = wanted == nil ? sample : model.activeStudios.first(where: { $0.name == wanted }) else {
        print("RESULT no Studio named \(wanted!)"); exit(1)
    }
    UserDefaults.standard.set(studio.id.uuidString, forKey: "macStudioSelection")
    let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 1500, height: 900),
                          styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    let host = NSHostingView(rootView: ContentView().environment(model))
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    app.activate(ignoringOtherApps: true)
    if ProcessInfo.processInfo.environment["THUMB_SIDEBAR"] != nil {
        try await Task.sleep(for: .seconds(2))   // after the window opens on Home
        model.showingHome = false
    } else { model.showingHome = true }
    try await Task.sleep(for: .seconds(4))
    let studioChats = model.activeSessions.filter { model.studio(for: $0) != nil }
    let shown = studioChats.filter { ThreadThumbnails.shared.images[$0.id] != nil }
    print("Studio threads \(studioChats.count), with a thumbnail \(shown.count): \(shown.map(\.title).prefix(6))")
    if let image = capture(.null, 8, UInt32(window.windowNumber), 1 | 8)?.takeRetainedValue() {
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(out)/\((ProcessInfo.processInfo.environment["THUMB_PAGE"] ?? "Studios").lowercased())\(ProcessInfo.processInfo.environment["THUMB_TAG"] ?? "").png"))
    }
    for s in model.activeSessions where s.record.projectFolder != nil && s.record.worktreeOf == nil {
        let folder = s.record.projectFolder!
        print("ICON \(s.projectName): \(ProjectIcons.shared.icons[folder] != nil ? (ProjectIcons.detect(in: folder)?.path.replacingOccurrences(of: folder, with: "…") ?? "custom") : "none")")
    }
    for s in model.sidebarProjects {
        if let drift = GitStatusStore.shared.status(for: s.record.projectFolder)?.mainDriftText { print("DRIFT \(s.projectName): \(drift)") }
    }
    print("git statuses loaded:", model.sidebarProjects.filter { GitStatusStore.shared.status(for: $0.record.projectFolder) != nil }.count, "of", model.sidebarProjects.count)
    UserDefaults.standard.removeObject(forKey: "macStudioSelection")
    let expected = studioChats.filter { $0.record.studioID == studio.id && $0.latestThumbnailURL() != nil }
    let missing = expected.filter { chat in !shown.contains { $0 === chat } }
    // The sample's three all fit on the page; one of yours can have more threads than are drawn.
    let ok = wanted == nil ? expected.count == 3 && missing.isEmpty : !shown.isEmpty
    print(ok ? "RESULT ok" : "RESULT missing thumbnails: \(missing.map(\.title)) of \(expected.count) expected")
    exit(ok ? 0 : 1)
}
Task { @MainActor in do { try await run() } catch { print("error", error); exit(1) } }
app.run()
