@testable import ChatterboxTestEngine
import AppKit
import SwiftUI
// The Agent Browser's tab list (Shelby, 2026-12-08: "it isn't clear which tab I'm currently on
// or session it's for. the colors don't mean anything ... I'm only really focused on the tabs
// the agent needs"). Checks the shared rules (BrowserTabListLayout) and renders the Mac sidebar:
// the chat you're in on top and open, another chat closed, the rest folded, the tab that's
// showing in solid accent blue. Evidence: browser-tabs.png, browser-tabs-other-chat.png.
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
func check(_ ok: Bool, _ what: String) { if !ok { print("FAIL \(what)"); exit(1) } }

/// Renders `view` in a real window (so SwiftUI lays out twice) and returns what it drew.
@MainActor func render(_ view: some View, width: CGFloat = 232, to path: String) async throws -> (NSBitmapImageRep, Void) {
    let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: width, height: 560), styleMask: [.titled], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = NSHostingView(rootView: view.environment(\.colorScheme, .dark))
    window.orderFrontRegardless()
    try await Task.sleep(for: .seconds(1.2))
    let content = window.contentView!
    content.layoutSubtreeIfNeeded()
    let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
    content.cacheDisplay(in: content.bounds, to: rep)
    try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
    window.orderOut(nil)
    return (rep, ())
}

/// Pixel rows drawn in the accent color (the selected tab is the only thing in solid accent):
/// how many, and where the band starts.
func accentBand(_ rep: NSBitmapImageRep) -> (rows: Int, top: Int) {
    let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB)!
    var rows = 0, top = -1
    for y in 0..<rep.pixelsHigh {
        var hits = 0
        for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
            guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
            // By hue: the drawn color's numbers shift with the bitmap's color space.
            if c.saturationComponent > 0.5, c.brightnessComponent > 0.6,
               abs(c.hueComponent - accent.hueComponent) < 0.04 { hits += 1 }
        }
        if hits > rep.pixelsWide / 4 { rows += 1; if top < 0 { top = y } }
    }
    return (rows, top)
}

