@testable import ChatterboxTestEngine
import AppKit
import SwiftUI

// The app quits while the What's New note is up ("note"); another sheet still holds it ("other"),
// since it may have unfinished work in it. The quit is the installer's: a Quit Apple event.
let which = CommandLine.arguments[1]
let app = NSApplication.shared
app.setActivationPolicy(.accessory)

struct Root: View {
    @State private var up = true
    var body: some View {
        Color.gray.frame(width: 700, height: 600).sheet(isPresented: $up) {
            if which == "note" { WhatsNewNote(days: Array(Changelog.days.prefix(1)), seeAll: {}, close: {}) }
            else { Text("Unfinished").frame(width: 520, height: 460) }
        }
    }
}
let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 700, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
window.contentView = NSHostingView(rootView: Root())
window.orderFrontRegardless()
NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in print("QUIT"); fflush(stdout) }
DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
    guard window.attachedSheet != nil else { print("NO SHEET"); exit(2) }
    let me = NSAppleEventDescriptor(processIdentifier: getpid())
    let quit = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEQuitApplication), targetDescriptor: me,
                                      returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
    _ = try? quit.sendEvent(options: .noReply, timeout: 5)
}
DispatchQueue.main.asyncAfter(deadline: .now() + 6) { print("STILL OPEN"); exit(3) }
app.run()
