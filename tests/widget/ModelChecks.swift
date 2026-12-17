import Foundation

@MainActor enum Harness {
    static let file = URL(fileURLWithPath: CommandLine.arguments[1])
    static var reloads = 0
}

@MainActor final class MobileSeenReplies {
    static let shared = MobileSeenReplies()
    func newest(in activity: [Companion.TurnCompletion], limit: Int) -> [Companion.TurnCompletion] {
        Array(activity.prefix(limit))
    }
}

@main struct ModelChecks {
    @MainActor static func main() throws {
        for shortcut in WidgetChatShortcut.allCases {
            precondition(WidgetChatShortcut(url: shortcut.link) == shortcut)
            precondition(shortcut.effort == "medium")
        }
        precondition(WidgetChatShortcut.codex.model == "gpt-6.1-sol")
        precondition(WidgetChatShortcut.claude.model == "claude-opus-5-5")
        for invalid in ["https://new-chat/codex", "chatterbox://new-chat/unknown", "chatterbox://chat/codex",
                        "chatterbox://new-chat/codex/", "chatterbox://new-chat/codex?model=other",
                        "chatterbox://new-chat/claude#other", "chatterbox://user@new-chat/codex", "chatterbox://new-chat:80/codex"] {
            precondition(WidgetChatShortcut(url: URL(string: invalid)!) == nil)
        }
        let selectionSuite = "com.shelbyklein.Chatterbox.WidgetModel." + UUID().uuidString
        let selectionStore = UserDefaults(suiteName: selectionSuite)!
        defer { selectionStore.removePersistentDomain(forName: selectionSuite) }
        precondition(WidgetChatShortcut.selected(in: selectionStore) == .codex)
        precondition(WidgetChatShortcut(url: WidgetChatShortcut.fieldLink, preferences: selectionStore) == .codex)
        WidgetChatShortcut.select(.claude, in: selectionStore)
        let freshReader = UserDefaults(suiteName: selectionSuite)!
        precondition(WidgetChatShortcut.selected(in: freshReader) == .claude)
        precondition(WidgetChatShortcut(url: WidgetChatShortcut.fieldLink, preferences: freshReader) == .claude)
        WidgetChatShortcut.select(.codex, in: selectionStore)
        precondition(WidgetChatShortcut(url: WidgetChatShortcut.fieldLink, preferences: freshReader) == .codex)
        precondition(WidgetChatShortcut(url: WidgetChatShortcut.claude.link, preferences: freshReader) == .claude)
        selectionStore.set("unknown", forKey: WidgetChatShortcut.selectionKey)
        precondition(WidgetChatShortcut.selected(in: freshReader) == .codex)
        print("PASS provider preference: default/invalid fallback, fresh readers, generic latest-selection and legacy URL resolution")
        let now = Date(timeIntervalSince1970: 1_794_000_000)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let legacy = Data(#"{"updatedAt":"2026-11-07T12:00:00Z","macName":"Fixture","waiting":[],"newReplies":[],"working":[]}"#.utf8)
        let old = try decoder.decode(WidgetSnapshot.self, from: legacy)
        precondition(old.usage == nil)
        precondition(old.macName == "Fixture")
        precondition(WidgetSnapshot.Usage.summary([], at: now) == "Not reported")
        let windows: [WidgetSnapshot.Usage.Window] = [
            .init(label: "5-hour", fraction: 0.42, resetsAt: now.addingTimeInterval(60)),
            .init(label: "7-day", fraction: 0.81, resetsAt: nil)
        ]
        precondition(WidgetSnapshot.Usage.summary(windows, at: now) == "5h 42% · 7d 81% used")
        precondition(windows[0].text(at: now.addingTimeInterval(60)) == "5h —")
        precondition(WidgetSnapshot.Usage.Window(label: "5-hour", fraction: nil, resetsAt: nil).text(at: now) == "5h —")
        precondition(WidgetSnapshot.Usage.Window(label: "5-hour", fraction: .nan, resetsAt: nil).text(at: now) == "5h —")
        precondition(WidgetSnapshot.Usage.Window(label: "7-day", fraction: 2, resetsAt: nil).text(at: now) == "7d 100%")
        precondition(WidgetSnapshot.Usage.Window(label: "7-day", fraction: -1, resetsAt: nil).text(at: now) == "7d 0%")
        precondition(windows[0].usedFraction(at: now) == 0.42)
        precondition(windows[0].usedFraction(at: now.addingTimeInterval(60)) == nil)
        let unavailable: [Double?] = [nil, .nan, .infinity, -.infinity]
        for fraction in unavailable {
            precondition(WidgetSnapshot.Usage.Window(label: "5-hour", fraction: fraction, resetsAt: nil).usedFraction(at: now) == nil)
        }
        for (fraction, expected) in [(-1.0, 0.0), (0, 0), (0.75, 0.75), (0.9, 0.9), (1, 1), (2, 1)] {
            precondition(WidgetSnapshot.Usage.Window(label: "7-day", fraction: fraction, resetsAt: nil).usedFraction(at: now) == expected)
        }
        var snapshot = old
        snapshot.usage = .init(syncedAt: now, claude: windows, codex: [])
        precondition(snapshot.save(to: Harness.file))
        precondition(WidgetSnapshot.load(from: Harness.file) == snapshot)
        snapshot.updatedAt = now.addingTimeInterval(90)
        precondition(!snapshot.save(to: Harness.file))
        snapshot.usage?.codex = [.init(label: "5-hour", fraction: 0.12, resetsAt: nil)]
        precondition(snapshot.save(to: Harness.file))
        precondition(WidgetSnapshot.load(from: Harness.file).usage?.codex.first?.fraction == 0.12)
        MobileWidgetSync.debounceInterval = 0
        MobileWidgetSync.clear()
        let usage = Companion.Usage(claude: [.init(label: "5-hour", fraction: 0.42, resetsAt: now.addingTimeInterval(60))],
                                    codex: [.init(label: "7-day", fraction: nil, resetsAt: nil)])
        MobileWidgetSync.updateUsage(usage, at: now.addingTimeInterval(0.25))
        MobileWidgetSync.update(.init(revision: 1, groups: []), macName: "Fixture")
        let saved = WidgetSnapshot.load(from: Harness.file)
        precondition(saved.usage?.claude.first?.fraction == 0.42)
        precondition(saved.usage?.claude.first?.resetsAt == now.addingTimeInterval(60))
        precondition(saved.usage?.codex.first?.fraction == nil)
        precondition(saved.usage?.syncedAt == now)
        let reloads = Harness.reloads
        MobileWidgetSync.update(.init(revision: 2, groups: []), macName: "Fixture")
        precondition(Harness.reloads == reloads)
        precondition(WidgetSnapshot.load(from: Harness.file).usage == saved.usage)
        MobileWidgetSync.updateUsage(.init(claude: [], codex: [.init(label: "5-hour", fraction: 0.3, resetsAt: nil)]), at: now.addingTimeInterval(60))
        precondition(Harness.reloads == reloads + 1)
        precondition(WidgetSnapshot.load(from: Harness.file).usage?.codex.first?.fraction == 0.3)
        let oldUsage = try decoder.decode(WidgetSnapshot.Usage.self, from: Data(#"{"syncedAt":"2026-11-07T12:00:00Z","claude":[],"codex":[]}"#.utf8))
        precondition(oldUsage.proxyAccounts == nil && oldUsage.proxyChecked == nil && oldUsage.proxyRefreshing == nil)
        // EasyCLIProxy is gone (2026-12-09): a snapshot saved with its accounts loses them on
        // the next sync, and the widget shows the limits chats report.
        var withOld = WidgetSnapshot.load(from: Harness.file)
        withOld.usage?.proxyAccounts = [.init(provider: "claude", name: "Old", status: "Available", windows: [])]
        withOld.usage?.proxyChecked = now
        precondition(withOld.save(to: Harness.file))
        MobileWidgetSync.updateUsage(.init(claude: [.init(label: "5-hour", fraction: 0.2, resetsAt: nil)], codex: []), at: now.addingTimeInterval(90))
        let direct = WidgetSnapshot.load(from: Harness.file).usage!
        precondition(direct.proxyAccounts == nil && direct.proxyChecked == nil && direct.claude.first?.fraction == 0.2, "no proxy accounts after a sync")
        MobileWidgetSync.debounceInterval = 0
        MobileWidgetSync.clear()
        precondition(WidgetSnapshot.load(from: Harness.file).usage == nil)
        print("PASS widget usage cache: the chats own limits, legacy decode, old proxy accounts dropped, timestamps and cleanup")
        precondition(WidgetSnapshot.load(from: Harness.file).macName.isEmpty)
        MobileWidgetSync.refresh()
        precondition(WidgetSnapshot.load(from: Harness.file).usage == nil)
        print("PASS: legacy snapshots, percentages, missing/expired limits, atomic persistence, unchanged snapshots, usage-only reloads, chat refresh retention and pairing cleanup")
    }
}
