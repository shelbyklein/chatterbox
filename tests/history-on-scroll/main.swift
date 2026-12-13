@testable import Chatterbox
import AppKit
import SwiftUI
import ScreenCaptureKit
// A long chat opens with only its newest rows and loads earlier ones only on a click;
// and a chat's "waiting on you" check follows questions and approvals as they're answered,
// added, or moved by a row inserted before them; and a chat's thumbnail stays when the part
// of the chat the app holds has no image in it.
let app=NSApplication.shared
app.setActivationPolicy(.accessory)
var failures=0
func check(_ ok:Bool,_ what:String) { print((ok ? "PASS " : "FAIL ")+what); if !ok { failures+=1 } }
@MainActor func run() async throws {
    let model=AppModel()
    // Waiting-on-you follows its rows.
    var waiting=ConversationRecord(model:"opus",effort:"medium",personality:.pragmatic)
    waiting.title="Waiting"
    waiting.items=(0..<50).map { DisplayItem(kind: $0 % 2 == 0 ? .user : .assistant, text:"Row \($0)") }
    let w=model.insertSession(waiting)
    check(!w.isWaitingOnYou,"no request, not waiting")
    let question=DisplayItem(kind:.questions,text:"Choose",approvalState:.pending)
    w.record.items.append(question)
    check(w.isWaitingOnYou && w.pendingRequests.map(\.id)==[question.id],"a new question waits")
    w.record.items.insert(DisplayItem(kind:.user,text:"Inserted"),at:3)
    check(w.pendingRequests.map(\.id)==[question.id],"a row inserted earlier doesn't lose the question")
    let index=w.record.items.firstIndex { $0.id==question.id }!
    w.record.items[index].approvalState = .approved
    check(!w.isWaitingOnYou,"an answered question stops waiting")
    w.record.items.removeLast()
    w.record.items.append(DisplayItem(kind:.approval,text:"Approve",approvalState:.pending))
    check(w.isWaitingOnYou,"a replaced last row is seen")
    w.record.items=[]
    check(!w.isWaitingOnYou,"a cleared chat isn't waiting")

    // A message sent through the service shows at once, until the service's row replaces it.
    var sent=ConversationRecord(model:"opus",effort:"medium",personality:.pragmatic);sent.title="Sent"
    let q=model.insertSession(sent)
    var commands:[String]=[]
    q.remoteCommand={ op,_ in commands.append(op) }
    q.send("  Make the logo bigger  ")
    check(commands==["send"] && q.items.last?.text=="Make the logo bigger" && q.items.last?.kind == .user,"a sent message shows at once")
    q.send("Make the logo bigger")
    check(q.items.filter { $0.text=="Make the logo bigger" }.count==2,"the same text sent twice shows twice")
    var fromService=q.record;fromService.items=[]           // a refresh from before the service added them
    q.record=fromService;q.keepSentEchoes()
    check(q.items.filter { $0.text=="Make the logo bigger" }.count==2,"an earlier refresh doesn't drop them")
    fromService.items=[DisplayItem(kind:.user,text:"Make the logo bigger")]
    q.record=fromService;q.keepSentEchoes()
    check(q.items.filter { $0.text=="Make the logo bigger" }.count==2 && q.sentEchoes.count==1,"the service's first row replaces the first, the second still shows")
    fromService.items.append(DisplayItem(kind:.user,text:"Make the logo bigger"))
    q.record=fromService;q.keepSentEchoes()
    check(q.items.count==2 && q.sentEchoes.isEmpty,"both replaced, none doubled")
    q.send("!ls")
    check(q.items.count==2,"a ! command isn't shown as a message")

    // A thumbnail is remembered past the rows that held it.
    let png=URL(fileURLWithPath:ProcessInfo.processInfo.environment["CHATTERBOX_DATA_DIR"]!).appendingPathComponent("shot.png")
    let rep=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:4,pixelsHigh:4,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    try rep.representation(using:.png,properties:[:])!.write(to:png)
    var pictured=ConversationRecord(model:"opus",effort:"medium",personality:.pragmatic)
    pictured.title="Pictured"
    var withImage=DisplayItem(kind:.user,text:"Here")
    withImage.attachments=[Attachment(name:"shot.png",path:png.path,mediaType:"image/png",kind:.image)]
    pictured.items=[withImage]
    let p=model.insertSession(pictured)
    check(p.latestThumbnailURL()?.path==png.path,"the image is found")
    p.record.items=[DisplayItem(kind:.assistant,text:"Only the newest rows, no image")]
    check(p.latestThumbnailURL()?.path==png.path,"the thumbnail stays when the held rows have no image")
    try FileManager.default.removeItem(at:png)
    p.record.items.append(DisplayItem(kind:.user,text:"Later"))
    check(p.latestThumbnailURL()==nil,"a deleted image's thumbnail goes")

    // Turn detection, mid-turn initial alignment, and allTurns with daemon slicing.
    var autoItem = DisplayItem(kind: .user, text: "Sidequest finished")
    autoItem.automatic = true
    var queuedItem = DisplayItem(kind: .user, text: "Queued prompt")
    queuedItem.queued = true
    let realPrompt1 = DisplayItem(kind: .user, text: "First real prompt")
    let reply1 = DisplayItem(kind: .assistant, text: "First reply")
    let realPrompt2 = DisplayItem(kind: .user, text: "Second real prompt")
    let reply2 = DisplayItem(kind: .assistant, text: "Second reply")
    let mixedItems = [realPrompt1, reply1, autoItem, DisplayItem(kind: .assistant, text: "Auto reply"), realPrompt2, reply2, queuedItem]
    let turnsFull = RuntimeTurnSummary.turns(in: mixedItems)
    check(turnsFull.map(\.id) == [realPrompt1.id, realPrompt2.id], "turns skips automatic and queued user rows")
    check(TranscriptPaging.previousTurnStart(in: mixedItems, before: 4) == 0, "previousTurnStart skips automatic rows back to real user prompt")
    // Mid-turn tail slice from daemon (transcriptStart > 0): no fake non-user turn, and initial page snaps to real prompt.
    let midTurnSlice = [DisplayItem(kind: .tool, text: "read_file"), reply1, realPrompt2, reply2]
    let slicedTurns = RuntimeTurnSummary.turns(in: midTurnSlice, includeLeadingNonUser: false)
    check(slicedTurns.map(\.id) == [realPrompt2.id], "sliced turns does not invent a turn from leading tool/reply")
    let paging = TranscriptPaging(showThinking: false, groupSteps: true, isRunning: false)
    let aligned = paging.turnAlignedInitialPage(midTurnSlice, limit: 12, hasEarlierHistory: true)
    check(aligned.start == 2 && aligned.hasEarlier, "turnAlignedInitialPage snaps forward past severed mid-turn tail when earlier history exists")
    // When a brand-new prompt is sent with no final reply yet, never snap forward and wipe the previous response.
    let sentOverMidTurn = [DisplayItem(kind: .tool, text: "read_file"), reply1, DisplayItem(kind: .user, text: "Thanks!")]
    let keptOverMidTurn = paging.turnAlignedInitialPage(sentOverMidTurn, limit: 12, hasEarlierHistory: true)
    check(keptOverMidTurn.start == 1 && keptOverMidTurn.rows.count == 2,
          "turnAlignedInitialPage keeps previous response on-screen when new prompt has no reply yet (start \(keptOverMidTurn.start))")
    var longPrevItems: [DisplayItem] = [DisplayItem(kind: .user, text: "Old turn"), DisplayItem(kind: .assistant, text: "Old reply", phase: .final)]
    let bigPrompt = DisplayItem(kind: .user, text: "Big previous turn")
    longPrevItems.append(bigPrompt)
    for i in 0..<15 { longPrevItems.append(DisplayItem(kind: .assistant, text: "Step reply \(i)", phase: .final)) }
    longPrevItems.append(DisplayItem(kind: .user, text: "Thanks!"))
    let keptPrevTurn = paging.turnAlignedInitialPage(longPrevItems, limit: 12, hasEarlierHistory: false)
    check(keptPrevTurn.start == 2, "turnAlignedInitialPage keeps previous turn above newly sent prompt instead of wiping it (start \(keptPrevTurn.start))")
    var slicedRecord = ConversationRecord(model: "opus", effort: "medium", personality: .pragmatic)
    slicedRecord.items = midTurnSlice
    let slicedSession = model.insertSession(slicedRecord)
    slicedSession.transcriptStart = 100
    slicedSession.transcriptTurns = [
        RuntimeTurnSummary(id: realPrompt1.id, index: 98, preview: "First real prompt", timestamp: nil),
        RuntimeTurnSummary(id: realPrompt2.id, index: 102, preview: "Second real prompt", timestamp: nil),
    ]
    check(slicedSession.allTurns.map(\.id) == [realPrompt1.id, realPrompt2.id], "allTurns combines earlier daemon turns and live slice without fake turns")

    let result = DisplayItem(kind: .assistant, text: "The final reply")
    let completed = [DisplayItem(kind: .user, text: "Generate"),
                     DisplayItem(kind: .assistant, text: "Checking", phase: .commentary),
                     result, DisplayItem(kind: .image), DisplayItem(kind: .notice, text: "Saved"),
                     DisplayItem(kind: .user, text: "Queued", queued: true)]
    check(TranscriptPaging.finalReplyID(in: completed) == result.id, "files, notices and queued drafts stay below the answer")
    check(TranscriptPaging.finalReplyID(in: completed + [DisplayItem(kind: .user, text: "New prompt"),
          DisplayItem(kind: .assistant, text: "Starting", phase: .commentary)]) == nil, "an unfinished turn cannot target a previous reply")

    func captureHistory(_ window: NSWindow, suffix: String = "") async throws {
        if #available(macOS 14.4, *), let path = ProcessInfo.processInfo.environment["HISTORY_CAPTURE"] {
            let target = try await SCShareableContent.currentProcess.windows.first { $0.windowID == CGWindowID(window.windowNumber) }!
            let config = SCStreamConfiguration(); config.width = 900; config.height = 800; config.ignoreShadowsSingleWindow = true
            let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: target), configuration: config)
            try NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:path.replacingOccurrences(of: ".png", with: suffix + ".png")))
        }
    }

    // Reaching the top waits for an explicit click, even with a full legacy transcript.
    var long=ConversationRecord(model:"opus",effort:"medium",personality:.pragmatic)
    long.title="Long chat"
    long.items=(0..<400).map { i in
        i % 2 == 0 ? DisplayItem(kind:.user,text:"Question \(i)") : DisplayItem(kind:.assistant,text:"Answer \(i): "+String(repeating:"Some words in a paragraph. ",count:6))
    }
    long.items.append(DisplayItem(kind: .notice, text: "Report saved"))
    let session=model.insertSession(long)
    let window=NSWindow(contentRect:NSRect(x:40,y:60,width:900,height:800),styleMask:[.titled],backing:.buffered,defer:false);window.isReleasedWhenClosed=false
    let host=NSHostingView(rootView:ChatView(session:session).environment(model))
    window.contentView=host;window.orderFrontRegardless()
    func all(_ v:NSView)->[NSScrollView]{ (v as? NSScrollView).map{[$0]} ?? [] + v.subviews.flatMap(all) }
    // The transcript: the scroll view with the tallest content.
    func find(_ v:NSView)->NSScrollView?{ all(v).max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) } }
    func clickWindow(_ point: NSPoint) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
            window.sendEvent(event)
        }
    }
    try await Task.sleep(for:.seconds(1.5))
    guard let scroll=find(host) else { check(false,"transcript scroll view found"); exit(1) }
    // A short answer fills the remaining viewport. Exclude that flexible
    // space when checking for unrequested history while the composer sizes.
    let initialRange=scroll.documentView!.frame.height-scroll.contentView.bounds.height
    try await Task.sleep(for:.seconds(1))
    let opened=scroll.documentView!.frame.height
    check(abs(opened-scroll.contentView.bounds.height-initialRange)<1,"history doesn't grow on its own after opening (\(Int(opened)) pt)")
    try await captureHistory(window, suffix: "-reply")
    let shortTop = scroll.contentView.bounds.minY
    var tall = long
    tall.id = UUID()
    tall.items[tall.items.count - 2].text += String(repeating: "\n\nMore of the answer.", count: 40)
    let tallSession = model.insertSession(tall)
    tallSession.transcriptLoaded = false
    let tallWindow = NSWindow(contentRect: window.contentRect(forFrameRect:window.frame), styleMask:[.titled], backing:.buffered, defer:false)
    tallWindow.isReleasedWhenClosed = false
    let tallHost = NSHostingView(rootView:ChatView(session:tallSession).environment(model))
    tallWindow.contentView = tallHost
    tallWindow.orderFrontRegardless()
    try await Task.sleep(for:.milliseconds(400))
    tallSession.transcriptLoaded = true
    try await Task.sleep(for:.seconds(1))
    let tallScroll = find(tallHost)!
    let tallTop = tallScroll.contentView.bounds.minY
    check(shortTop > 40 && abs(shortTop - tallTop) < 4 && tallScroll.documentView!.frame.height > tallScroll.contentView.bounds.maxY + 100,
          "short and delayed long replies start at the same line (\(shortTop), \(tallTop)) with more below")
    try await captureHistory(tallWindow, suffix: "-long-reply")
    tallWindow.orderOut(nil)
    let atBottom=scroll.contentView.bounds.maxY >= scroll.documentView!.frame.height-44
    check(atBottom,"opens at the newest message (visible \(Int(scroll.contentView.bounds.minY))–\(Int(scroll.contentView.bounds.maxY)) of \(Int(scroll.documentView!.frame.height)), flipped \(scroll.documentView!.isFlipped), insets \(scroll.contentInsets))")
    scroll.contentView.scroll(to:.zero);scroll.reflectScrolledClipView(scroll.contentView)
    try await Task.sleep(for:.seconds(1.5))
    let grown=scroll.documentView!.frame.height
    check(abs(grown-opened)<1,"scrolling to the top doesn't load older rows (\(Int(opened)) → \(Int(grown)) pt)")
    // Clicking "Load earlier messages" loads back one full user prompt + reply and keeps the top in view.
    let point = scroll.documentView!.convert(NSPoint(x:scroll.documentView!.bounds.midX,y:34),to:nil)
    clickWindow(point)
    try await Task.sleep(for:.seconds(1))
    let expanded = scroll.documentView!.frame.height
    check(expanded>opened+60 && expanded<opened+400,"one click reveals one earlier user prompt + reply (\(Int(opened)) → \(Int(expanded)) pt)")
    check(scroll.contentView.bounds.minY < 60,"loading earlier stays at the top showing the newly loaded prompt (minY \(Int(scroll.contentView.bounds.minY)))")
    scroll.contentView.scroll(to:.zero);scroll.reflectScrolledClipView(scroll.contentView)
    try await Task.sleep(for:.seconds(1))
    check(abs(scroll.documentView!.frame.height-expanded)<1,"reaching the top again waits for another click")
    // Scroll back to the bottom, then click an unloaded earlier dot on the left TurnDotsRail:
    // it must expand the transcript back to that prompt AND scroll up to it (not stay at bottom).
    let bottomY = max(0, scroll.documentView!.frame.height - scroll.contentView.bounds.height)
    scroll.contentView.scroll(to: NSPoint(x: 0, y: bottomY)); scroll.reflectScrolledClipView(scroll.contentView)
    try await Task.sleep(for: .milliseconds(400))
    let beforeRailHeight = scroll.documentView!.frame.height
    let scrollFrameInWin = scroll.convert(scroll.bounds, to: nil)
    // Click near the middle-bottom of the left turn rail (x = left edge + 14pt, y = midY of scroll view).
    let railPoint = NSPoint(x: scrollFrameInWin.minX + 14, y: scrollFrameInWin.midY)
    clickWindow(railPoint)
    try await Task.sleep(for: .seconds(1))
    let afterRailHeight = scroll.documentView!.frame.height
    let afterRailMinY = scroll.contentView.bounds.minY
    check(afterRailHeight > beforeRailHeight + 500, "clicking an earlier turn dot loads turns back to it (\(Int(beforeRailHeight)) → \(Int(afterRailHeight)) pt)")
    check(afterRailMinY < 120, "clicking an earlier turn dot scrolls to that prompt at the top (minY \(Int(afterRailMinY)) of \(Int(afterRailHeight)))")
    try await captureHistory(window)
    // At the newest message, the agent starting (typing dots) keeps the bottom in view.
    let doc=scroll.documentView!
    scroll.contentView.scroll(to:NSPoint(x:0,y:max(0,doc.frame.height-scroll.contentView.bounds.height)));scroll.reflectScrolledClipView(scroll.contentView)
    try await Task.sleep(for:.seconds(1))
    // As sending does: the message, then the agent starting.
    session.record.items.append(DisplayItem(kind:.user,text:"One more thing"))
    try await Task.sleep(for:.seconds(1))
    session.isRunning=true
    try await Task.sleep(for:.seconds(1.5))
    let gap=doc.frame.height-scroll.contentView.bounds.maxY
    check(gap<4,"the typing dots stay in view when the agent starts (\(Int(gap)) pt below)")
    session.isRunning=false
    // Sending a new prompt in a live ChatView must NEVER wipe the previous response off-screen,
    // even when the previous turn was taller than firstRows and the user never clicked "Load earlier".
    var sendRecord = ConversationRecord(model: "opus", effort: "medium", personality: .pragmatic)
    sendRecord.title = "Keep last response"
    sendRecord.items = [DisplayItem(kind: .user, text: "Older"), DisplayItem(kind: .assistant, text: "Older reply", phase: .final),
                        DisplayItem(kind: .user, text: "Split the view files")]
        + (0..<14).map { DisplayItem(kind: .assistant, text: "Detailed report section \($0) with enough text to span lines.", phase: .final) }
    sendRecord.items.append(DisplayItem(kind: .assistant, text: String(repeating: "Long report paragraph.\n\n", count: 35)))
    let sendSession = model.insertSession(sendRecord)
    let sendWindow = NSWindow(contentRect: NSRect(x: 40, y: 60, width: 900, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
    sendWindow.isReleasedWhenClosed = false
    let sendHost = NSHostingView(rootView: ChatView(session: sendSession).environment(model))
    sendWindow.contentView = sendHost; sendWindow.orderFrontRegardless()
    try await Task.sleep(for: .seconds(1))
    let sendScroll = find(sendHost)!
    let beforeSendHeight = sendScroll.documentView!.frame.height
    sendSession.record.items.append(DisplayItem(kind: .user, text: "Thanks!"))
    sendSession.record.items.append(DisplayItem(kind: .assistant, text: "You're welcome!", phase: .final))
    try await Task.sleep(for: .seconds(1))
    let afterSendHeight = sendScroll.documentView!.frame.height
    check(afterSendHeight > beforeSendHeight, "sending a new prompt keeps the previous response on-screen (\(Int(beforeSendHeight)) → \(Int(afterSendHeight)) pt)")
    sendWindow.orderOut(nil)

    window.orderOut(nil)
    print(failures==0 ? "PASS explicit history loading" : "FAIL \(failures) checks")
    exit(failures==0 ? 0 : 1)
}
Task { @MainActor in do {try await run()} catch {print(error);exit(1)} }
app.run()