@MainActor func run() async throws {
    let out = CommandLine.arguments[1]
    let r3 = UUID(), dogear = UUID()
    typealias G = Companion.BrowserTabGroup
    let mine = G(id: "g-r3", name: "R3", color: "green", sessionID: r3.uuidString, tabIDs: ["mail", "canva"])
    let other = G(id: "g-dogear", name: "Dogear", color: "blue", sessionID: dogear.uuidString, tabIDs: ["dogear"])
    let saved = G(id: "g-saved", name: "Compound Guide", color: "amber",
                  savedTabs: [.init(url: "https://usarchery.org", title: "USA Archery")])
    let groups = [other, mine, saved]
    let L = BrowserTabListLayout.self
    check(L.ordered(groups, activeSessionID: r3).map(\.id) == ["g-r3", "g-dogear"], "the chat you're in comes first; saved groups aren't live")
    check(L.ordered(groups, activeSessionID: nil).map(\.id) == ["g-dogear", "g-r3"], "with no chat open, groups keep their order")
    check(L.isOpen(mine, activeSessionID: r3, selectedTabID: "dogear", choice: nil), "the chat you're in is open")
    check(!L.isOpen(other, activeSessionID: r3, selectedTabID: "canva", choice: nil), "another chat is closed")
    check(L.isOpen(other, activeSessionID: r3, selectedTabID: "dogear", choice: nil), "another chat opens while its tab is showing")
    check(!L.isOpen(mine, activeSessionID: r3, selectedTabID: "canva", choice: false), "a group closed by hand stays closed")
    let loose = L.looseTabIDs(["mail", "canva", "dogear", "stray"], groups: groups)
    check(loose == ["stray"], "only tabs no group holds are loose")
    check(L.foldTitle(otherTabs: 1, savedGroups: 1) == "Other tabs & saved groups", "fold title, both")
    check(L.foldTitle(otherTabs: 0, savedGroups: 2) == "Saved groups" && L.foldTitle(otherTabs: 0, savedGroups: 0) == nil, "fold title, saved only / nothing")
    check(!L.isFoldOpen(otherTabIDs: loose, selectedTabID: "canva", choice: nil), "the fold starts closed")
    check(L.isFoldOpen(otherTabIDs: loose, selectedTabID: "stray", choice: nil), "the fold opens while it holds the tab that's showing")

    func tab(_ id: String, _ title: String, _ url: String) -> AgentBrowserClient.Tab {
        .init(id: id, title: title, url: url, type: "page", webSocketDebuggerUrl: nil, faviconUrl: nil)
    }
    let tabs = [tab("mail", "Mail - Shelby Klein - Outlook", "https://outlook.cloud.microsoft/mail"),
                tab("canva", "Just a moment...", "https://www.canva.com/login"),
                tab("dogear", "Dogear — Best in shelf", "https://dogearreader.com"),
                tab("stray", "Example Domain", "https://example.com")]
    UserDefaults.standard.set(false, forKey: "agentBrowserScopeOnly")
    let client = AgentBrowserClient.shared
    client.showForTesting(tabs: tabs, groups: groups, selectedTabID: "canva")
    let (mineRep, _) = try await render(AgentBrowserTabSidebar(activeSessionID: r3, activeSessionTitle: "R3"),
                                        to: out + "/browser-tabs.png")
    let mineBand = accentBand(mineRep)
    // One tab row is about 30 pt (60 px at 2x): one solid band, not a tinted group header too.
    check(mineBand.rows >= 40 && mineBand.rows <= 90, "exactly the tab that's showing is solid accent (\(mineBand.rows) px rows)")

    // Dogear's tab showing: its group opens on its own, so the band moves down below R3's tabs.
    client.showForTesting(tabs: tabs, groups: groups, selectedTabID: "dogear")
    let (otherRep, _) = try await render(AgentBrowserTabSidebar(activeSessionID: r3, activeSessionTitle: "R3"),
                                         to: out + "/browser-tabs-other-chat.png")
    let otherBand = accentBand(otherRep)
    check(otherBand.rows >= 40 && otherBand.rows <= 90, "another chat's showing tab is solid accent (\(otherBand.rows) px rows)")
    check(otherBand.top > mineBand.top + mineBand.rows, "another chat's group opens below this chat's tabs (\(otherBand.top) vs \(mineBand.top))")

    // Compact icons-only mode (52pt rail): renders cleanly with one solid accent tile for the selected tab.
    client.showForTesting(tabs: tabs, groups: groups, selectedTabID: "canva")
    let (iconsRep, _) = try await render(
        AgentBrowserTabSidebar(activeSessionID: r3, activeSessionTitle: "R3", compact: true, width: 52),
        width: 52,
        to: out + "/browser-tabs-icons.png"
    )
    let iconsBand = accentBand(iconsRep)
    check(iconsBand.rows >= 24 && iconsBand.rows <= 84, "icons-only mode highlights only the active tab tile (\(iconsBand.rows) px rows)")

    // Save-to-Secrets login popup card renders cleanly and clears its password on dismiss.
    let stripeCapture = BrowserCredentialHelper.StagedCapture(
        host: "dashboard.stripe.com",
        originURL: "https://dashboard.stripe.com",
        loginURL: "https://dashboard.stripe.com/login",
        pageTitle: "Stripe Login",
        username: "shelby@usarchery.org",
        password: "test-only-password"
    )
    client.showPendingLoginForTesting(stripeCapture)
    check(client.pendingSecretPrompt?.suggestedName == "Stripe", "pending login prompt populates Stripe defaults")
    if let prompt = client.pendingSecretPrompt {
        let studioID = UUID()
        _ = try await render(
            ZStack(alignment: .topTrailing) {
                Color(nsColor: NSColor(white: 0.08, alpha: 1))
                AgentBrowserSaveSecretCard(
                    prompt: prompt,
                    client: client,
                    defaultProjectFolder: nil,
                    defaultStudioID: studioID,
                    availableProjects: [(name: "Chatterbox", folder: "/tmp/Chatterbox")],
                    availableStudios: [(name: "USA Archery", id: studioID)]
                )
                .padding(14)
            },
            width: 390,
            to: out + "/browser-save-secret-popup.png"
        )
    }
    client.dismissSecretPrompt()
    check(client.pendingSecretPrompt == nil && client.pendingPasswordForReveal().isEmpty, "dismissing save-secret popup wipes password from memory")
    let demo = BrowserLibrary(rows: [
        .init(id: "mail", title: "Inbox", url: "https://example.test/mail", group: "Studio", pinned: true, reasons: ["Duplicate"], lastUsed: 90),
        .init(id: "campaign", title: "Campaign preview", url: "https://example.test/preview", reasons: ["Unassigned", "Idle for 3d"], lastUsed: 40),
        .init(id: "other", title: "Project notes", url: "https://example.test/notes", protectedBy: "Agent working", reasons: ["Unassigned"], lastUsed: 10)
    ])
    check(demo.rows[0].matches("studio inbox") && !demo.rows[0].isCandidate, "Search includes group name and keeps pins")
    check(demo.rows.filter(\.isCandidate).map(\.id) == ["campaign"], "Protect active tabs")
    for section in [BrowserTabManager.Section.tabs, .cleanup] {
        let view = BrowserTabManager(section: section, send: { _ in demo }, select: { _ in })
        _ = try await render(view.background(Color(nsColor: .windowBackgroundColor)), width: 540,
                             to: out + (section == .tabs ? "/browser-search.png" : "/browser-cleanup.png"))
    }
    print("PASS Agent Browser tab list (full + icons-only) + Save to Secrets popup. Evidence: \(out)")
}
Task { @MainActor in
    do { try await run(); exit(0) } catch { print("FAIL \(error)"); exit(1) }
}
app.run()
