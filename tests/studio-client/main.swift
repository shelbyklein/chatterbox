import SwiftUI

private func check(_ ok: Bool, _ name: String) {
    guard ok else { fatalError("FAIL " + name) }
    print("PASS " + name)
}

private actor Pilot: StudioTransport {
    enum Mode { case online, offline, uncertain }
    var mode = Mode.online
    var sends: [UUID] = []
    var delayed = false
    func slow() { delayed = true }
    func change(_ mode: Mode) { self.mode = mode }
    let a = UUID(), b = UUID()
    func close() {}
    func snapshot(selected: UUID?, knownRevision: Int?, limit: Int) async throws -> StudioSnapshot {
        if mode == .offline { throw StudioLinkError.disconnected }
        if delayed { delayed = false; try await Task.sleep(for: .milliseconds(220)) }
        let rows = [a,b].map { id in
            StudioThread(record: .init(id:id, title:id == a ? "Duo release checks" : "Magazine proofs",
                                         activeBackend:id == a ? "codex":"claude", updatedAt:Date(),archivedAt:nil,assistantID:nil,
                                         items:[.init(id: id, kind:"assistant",text:"The test workspace is ready.",phase:"final",timestamp:Date())]),
                         running:id == b,revision:1,summary:nil,totalCount:1,pendingItems:nil)
        }
        return StudioSnapshot(threads:rows,detail:rows.first { $0.id == selected },pressure:.init(level:"ok",cpuPercent:18,memoryPercent:49))
    }
    func send(_ text:String,to id:UUID,operation:UUID) async throws {
        sends.append(operation)
        try await Task.sleep(for:.milliseconds(100))
        if mode == .uncertain { throw StudioLinkError.uncertain }
    }
}

@main struct StudioCheck {
    @MainActor static func main() async throws {
        let name = "studio-test-" + UUID().uuidString
        let defaults = UserDefaults(suiteName:name)!
        defer { defaults.removePersistentDomain(forName:name) }
        let link = Pilot()
        let c = StudioClient(defaults:defaults,makeLink:{link})
        check(!c.active && !c.canSend, "starts on this Mac")
        c.enter()
        await c.refresh()
        await c.refresh()
        check(c.detail?.id == link.a && c.threads.count == 2, "Studio detail is scoped to selection")
        c.edit("!touch test")
        check(!c.canSend, "no shell shortcut")
        c.edit("alpha")
        await link.slow()
        let old = Task { await c.refresh(force:true) }
        try await Task.sleep(for:.milliseconds(20))
        c.select(link.b)
        await c.refresh()
        await old.value
        check(c.detail?.id == link.b && c.draft.text.isEmpty, "late results and drafts do not cross threads")
        c.edit("bravo")
        check(!c.canSend, "a busy chat accepts a draft only")
        c.select(link.a)
        await c.refresh()
        await link.change(.offline)
        await c.refresh()
        check(!c.connected && !c.canSend && c.draft.text == "alpha", "offline retains draft and disables sending")
        c.edit("offline change")
        c.leave()
        check(c.detail == nil && c.threads.isEmpty && c.draft.text.isEmpty, "returning to this Mac clears remote state")
        await link.change(.online)
        c.enter()
        await c.refresh()
        check(c.draft.text == "offline change" && c.canSend, "reconnect restores only selected draft")
        let submission = Task { await c.submit() }
        try await Task.sleep(for:.milliseconds(20))
        await c.submit()
        c.select(link.b)
        await submission.value
        check(await link.sends.count == 1 && c.draft.text == "bravo", "one request, acknowledgement isolated from next draft")
        c.select(link.a)
        await c.refresh()
        check(c.draft.text.isEmpty, "acknowledgement clears original draft")
        c.edit("did this arrive?")
        await link.change(.uncertain)
        await c.submit()
        c.leave()
        let relaunched = StudioClient(defaults:defaults,makeLink:{link})
        relaunched.enter()
        await relaunched.refresh()
        await relaunched.submit()
        check(await link.sends.count == 2 && relaunched.draft.pending != nil && !relaunched.canSend, "unconfirmed send survives quit and never auto-retries")
        relaunched.resolve(keep:true)
        check(relaunched.canSend && relaunched.draft.text == "did this arrive?", "user can recover the original text")
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let panel = NSPanel(contentRect:NSRect(x:0,y:0,width:1250,height:740),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        panel.appearance = NSAppearance(named:.darkAqua)
        let view = NSHostingView(rootView:StudioWorkspace(client:relaunched,openLocal:{}).environment(\.colorScheme,.dark))
        panel.contentView = view
        panel.orderFrontRegardless()
        try await Task.sleep(for:.milliseconds(550))
        view.layoutSubtreeIfNeeded()
        let bitmap = view.bitmapImageRepForCachingDisplay(in:view.bounds)!
        view.cacheDisplay(in:view.bounds,to:bitmap)
        let output = URL(fileURLWithPath:CommandLine.arguments[1]).appendingPathComponent("workspace.png")
        try bitmap.representation(using:.png,properties:[:])!.write(to:output)
        check(bitmap.pixelsWide >= 1000, "rendered native workspace")
        panel.orderOut(nil)
        relaunched.leave()
    }
}
