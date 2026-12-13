@testable import ChatterboxTestEngine
import AppKit
import CryptoKit
import SwiftUI
import ScreenCaptureKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
setbuf(stdout,nil)
@MainActor func run() async throws {
    let root = RuntimePaths.data
    precondition(root.path.hasPrefix("/tmp/chatterbox-async-questions."))
    let device = CompanionServer.Device(name: "Duo fixture", tokenHash: SHA256.hash(data: Data("fixture".utf8)).map { String(format:"%02x",$0) }.joined())
    UserDefaults.standard.setVolatileDomain([
        "codexPath":root.appendingPathComponent("provider.py").path,
        "companionEnabled":true,"companionDevices":try JSONEncoder().encode([device]),
        "mobilePushEnabled":false,"notifyNeeds":false,"notifyFinished":false,"nextStepsEnabled":false
    ], forName: UserDefaults.argumentDomain)
    CodexAppServer.shared.resume([])
    let model = AppModel()
    let api = CompanionServer.shared
    api.model = model
    var record = ConversationRecord(title:"Dev questions",model:"fixture",effort:"medium",personality:.neutral)
    let project = root.appendingPathComponent("Chatterbox")
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    record.projectFolder = project.path
    record.projectNickname = "Chatterbox"
    record.activeBackend = .codex
    record.codex = CodexSettings(threadId:"dev",folder:root.path,canEdit:false,mode:"readOnly")
    record.items = [.init(kind:.user,text:"Change where finished conversations open.")]
    let chat = model.insertSession(record)
    chat.isRunning = true
    chat.codexTurnID = "active"
    chat.codexRegisterHandler("dev")
    let server = chat.codexServer
    func events(_ events: [JSON]) async throws {
        _ = try await server.request("fixture/emit",["events":.array(events)],timeout:.seconds(8))
    }
    func event(_ item: JSON, _ method: String = "item/completed", turn: String = "active") -> JSON {
        ["method":.string(method),"params":["threadId":"dev","turnId":.string(turn),"item":item]]
    }
    func question(_ id: String) -> JSON {
        ["type":"agentMessage","delivery":"async","id":.string(id),"phase":"final_answer",
         "text":"Which devices?\n- Both Mac and iPhone/Duo\n- iPhone/Duo only\n- Mac only",
         "questions":[["title":"Which devices should open finished threads at the response?",
                       "options":["Both Mac and iPhone/Duo","iPhone/Duo only","Mac only"]]]]
    }
    func sendPhone(_ item: UUID, _ answers: [String:[String]]?) throws -> Companion.ChatDetail {
        let req = HTTPRequest(method:"POST",path:"/v1/chats/\(chat.id)/answers/\(item)",query:[:],
                              headers:[Companion.tokenHeader.lowercased():"fixture"],
                              body:try Companion.encoder.encode(Companion.AnswersRequest(answers:answers)))
        let response = api.respond(to:req)
        precondition(response.status == 200,"phone answer status \(response.status)")
        return try Companion.decoder.decode(Companion.ChatDetail.self,from:response.body)
    }
    func history() async throws -> [JSON] {
        try await server.request("fixture/history",[:])["sent"]?.array ?? []
    }
    let first = question("call_1")
    try await events([event(first,"item/started"),event(first),event(first)])
    let card = chat.items.last!
    precondition(chat.items.count == 2 && card.kind == .questions && card.asyncQuestion?.state == .open)
    precondition(!chat.isWaitingOnYou && chat.pendingRequests.isEmpty && chat.isRunning && chat.codexTurnMessageItems.isEmpty)
    precondition(card.questions?.first?.options.map(\.label) == ["Both Mac and iPhone/Duo","iPhone/Duo only","Mac only"])
    let key = card.questions![0].id
    let panel = NSWindow(contentRect:NSRect(x:40,y:80,width:940,height:760),styleMask:[.titled],backing:.buffered,defer:false)
    panel.isReleasedWhenClosed = false
    panel.appearance = NSAppearance(named:.darkAqua)
    let host = NSHostingView(rootView:ChatView(session:chat).environment(model).environment(\.colorScheme,.dark))
    panel.contentView=host; panel.orderFrontRegardless()
    func snap(_ file: String) async throws {
        try await Task.sleep(for:.milliseconds(600))
        if #available(macOS 14.4, *) {
            let target = try await SCShareableContent.currentProcess.windows.first { $0.windowID == CGWindowID(panel.windowNumber) }!
            let config = SCStreamConfiguration()
            config.width = Int(panel.frame.width); config.height = Int(panel.frame.height)
            config.ignoreShadowsSingleWindow = true
            let image = try await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(desktopIndependentWindow:target),configuration:config)
            try NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:])!.write(to:root.appendingPathComponent(file))
        }
    }
    try await snap("mac-question.png")
    if ProcessInfo.processInfo.environment["ASYNC_DUO"] != nil {
        api.start()
        for _ in 0..<200 where !api.isRunning { try await Task.sleep(for:.milliseconds(30)) }
        precondition(api.isRunning)
        try "\(api.pairingCode) \(chat.id.uuidString)\n".write(to:root.appendingPathComponent("pair"), atomically:true, encoding:.utf8)
        for _ in 0..<1200 where chat.items.last?.asyncQuestion?.state != .answered {
            try await Task.sleep(for:.milliseconds(100))
        }
        precondition(chat.items.last?.answers?[key] == ["Mac only"] && chat.items.last?.asyncQuestion?.state == .answered)
        try await snap("mac-answered.png")
        let received = try await history()
        precondition(received.count == 1 && received.first?["expectedTurnId"]?.string == "active")
        print("PASS the paired phone answered once and the Mac received the same answer")
        try await Task.sleep(for:.seconds(6))
        api.stop()
        server.terminate()
        return
    }
    let phone = try sendPhone(card.id,[key:["Mac only"]])
    precondition(phone.items.last?.asyncQuestionState == .sending && phone.items.last?.isPending == false)
    chat.answerQuestions(card.id,answers:[key:["iPhone/Duo only"]])
    _ = try sendPhone(card.id,nil)
    try await snap("mac-answered.png")
    let sent = try await history()
    precondition(sent.count == 1 && sent[0]["expectedTurnId"]?.string == "active" && sent[0]["clientUserMessageId"]?.string == card.id.uuidString)
    precondition(sent[0]["input"]?.array?.first?["text"]?.string?.contains("Answer: Mac only") == true)
    let duplicate = try sendPhone(card.id,[key:["unexpected"]])
    precondition(duplicate.items.last?.answers?[key] == ["Mac only"] && duplicate.items.last?.asyncQuestionState == .answered)
    chat.codexItems = [:]
    try await events([event(["type":"agentMessage","id":"call_1","text":""],"item/started"),event(first)])
    precondition(chat.items.count == 2 && chat.items.last?.id == card.id)
    print("PASS one acknowledged answer across phone, Mac and replay, no waiting or duplicate text")
    try await events([event(["type":"agentMessage","id":"plain","text":"Which?\n- One\n- Two","phase":"final_answer"])])
    precondition(chat.items.last?.kind == .assistant)
    let late: JSON = ["type":"agentMessage","id":"late","text":""]
    try await events([event(late,"item/started"),event(question("late"))])
    precondition(chat.items.last?.kind == .questions && !chat.codexTurnMessageItems.contains(chat.items.last!.id))
    chat.answerQuestions(chat.items.last!.id,answers:nil)
    precondition(chat.items.last?.asyncQuestion?.state == .dismissed)
    try await events([event(question("silent"))])
    let silent = chat.items.last!
    try await events([["method":"turn/completed","params":["threadId":"dev","turn":["id":"active","status":"completed"]]]])
    precondition(chat.items.first(where:{$0.id == silent.id})?.asyncQuestion?.state == .ended)
    chat.isRunning=true; chat.codexTurnID="lost"
    _ = try sendPhone(silent.id,[silent.questions![0].id:["Late tap"]])
    let before = try await history()
    precondition(before.count == 1 && chat.queuedItems.isEmpty)
    print("PASS completion only, delayed metadata, ordinary lists, dismissal, silence and late tap")
    let multi: JSON = ["type":"agentMessage","id":"two","delivery":"async","questions":[["title":"One?"],["title":"Two?","options":["Yes","No"]]]]
    try await events([event(multi,turn:"lost")])
    let many = chat.items.last!
    let keys = many.questions!.map(\.id)
    chat.answerQuestions(many.id,answers:[keys[0]:["One"]])
    precondition(chat.items.last?.asyncQuestion?.state == .open)
    chat.answerQuestions(many.id,answers:[keys[0]:["Free text"],keys[1]:["Yes"]])
    for _ in 0..<100 where chat.items.last?.asyncQuestion?.state != .answered { try await Task.sleep(for:.milliseconds(30)) }
    precondition(chat.items.last?.asyncQuestion?.state == .answered)
    let all = try await history()
    precondition(all.count == 2 && all.last?["input"]?.array?.first?["text"]?.string?.contains("Free text") == true)
    let copy = try JSONDecoder().decode(DisplayItem.self,from:JSONEncoder().encode(chat.items.last!))
    precondition(copy == chat.items.last)
    print("PASS free text, multiple questions, durable state and matching history after lost acknowledgement")
    chat.updateItem(many.id) { $0.asyncQuestion?.state = .uncertain }
    let echo: JSON = ["type":"userMessage","id":"echo","clientId":.string(many.id.uuidString)]
    try await events([event(echo,turn:"unrelated")])
    precondition(chat.items.last?.asyncQuestion?.state == .uncertain)
    try await events([event(echo,turn:"lost")])
    precondition(chat.items.last?.asyncQuestion?.state == .answered)
    print("PASS a replayed user event confirms only its own turn")
    panel.orderOut(nil)
    server.terminate()
}
Task { do { try await run(); exit(0) } catch { print("FAIL",error); exit(1) } }
app.run()
