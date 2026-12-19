import Foundation

@main struct TranscriptCacheTests {
    static func item(_ kind: Companion.Item.Kind, _ text: String, queued: Bool = false, pending: Bool = false) -> Companion.Item {
        .init(id: UUID(), kind: kind, text: text, isStreaming: false, isCommentary: false,
              isPending: pending, attachments: [], isQueued: queued)
    }

    static func main() throws {
        let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CHATTERBOX_TEST_TRANSCRIPT_CACHE"]!)
        precondition(folder.path.contains("mobile-transcript-cache."))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let legacy = try Companion.decoder.decode(Companion.ChatList.self, from: Data(#"{"revision":1,"groups":[]}"#.utf8))
        precondition(legacy.viewIcons == nil && legacy.modelColors == nil)
        let malformed = try Companion.decoder.decode(Companion.ChatList.self, from: Data(##"{"revision":2,"groups":[],"modelColors":{"choices":{"claude":{"value":"#invalid","changed":10}}}}"##.utf8))
        precondition(malformed.modelColors == nil)
        let suite = "colors-merge-" + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        defaults.set("pink",forKey:"readerClaudeColor")
        var mac = Companion.ModelColors.initial(defaults,desktop:true)
        defaults.set("#D97757",forKey:"readerClaudeColor")
        defaults.set("#10A37F",forKey:"readerBedrockColor")
        defaults.set("teal",forKey:"readerQueuedColor")
        var phone = Companion.ModelColors.initial(defaults,desktop:false)
        let first = mac.merging(phone)
        precondition(first.value("claude")=="pink" && first.value("bedrock")=="#10A37F")
        precondition(first.choices.count==2 && first == phone.merging(mac))
        phone.edit(["gemini":"purple","queued":"pink","codex":"#oops"],at:100)
        mac.edit(["claude":"#D97757","codex":"#FF22A1"],at:101)
        let merged=mac.merging(phone)
        precondition(merged == phone.merging(mac) && merged == merged.merging(first))
        precondition(merged.value("claude")=="#D97757" && merged.value("codex")=="#FF22A1" && merged.value("gemini")=="purple")
        merged.display(in:defaults)
        precondition(defaults.string(forKey:"readerQueuedColor")=="teal")
        print("PASS color migration, merging, reset, filtering, stale replies and old Macs")
        let selection = ["hubs":"square.grid.2x2","agents":"person.2"]
        let cache = MobileTranscriptCache()
        cache.saveList(.init(revision: 2, groups: [], viewIcons: selection))
        MobileTranscriptCache.flush()
        precondition(cache.loadList()?.viewIcons == selection)
        cache.saveList(.init(revision: 3, groups: [], viewIcons: [:]))
        MobileTranscriptCache.flush()
        precondition(cache.loadList()?.viewIcons == [:])
        print("PASS offline icons, reset and old Mac responses")
        let base = #"{"revision":1,"summary":{"id":"11111111-1111-1111-1111-111111111111","title":"Chat","backend":"codex","isRunning":false,"isWaitingOnYou":false,"updatedAt":"2026-10-02T00:00:00Z"},"settings":"Codex","items":[],"earlierCount":7}"#
        var detail = try Companion.decoder.decode(Companion.ChatDetail.self, from: Data(base.utf8))
        let id = detail.summary.id
        let file = folder.appendingPathComponent(id.uuidString + ".json")
        let pending = item(.approval, "approval", pending: true)
        let queued = item(.user, "queued", queued: true)
        let recent = [item(.user,"two"),item(.tool,"tool"),item(.assistant,"answer two"),item(.user,"three"),item(.thought,"progress"),queued]
        detail.items = [item(.user,"one"),pending,item(.assistant,"old answer")] + recent
        let compact = detail.keepingRecentTurns()
        precondition(compact.items == [pending] + recent && compact.earlierCount == 9)
        precondition(compact.keepingRecentTurns().items == compact.items)
        precondition(detail.keepingRecentTurns(4).items == detail.items)
        print("PASS pending actions, tools, queued prompts and an in-progress turn")
        try Companion.encoder.encode(detail).write(to: file)
        precondition(cache.load(id)?.items == compact.items)
        let studio = MobileTranscriptCache(hostID: UUID())
        precondition(studio.load(id) == nil && studio.loadList() == nil)
        studio.save(detail)
        studio.saveList(.init(revision: 9, groups: []))
        MobileTranscriptCache.flush()
        precondition(studio.load(id)?.items == compact.items && studio.loadList()?.revision == 9)
        studio.clear()
        MobileTranscriptCache.flush()
        precondition(studio.load(id) == nil && cache.load(id) != nil && cache.loadList()?.revision == 3)
        cache.compactExistingTranscripts()
        MobileTranscriptCache.flush()
        func disk() throws -> Companion.ChatDetail {
            try Companion.decoder.decode(Companion.ChatDetail.self, from: Data(contentsOf: file))
        }
        let migrated = try disk()
        precondition(migrated.items == compact.items && migrated.earlierCount == 9)
        detail.items.append(item(.assistant, "new reply"))
        cache.save(detail)
        MobileTranscriptCache.flush()
        let saved = try disk()
        precondition(saved.items == detail.keepingRecentTurns().items && saved.earlierCount == 9)
        precondition(detail.items.count == 10 && detail.earlierCount == 7)
        detail.items = [item(.assistant, "one"),item(.assistant,"two"),item(.assistant,"three")]
        precondition(detail.keepingRecentTurns().items.map(\.text) == ["two","three"])
        print("PASS old caches migrated, disk saves bounded, original unchanged, reply-only history bounded")
    }
}
