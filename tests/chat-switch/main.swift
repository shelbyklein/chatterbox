@testable import Chatterbox
import AppKit
import SwiftUI

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
@MainActor func run() async throws {
    let env = ProcessInfo.processInfo.environment
    let root = URL(fileURLWithPath: env["CHATTERBOX_DATA_DIR"]!)
    precondition(root.path.hasPrefix("/tmp/chatterbox-columns."))
    UserDefaults.standard.setVolatileDomain([
        "companionEnabled":false,"notifyNeeds":false,"notifyFinished":false,"keepMacAwake":false
    ],forName: UserDefaults.argumentDomain)
    // Writable preferences in this standalone test executable, not launch-argument overrides.
    // Argument-domain values cannot be changed by AppStorage, which would make drag tests inert.
    precondition(Bundle.main.bundleIdentifier != "com.shelbyklein.Chatterbox")
    for (key,value) in ["mainSidebarVisible":true,"mainSidebarWidth":260.0,"issuesInspectorWidth":0.0,"previewInspectorWidth":0.0] as [String:Any] {
        UserDefaults.standard.set(value,forKey:key)
    }
    let model = AppModel()
    let chats = projectChats(model)
    let first = chats[0], project = chats[1]
    first.draft = "Unsent first draft"
    project.draft = "Unsent project draft"
    let counts = [first.items.count,project.items.count]
    let transition = ChatSwitchTransition()
    model.selectedID = first.id
    let panel = NSPanel(contentRect:NSRect(x:20,y:80,width:1100,height:820),styleMask:[.titled,.closable,.resizable,.nonactivatingPanel],backing:.buffered,defer:false)
    panel.contentView = NSHostingView(rootView:ContentView(chatSwitch:transition).environment(model))
    panel.orderFrontRegardless()
    func snap(_ label:String) {
        capture(panel,root.appendingPathComponent(label+".png"))
        print("FRAME \(label) id=\(String(describing:transition.displayedID)) opacity=\(transition.opacity) offset=\(transition.offset) switching=\(transition.switching)"); fflush(stdout)
    }
    func wait(_ predicate:() -> Bool) async throws {
        let until=Date().addingTimeInterval(8)
        while !predicate() {
            precondition(Date()<until,"Transition timed out")
            try await Task.sleep(for:.milliseconds(5))
        }
    }
    try await Task.sleep(for:.seconds(2))
    func all(_ view:NSView)->[NSView] {[view]+view.subviews.flatMap(all)}
    try await wait {transition.displayedID==first.id && !transition.switching}
    snap("01-first")
    let switchStarted=Date()
    model.selectedID = project.id
    try await wait {transition.switching}
    snap("02-outgoing-or-hidden")
    // No fade since c36c9c9: the next chat shows at once, fully opaque and unshifted; only input
    // waits for it to mount.
    try await wait {transition.displayedID==project.id}
    precondition(transition.opacity==1 && transition.offset==0,"switched chat faded or slid")
    snap("03-swapped")
    try await wait {!transition.switching}
    snap("04-incoming")
    print("NATIVE selection-to-interactive: \(Int(Date().timeIntervalSince(switchStarted)*1000))ms (includes capture overhead)")
    snap("05-project")
    // Repeated picks through the actual ContentView task cancellation path.
    model.selectedID = first.id
    try await Task.sleep(for:.milliseconds(40))
    model.selectedID = project.id
    try await Task.sleep(for:.milliseconds(40))
    model.selectedID = first.id
    try await wait {transition.displayedID==first.id && !transition.switching}
    snap("06-rapid-final-first")
    print("DRAFT CHECK first=\(first.draft.debugDescription) project=\(project.draft.debugDescription)")
    precondition(first.draft=="Unsent first draft" && project.draft=="Unsent project draft")
    precondition(counts==[first.items.count,project.items.count],"Switch submitted or mutated transcript")
    // Capture-free measurements separate render/cancellation latency from screenshot cost.
    for target in [project.id,first.id,project.id,first.id] {
        let start=Date()
        model.selectedID=target
        try await wait {transition.displayedID==target && !transition.switching}
        print("NATIVE capture-free selection-to-interactive: \(Int(Date().timeIntervalSince(start)*1000))ms")
    }
    // Narrow layout remains bounded after animated switching.
    panel.setContentSize(NSSize(width:800,height:820))
    try await Task.sleep(for:.milliseconds(400))
    snap("07-narrow")
    // The chat just left stays in the window for a moment, fully transparent; only what shows counts.
    func shows(_ view:NSView)->Bool { sequence(first:view,next:{$0.superview}).allSatisfy { $0.alphaValue > 0 } }
    let visible=all(panel.contentView!).compactMap({$0 as? ColumnProbe.Probe}).filter(shows)
    precondition(visible.contains {$0.role=="chat"},"No visible chat column")
    for probe in visible {
        let f=probe.convert(probe.bounds,to:nil)
        precondition(f.minX >= -0.5 && f.maxX<=800.5,"Animated pane outside window")
    }
    print("PASS native immediate swap between chats (no fade), captures, rapid latest selection, unchanged drafts/transcripts, narrow pane bounds")
    exit(0)
}
@MainActor func capture(_ window:NSWindow,_ url:URL) {
    typealias Fn = @convention(c) (CGRect,UInt32,UInt32,UInt32)->Unmanaged<CGImage>?
    guard let sym=dlsym(UnsafeMutableRawPointer(bitPattern:-2),"CGWindowListCreateImage") else {return}
    let fn=unsafeBitCast(sym,to:Fn.self)
    guard let image=fn(.null,1<<3,UInt32(window.windowNumber),(1<<0)|(1<<3))?.takeRetainedValue() else {return}
    try? NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:])?.write(to:url)
}
Task { do {try await run()} catch {print("FAIL",error);exit(1)} }
app.run()
