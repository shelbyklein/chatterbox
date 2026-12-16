import AppKit
import SwiftUI

// What a turn made, shown under its reply (TurnOutputs; Shelby, November 24): media changed
// while it ran, web media it linked (copied locally), on the Mac and in what the phone gets.

var failures = 0
func check(_ ok: Bool, _ what: String) { print((ok ? "PASS: " : "FAIL: ") + what); if !ok { failures += 1 } }

/// Web files, served without a network.
final class StubWeb: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "media.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = request.url?.path ?? ""
        let (type, body): (String, Data) = path.hasSuffix(".png") || path.contains("render")
            ? ("image/png", png()) : path.hasSuffix(".pdf") ? ("application/pdf", Data("%PDF-1.4\n".utf8)) : ("text/html", Data("<html>".utf8))
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": type])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

func png(_ color: NSColor = .systemPink) -> Data {
    let image = NSImage(size: NSSize(width: 64, height: 40)); image.lockFocus(); color.setFill(); NSRect(x: 0, y: 0, width: 64, height: 40).fill(); image.unlockFocus()
    return NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!
}

@MainActor func run() async throws {
    URLProtocol.registerClass(StubWeb.self)
    let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("turn-outputs-\(UUID().uuidString)")
    let fm = FileManager.default
    try fm.createDirectory(at: root.appendingPathComponent("out/deep/er/still/deeper"), withIntermediateDirectories: true)
    try fm.createDirectory(at: root.appendingPathComponent("node_modules"), withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let old = Date().addingTimeInterval(-3600)
    func write(_ path: String, _ data: Data = png(), date: Date? = nil) throws -> String {
        let url = root.appendingPathComponent(path)
        try data.write(to: url)
        if let date { try fm.setAttributes([.modificationDate: date], ofItemAtPath: url.path) }
        return TurnOutputs.normal(url.path)
    }
    let started = Date().addingTimeInterval(-60)
    _ = try write("before.png", date: old)
    let banner = try write("out/banner.png")
    let proof = try write("out/proof.pdf", Data("%PDF-1.4\n".utf8))
    _ = try write("notes.txt", Data("text".utf8))
    _ = try write("node_modules/icon.png")
    _ = try write("out/deep/er/still/deeper/too-deep.png")

    // The scan: media changed since the turn began, not old files, text, dependencies or too deep.
    let found = TurnOutputs.scan(folders: [root.path], since: started).map(\.path)
    check(Set(found) == [banner, proof], "the scan finds the media changed during the turn, nothing old, plain, in node_modules or too deep: \(found.map { ($0 as NSString).lastPathComponent })")
    // Choosing: only Codex's own per-thread generated images and files this turn explicitly mentioned.
    // Unmentioned files in shared folders (e.g. another session in sandbox or the same Studio) must NEVER bleed in.
    let many = (1...5).map { (path: "/x/other\($0).png", date: Date()) }
    check(TurnOutputs.choose(many + [(banner, Date())], mentioned: "Writing banner.png", generated: nil) == [banner],
          "in a busy folder only what the turn's rows mention is kept")
    check(TurnOutputs.choose([(banner, Date()), (proof, Date())], mentioned: "", generated: nil).isEmpty,
          "unmentioned files modified in a shared folder never bleed into another session")
    check(TurnOutputs.choose([(banner, Date())], mentioned: "Built my-banner.png", generated: nil).isEmpty,
          "partial filename substring does not falsely match an unrelated file")
    check(TurnOutputs.choose(many, mentioned: "", generated: "/x/").count == 5, "Codex's generated images are always kept")
    // Chatterbox's own data directory (Attachments, etc.) is never scanned.
    let appAttachment = RuntimePaths.data.appendingPathComponent("Attachments/test-photo.png")
    try fm.createDirectory(at: appAttachment.deletingLastPathComponent(), withIntermediateDirectories: true)
    try png().write(to: appAttachment)
    check(TurnOutputs.scan(folders: [RuntimePaths.data.path], since: started).isEmpty,
          "Chatterbox data directory (Attachments) is never scanned for turn outputs")

    // Web media: by file name or as a Markdown image; pages aren't.
    let text = "Here it is: https://media.test/out/render?id=4 and ![shot](https://media.test/render?x=1) plus https://media.test/a/poster.png, https://media.test/doc.pdf and https://example.com/page"
    let links = TurnOutputs.webMedia(in: text)
    check(links.map(\.absoluteString) == ["https://media.test/render?x=1", "https://media.test/a/poster.png", "https://media.test/doc.pdf"],
          "web pictures and PDFs are found by name or Markdown image, not pages: \(links)")
    let cache = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("reply-media-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: cache) }
    let copies = await TurnOutputs.download(links + [URL(string: "https://media.test/page.html")!], folder: cache)
    check(copies.count == 3 && copies.allSatisfy { fm.fileExists(atPath: $0) } && copies.first?.hasSuffix(".png") == true && copies.last?.hasSuffix(".pdf") == true,
          "web media are copied locally, a page isn't: \(copies.map { ($0 as NSString).lastPathComponent })")
    let again = await TurnOutputs.download(links, folder: cache)
    check(again == copies, "a copy already kept is reused")

    // At turn end: the final reply gets what the turn made, minus what it names.
    var record = ConversationRecord(model: "default", effort: "", personality: .friendly)
    record.codex = CodexSettings(folder: root.path, canEdit: false, mode: "fullAccess")
    record.activeBackend = .claude
    record.items = [DisplayItem(kind: .user, timestamp: started.addingTimeInterval(1), text: "Make the banner"),
                    DisplayItem(kind: .tool, timestamp: started.addingTimeInterval(2), text: "Writing banner.png"),
                    DisplayItem(kind: .assistant, timestamp: Date(), text: "Done. Proof: `\(proof)` and the render at https://media.test/a/poster.png", phase: .final)]
    let session = ChatSession(record: record)
    do {
        let chat = ChatSession(record: record)
        let guide = try write("out/CONTEXT.md", Data("original\n".utf8))
        chat.trackContextEdit("read", command:"cat out/CONTEXT.md")
        check(chat.contextEdits.pending.isEmpty, "reading a guide cannot claim a concurrent writer’s change")
        chat.finishContextEdit("read", success:true)
        check(ContextEditTracker.shellPaths(#"cp edited.md "Space name/CONTEXT.md""#) == ["Space name/CONTEXT.md"], "quoted Space paths")
        chat.trackContextEdit("noop", paths:[guide])
        chat.finishContextEdit("noop", success:true)
        chat.trackContextEdit("fail", paths:[guide])
        chat.finishContextEdit("fail", success:false)
        chat.finishContextEdit("unrelated", success:true, paths:["OTHER.md","mycontext.md","CONTEXT.md.backup"])
        check(!chat.items.contains(where: \.isContextEdit), "reads, no-op writes, failed tools and similar names stay quiet")
        chat.trackContextEdit("one", command:"/bin/zsh -lc 'printf hello >> out/CONTEXT.md'")
        _ = try write("out/CONTEXT.md",Data("original\nhello\n".utf8))
        chat.finishContextEdit("one",success:true)
        check(chat.items.last?.isContextEdit == true, "verified shell write to relative CONTEXT.md")
        chat.trackContextEdit("two",paths:[guide])
        _ = try write("out/CONTEXT.md",Data("original\nhello\nprivate data\n".utf8))
        chat.finishContextEdit("two",success:true)
        chat.finishContextEdit("two",success:true,paths:[guide])
        let notices = chat.items.filter(\.isContextEdit)
        check(notices.count == 1 && notices[0].text == "CONTEXT.md updated\nout · +2", "one compact summary per file and turn without file contents")
        if let notice = notices.first {
            let phone = CompanionMapper.item(notice)
            check(phone.kind == .notice && phone.detail == ContextEdit.marker && phone.text == notice.text, "mobile receives the context card without its local file key")
            let paging = TranscriptPaging(showThinking:false, groupSteps:true, isRunning:false)
            check(!paging.isStep(notice), "context notices stay out of collapsed tool groups")
            let view = NSHostingView(rootView: ContextEditCard(text:notice.text).padding(16).frame(width:355,alignment:.leading).background(Color(nsColor:.windowBackgroundColor)))
            view.frame.size = view.fittingSize
            view.layoutSubtreeIfNeeded()
            if let bitmap = view.bitmapImageRepForCachingDisplay(in:view.bounds) {
                view.cacheDisplay(in:view.bounds,to:bitmap)
                try bitmap.representation(using:.png,properties:[:])?.write(to: URL(fileURLWithPath:CommandLine.arguments[1]).deletingLastPathComponent().appendingPathComponent("context-notice.png"))
            }
        }
        chat.finishContextEdit("other", success:true, paths:["Elsewhere/context.md"])
        chat.record.items.append(DisplayItem(kind:.user,text:"Another turn"))
        chat.finishContextEdit("later", success:true, paths:[guide])
        check(chat.items.filter(\.isContextEdit).count == 3, "parallel folders and later turns have separate cards")
    }
    session.noteTurnOutputs(since: started)
    let deadline = Date().addingTimeInterval(10)
    while session.record.items.last?.made == nil, Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
    let made = session.record.items.last?.made ?? []
    check(made.contains(banner) && !made.contains(proof) && made.filter { $0.contains("Reply Media") }.count == 1 && Set(made).count == made.count,
          "the reply gets the banner it didn't name and the web render's copy, not the PDF it named: \(made.map { ($0 as NSString).lastPathComponent })")
    let shown = ChatSession.madeFiles(session.record.items.last!, folder: root.path)
    check(shown.images.contains(URL(fileURLWithPath: banner)) && shown.documents.isEmpty, "shown under it: the made pictures, minus what it names")
    // What the phone gets: the made files as attachments it can fetch.
    let finalItem: DisplayItem = session.record.items.last!
    let mapped: Companion.Item = CompanionMapper.item(finalItem, folder: root.path)
    check(mapped.attachments.contains { $0.id == ChatSession.mediaID(banner) && $0.isImage }, "the phone gets the banner as a picture")

    // A text-only turn (no tool/shell calls) in the same shared folder must NOT pick up files made by another chat.
    var chatOnlyRecord = ConversationRecord(model: "default", effort: "", personality: .friendly)
    chatOnlyRecord.codex = CodexSettings(folder: root.path, canEdit: false, mode: "fullAccess")
    chatOnlyRecord.activeBackend = .gemini
    chatOnlyRecord.items = [DisplayItem(kind: .user, timestamp: started.addingTimeInterval(1), text: "I won my match!"),
                            DisplayItem(kind: .assistant, timestamp: Date(), text: "Let's go! Great win!", phase: .final)]
    let chatOnlySession = ChatSession(record: chatOnlyRecord)
    chatOnlySession.noteTurnOutputs(since: started)
    try await Task.sleep(for: .milliseconds(300))
    check((chatOnlySession.record.items.last?.made ?? []).isEmpty,
          "a text-only turn in a shared folder never picks up another session's images or PDFs")

    // Existing Attachment paths in `made` are filtered out by madeFiles.
    var polluted = DisplayItem(kind: .assistant, timestamp: Date(), text: "Reply", phase: .final)
    polluted.made = [appAttachment.path, banner]
    let cleaned = ChatSession.madeFiles(polluted, folder: root.path)
    check(cleaned.images == [URL(fileURLWithPath: banner)], "madeFiles excludes Chatterbox Attachments paths")

    // The strip, rendered.
    let view = MadeThisTurn(images: [URL(fileURLWithPath: banner)], media: [], documents: [URL(fileURLWithPath: proof)])
        .padding(16).frame(width: 560).background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .dark)
    let renderer = ImageRenderer(content: view); renderer.scale = 2
    if let image = renderer.cgImage, CommandLine.arguments.count > 1 {
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
        check(image.height > 100, "the Made this turn strip renders (\(image.width)x\(image.height))")
    } else { check(false, "the strip renders") }
    print(failures == 0 ? "All turn output checks passed" : "\(failures) failed")
    exit(failures == 0 ? 0 : 1)
}

Task { @MainActor in do { try await run() } catch { print("FAIL: \(error)"); exit(1) } }
RunLoop.main.run()
