@testable import Chatterbox
import AppKit
import SwiftUI
// The Mac model popover, including shortcuts, search, effort and switching back.
// Evidence: popover.png (Claude), popover-open.png (a session on a PC open model).
let app=NSApplication.shared
app.setActivationPolicy(.regular)
var failures=0
func check(_ ok:Bool,_ what:String) { print((ok ? "PASS " : "FAIL ")+what); fflush(stdout); if !ok { failures+=1 } }
Thread.detachNewThread { Thread.sleep(forTimeInterval: 120); print("FAIL timed out"); exit(2) }
@MainActor func shot(_ window:NSWindow,_ name:String,_ root:URL) throws {
    let view=window.contentView!;view.layoutSubtreeIfNeeded()
    let rep=view.bitmapImageRepForCachingDisplay(in:view.bounds)!;view.cacheDisplay(in:view.bounds,to:rep)
    try rep.representation(using:.png,properties:[:])!.write(to:root.appendingPathComponent(name))
}
@MainActor func run() async throws {
    let root=URL(fileURLWithPath:ProcessInfo.processInfo.environment["CHATTERBOX_DATA_DIR"]!)
    UserDefaults.standard.setVolatileDomain(["companionEnabled":false, "keepMacAwake":false],forName:UserDefaults.argumentDomain)
    guard let suite = ProcessInfo.processInfo.environment["CHATTERBOX_PREFERENCES_SUITE"],
          suite.hasPrefix("com.shelbyklein.Chatterbox.picker-test.") else { fatalError("Use the isolated test suite") }
    let old = QuickModelFavorites.load()
    let setups = PickerSetup.load()
    check(setups.map(\.model) == old.map(\.model), "Preserves previous shortcut IDs and order")
    var renamed = setups
    renamed[0].name = "Longform"
    renamed[3] = PickerSetup(name: "Quick edits", provider: .claude, model: "opus", effort: "low")
    AppPreferences.defaults.set(try JSONEncoder().encode(renamed), forKey: PickerSetup.key)
    check(PickerSetup.load() == renamed && QuickModelFavorites.load() == old, "New names round-trip independently")
    let model=AppModel()
    let session=model.newChat(backend:.claude)
    session.setModel("opus");session.setEffort("high")
    let window=NSWindow(contentRect:NSRect(origin: NSPoint(x:60, y:60),size:ModelPopover.size),styleMask:[.titled],backing:.buffered,defer:false)
    window.isReleasedWhenClosed=false
    window.appearance=NSAppearance(named:.darkAqua)
    var closed=false
    window.contentView=NSHostingView(rootView:ModelPopover(session:session){ closed=true }.background(Color(white:0.14)).environment(model).environment(\.colorScheme,.dark))
    window.makeKeyAndOrderFront(nil);app.activate(ignoringOtherApps:true)
    try await Task.sleep(for:.seconds(1.5))
    try shot(window,"popover.png",root)
    func press(_ chars:String,_ code:UInt16) {
        for type in [NSEvent.EventType.keyDown,.keyUp] {
            window.sendEvent(NSEvent.keyEvent(with:type,location:.zero,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,characters:chars,charactersIgnoringModifiers:chars,isARepeat:false,keyCode:code)!)
        }
    }
    press("\r",36)
    try await Task.sleep(for:.milliseconds(300))
    check(closed,"Return closes it")
    func find(_ node: Any, _ label: String, depth: Int = 0) -> (any NSAccessibilityProtocol)? {
        guard depth < 24, let element = node as? any NSAccessibilityProtocol else { return nil }
        if element.accessibilityLabel() == label { return element }
        for child in element.accessibilityChildren() ?? [] {
            if let match = find(child, label, depth: depth + 1) { return match }
        }
        return nil
    }
    func tap(_ label: String, _ x: CGFloat, _ y: CGFloat) async throws {
        // Headless test hosts may have no accessibility tree. Send the same
        // mouse events to the fixed-size popover, in points from its top edge.
        if let button = find(window.contentView!, label) {
            check(button.accessibilityPerformPress(), "Press " + label)
        } else {
            let point = NSPoint(x:x, y:ModelPopover.size.height-y)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with:type, location:point, modifierFlags:[],
                    timestamp:ProcessInfo.processInfo.systemUptime, windowNumber:window.windowNumber,
                    context:nil, eventNumber:1, clickCount:1, pressure:1)!
                app.postEvent(event, atStart: false)
            }
        }
        try await Task.sleep(for: .milliseconds(300))
    }
    try await tap("Quick Switch: Quick edits", 285, 162)
    check(session.record.model == "opus" && session.record.effort == "low", "A second preset for Opus restores Low")
    try await tap("Switch back", 350, 35)
    check(session.record.model == "opus" && session.record.effort == "high", "Switch back restores an effort-only change")
    try await tap("Gemini", 269, 209)
    try shot(window, "browsing.png", root)
    check(session.record.backend == .claude, "Browsing a provider leaves the session alone")
    try await tap("Quick Switch: Deep review", 285, 111)
    check(session.record.backend == .codex && session.record.codex?.model == "gpt-6.2-sol",
          "Shortcut switches backend and model")
    try await tap("Effort: Low", 135, 499)
    check(session.record.codex?.effort == "low", "Effort applies to the chosen model")
    try await tap("Switch back", 350, 35)
    check(session.record.backend == .claude && session.record.model == "opus" && session.record.effort == "high",
          "Switch back restores the previous model and effort")
    try await tap("Follow Claude default", 378, 430)
    check(session.record.model == "default", "Follow the provider default without pinning its current ID")
    try await tap("Search all models", 376, 35)
    if let editor = window.firstResponder as? NSTextView {
        editor.insertText("Neon", replacementRange: editor.selectedRange())
        try await Task.sleep(for: .milliseconds(300))
        try shot(window, "search.png", root)
        press("\r",36)
        try await Task.sleep(for: .milliseconds(300))
        check(session.record.backend == .gemini && session.record.gemini?.model == "gemini-4-neon",
              "Return selects the first matching model across providers")
    } else { check(false, "Search focuses the text field") }
    let priorWindows = Set(app.windows.filter(\.isVisible).map(\.windowNumber))
    try await tap("Save setup", 365, 73)
    let editorWindow = app.windows.first {
        $0.isVisible && !priorWindows.contains($0.windowNumber) && $0.contentView != nil
            && $0.frame.width >= 280 && $0.frame.height > 120
    }
    if let editorWindow {
        try shot(editorWindow, "preset-editor.png", root)
        check(true, "Save setup opens the preset editor")
        editorWindow.performClose(nil)
    } else { check(false, "Save setup opens the preset editor") }
    // A session on an open model opens on the Open models list.
    session.record.openModel="qwen3.5:9b"
    window.contentView=NSHostingView(rootView:ModelPopover(session:session){}.background(Color(white:0.14)).environment(model).environment(\.colorScheme,.dark))
    try await Task.sleep(for:.milliseconds(900))
    try shot(window,"popover-open.png",root)
    print(failures==0 ? "PASS model popover. Evidence: \(root.path)" : "FAIL \(failures) checks. Evidence: \(root.path)")
    exit(failures==0 ? 0 : 1)
}
Task { @MainActor in do {try await run()} catch {print(error);exit(1)} }
app.run()
