@testable import ChatterboxTestEngine
import AppKit
import SwiftUI
let app=NSApplication.shared
app.setActivationPolicy(.accessory)
@Observable @MainActor final class Driver { var request=0 }
struct Entry:View {
 let session:ChatSession
 let summary:String
 let driver:Driver
 var body:some View {
  ModelPicker(session:session,selectionPill:true,summary:summary,color:.blue,openRequest:driver.request)
   .font(.caption).padding(20).frame(width:600,height:120)
 }
}
@MainActor func run() async throws {
 let root=ProcessInfo.processInfo.environment["CHATTERBOX_DATA_DIR"]!
 precondition(root.hasPrefix("/tmp/chatterbox-current-model."))
 // Fable 5.2 before Claude Code's picker lists it: added just above Fable 5.1, as its 1M
 // version, renamed; nothing added once Claude Code lists it itself.
 let fable51=ClaudeCodeModel(value:"claude-fable-5-1[1m]",resolvedModel:"claude-fable-5-1[1m]",displayName:"Fable",
  detail:"Fable 5.1 \u{00B7} Most capable for your hardest work",efforts:["low","medium","high","xhigh","max"])
 let opus=ClaudeCodeModel(value:"opus",resolvedModel:"claude-opus-5-5",displayName:"Opus",detail:"Opus 5.5 \u{00B7} Best for everyday",efforts:["low","medium","high"])
 let added=ClaudeModels.addingNewer([opus,fable51])
 precondition(added.map(\.value)==["opus","claude-fable-5-2[1m]","claude-fable-5-1[1m]"],"Fable 5.2 goes above 5.1: \(added.map(\.value))")
 precondition(added[1].fullName=="Fable 5.2" && added[1].efforts==fable51.efforts && added[1].summary=="Most capable for your hardest work","named Fable 5.2, same efforts and summary")
 var listed=fable51; listed.value="claude-fable-5-2[1m]"; listed.resolvedModel="claude-fable-5-2[1m]"
 precondition(ClaudeModels.addingNewer([listed,fable51]).count==2,"once Claude Code lists it, nothing is added")
 precondition(ClaudeModels.addingNewer([opus]).count==1,"no Fable 5.1, nothing to follow")
 print("PASS Fable 5.2 added above Fable 5.1")
 // Codex catalog: GPT-6.2 at the top, excludes Gemini & image models, deduplicates effort-suffixed Claude proxy variants.
 let rawCodex: [CodexModelInfo] = [
  .init(model: "gpt-6.1-sol", displayName: "gpt-6.1-sol", defaultEffort: "medium", efforts: ["low", "high"], hidden: false, isDefault: true),
  .init(model: "gpt-6-luna", displayName: "gpt-6-luna", defaultEffort: "medium", efforts: ["low", "high"], hidden: false, isDefault: false),
  .init(model: "gpt-6.1-terra", displayName: "gpt-6.1-terra", defaultEffort: "medium", efforts: ["low", "high"], hidden: false, isDefault: false),
  .init(model: "gpt-6.2-astra", displayName: "gpt-6.2-astra", defaultEffort: "medium", efforts: ["low", "high"], hidden: false, isDefault: false),
  .init(model: "gpt-6.2-sol", displayName: "gpt-6.2-sol", defaultEffort: "medium", efforts: ["low", "high"], hidden: false, isDefault: false),
  .init(model: "gpt-6-chat-thinking", displayName: "gpt-6-chat-thinking", defaultEffort: "medium", efforts: ["low", "high"], hidden: false, isDefault: false),
  .init(model: "gemini-4-carbon-high", displayName: "gemini-4-carbon-high", defaultEffort: "medium", efforts: ["high"], hidden: false, isDefault: false),
  .init(model: "gemini-3.1-flash-image", displayName: "gemini-3.1-flash-image", defaultEffort: "high", efforts: ["high"], hidden: false, isDefault: false),
  .init(model: "claude-fable-5-2", displayName: "claude-fable-5-2", defaultEffort: "medium", efforts: ["high"], hidden: false, isDefault: false),
  .init(model: "claude-opus-5-5", displayName: "claude-opus-5-5", defaultEffort: "medium", efforts: ["high"], hidden: false, isDefault: false),
  .init(model: "claude-opus-5-5-high", displayName: "claude-opus-5-5-high", defaultEffort: "high", efforts: ["high"], hidden: false, isDefault: false),
  .init(model: "claude-sonnet-5-5", displayName: "claude-sonnet-5-5", defaultEffort: "medium", efforts: ["high"], hidden: false, isDefault: false),
  .init(model: "claude-haiku-5-5", displayName: "claude-haiku-5-5", defaultEffort: "medium", efforts: ["high"], hidden: false, isDefault: false),
 ]
 let codexEntries = CodexModelCatalog.entries(rawCodex)
 precondition(!codexEntries.contains(where: { $0.model.model.hasPrefix("gemini") }), "Gemini models excluded from Codex list")
 let codexCurrent = codexEntries.filter(\.isCurrent)
 precondition(codexCurrent.filter { !$0.isClaude }.map(\.name) == ["GPT-6.2-Sol", "GPT-6.2-Astra", "GPT-6.1-Sol", "GPT-6.1-Terra", "GPT-6-Luna"],
              "GPT current list sorted newest first with pretty names: \(codexCurrent.filter { !$0.isClaude }.map(\.name))")
 precondition(codexCurrent.filter(\.isClaude).map(\.name) == ["Fable 5.2", "Opus 5.5", "Sonnet 5.5", "Haiku 5.5"],
              "Claude proxy current list deduplicated: \(codexCurrent.filter(\.isClaude).map(\.name))")
 // Claude catalog partition keeps Default + newest of each family in primary list and tucks older versions away.
 let claudeSample: [ClaudeCodeModel] = [
  .init(value: "default", resolvedModel: "claude-opus-5-5", displayName: "Default (recommended)", detail: "Opus 5.5", efforts: ["high"]),
  .init(value: "opus", resolvedModel: "claude-opus-5-5", displayName: "Opus 5.5", detail: "", efforts: ["high"]),
  .init(value: "fable", resolvedModel: "claude-fable-5-2", displayName: "Fable 5.2", detail: "", efforts: ["high"]),
  .init(value: "claude-fable-5-1", resolvedModel: "claude-fable-5-1", displayName: "Fable 5.1", detail: "", efforts: ["high"]),
  .init(value: "claude-opus-4-8", resolvedModel: "claude-opus-4-8", displayName: "Opus 4.8", detail: "", efforts: ["high"]),
 ]
 let claudeSplit = ClaudeModels.partition(claudeSample)
 precondition(claudeSplit.current.map(\.value) == ["default", "opus", "fable"] && claudeSplit.older.map(\.value) == ["claude-fable-5-1", "claude-opus-4-8"],
              "Claude partition splits current vs older models")
 print("PASS Codex GPT-6.2/Claude deduplication and Claude current/older partition")
 let preset=ModelPreset(title:"Arty",backend:.codex,model:"gpt-6-astra",effort:"medium")
 let presets=try JSONEncoder().encode([preset,
  ModelPreset(title:"Smarty",backend:.claude,model:"sonnet",effort:"medium"),
  ModelPreset(title:"Maestro",backend:.codex,model:"gpt-6-luna",effort:"low"),
  ModelPreset(title:"Brainy",backend:.claude,model:"haiku",effort:"medium")])
 UserDefaults.standard.setVolatileDomain(["modelPresets":presets,"companionEnabled":false,"notifyNeeds":false,"notifyFinished":false,"keepMacAwake":false,"themeBackground":"black"],forName:UserDefaults.argumentDomain)
 let model=AppModel()
 var record=ConversationRecord(model:"opus",effort:"medium",personality:.pragmatic)
 record.activeBackend = .codex;record.codex=CodexSettings(model:"gpt-6-astra",effort:"medium",folder:root,canEdit:false)
 let session=model.insertSession(record)
 let driver=Driver()
 let panel=NSPanel(contentRect:NSRect(x:80,y:80,width:600,height:120),styleMask:[.titled,.closable],backing:.buffered,defer:false)
 panel.appearance=NSAppearance(named:.darkAqua);panel.orderFrontRegardless()
 func save(_ view:NSView,_ name:String) throws {
  view.layoutSubtreeIfNeeded();let bitmap=view.bitmapImageRepForCachingDisplay(in:view.bounds)!
  view.cacheDisplay(in:view.bounds,to:bitmap)
  try bitmap.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:root).appendingPathComponent(name+".png"))
 }
 panel.contentView=NSHostingView(rootView:Entry(session:session,summary:preset.displayName,driver:driver).environment(model))
 try await Task.sleep(for:.seconds(1));try save(panel.contentView!,"preset-name")
 let before=session.record.codex
 func control(_ node: Any, _ label: String, depth: Int = 0) -> (any NSAccessibilityProtocol)? {
  guard depth < 20, let element=node as? any NSAccessibilityProtocol else { return nil }
  if element.accessibilityLabel()==label {return element}
  for child in element.accessibilityChildren() ?? [] {if let found=control(child,label,depth:depth+1) {return found}}
  return nil
 }
 func click(_ x: CGFloat, _ y: CGFloat) {
  let point=panel.contentView!.convert(NSPoint(x:x,y:y),to:nil)
  for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
   let event=NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:panel.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
   panel.sendEvent(event)
  }
 }
 // The pill shows the preset's name; one click opens the picker (effort is the slider beside it).
 if let pill=control(panel.contentView!,"Model: \(preset.displayName)") {precondition(pill.accessibilityPerformPress())}
 else {click(410,60)}   // the pill, right of the effort slider
 try await Task.sleep(for:.seconds(1))
 precondition(app.windows.contains {$0 !== panel && $0.isVisible && $0.frame.width > 300},"Model picker did not open")
 precondition(session.record.codex==before,"Opening picker changed model")
 if let popover=app.windows.first(where:{$0 !== panel && $0.isVisible && $0.frame.width > 300}),let view=popover.contentView {try save(view,"picker")}
 panel.contentView=NSHostingView(rootView:Entry(session:session,summary:"Codex · GPT-6-Astra · Medium effort",driver:Driver()).environment(model))
 try await Task.sleep(for:.milliseconds(700));try save(panel.contentView!,"full-model")

 var claudeRecord=ConversationRecord(model:"claude-opus-5-5",effort:"medium",personality:.pragmatic)
 claudeRecord.claudeMode="bypassPermissions"
 let claude=model.insertSession(claudeRecord)
 let chatPanel=NSPanel(contentRect:NSRect(x:80,y:80,width:760,height:440),styleMask:[.titled,.resizable],backing:.buffered,defer:false)
 chatPanel.appearance=NSAppearance(named:.darkAqua)
 chatPanel.contentView=NSHostingView(rootView:ChatView(session:claude).environment(model).environment(\.colorScheme,.dark))
 chatPanel.orderFrontRegardless()
 try await Task.sleep(for:.seconds(1))
 try save(chatPanel.contentView!,"claude-no-context")
 claude.contextUsage[.claude]=ContextUsage(used:44000,window:100000)
 try await Task.sleep(for:.milliseconds(500))
 try save(chatPanel.contentView!,"claude-with-context")
 let chatView=chatPanel.contentView!
 let chatPoint=chatView.convert(NSPoint(x:525,y:chatView.isFlipped ? chatView.bounds.height-36 : 36),to:nil)
 for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
  chatPanel.sendEvent(NSEvent.mouseEvent(with:type,location:chatPoint,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:chatPanel.windowNumber,context:nil,eventNumber:2,clickCount:1,pressure:1)!)
 }
 try await Task.sleep(for:.milliseconds(500))
 try save(chatView,"claude-presets-expanded")
 // Double-clicking the session's name renames it in place: type, Return saves.
 chatPanel.makeKeyAndOrderFront(nil)
 let titlePoint=chatView.convert(NSPoint(x:70,y:chatView.isFlipped ? 28 : chatView.bounds.height-28),to:nil)
 for count in [1,2] {
  for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
   app.postEvent(NSEvent.mouseEvent(with:type,location:titlePoint,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:chatPanel.windowNumber,context:nil,eventNumber:count,clickCount:count,pressure:1)!,atStart:false)
  }
 }
 try await Task.sleep(for:.milliseconds(500))
 let titleBefore=claude.title,sentBefore=claude.items.filter{$0.kind == .user}.count
 try save(chatView,"title-double-clicked")
 guard let editor=chatPanel.firstResponder as? NSTextView,editor.string==titleBefore else {print("FAIL: double-clicking the title didn't start editing it (first responder: \(String(describing:chatPanel.firstResponder)), text: \((chatPanel.firstResponder as? NSTextView)?.string ?? "-"))");exit(1)}
 // A working chat updates all the time: the rename must stay open through updates.
 claude.isRunning=true
 for n in 0..<6 {claude.contextUsage[.claude]=ContextUsage(used:44000+n*1000,window:100000);try await Task.sleep(for:.milliseconds(150))}
 guard chatPanel.firstResponder===editor else {print("FAIL: the rename closed when the chat updated (first responder: \(String(describing:chatPanel.firstResponder)))");exit(1)}
 editor.selectAll(nil);editor.insertText("Renamed in place",replacementRange:editor.selectedRange())
 try save(chatView,"title-editing")
 for type in [NSEvent.EventType.keyDown,.keyUp] {
  chatPanel.sendEvent(NSEvent.keyEvent(with:type,location:.zero,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:chatPanel.windowNumber,context:nil,characters:"\r",charactersIgnoringModifiers:"\r",isARepeat:false,keyCode:36)!)
 }
 try await Task.sleep(for:.milliseconds(400))
 precondition(claude.title=="Renamed in place","Return should save the new name, got \(claude.title)")
 precondition(claude.items.filter{$0.kind == .user}.count==sentBefore,"renaming must not send a message")
 claude.isRunning=false
 try save(chatView,"title-renamed")
 setenv("CHATTERBOX_TEST_SIDEBAR_ONLY","380",1)
 var project=ConversationRecord(model:"opus",effort:"medium",personality:.pragmatic)
 project.projectFolder=root+"/project";project.projectNickname="Sample Project";project.title="Sample Project"
 _=model.insertSession(project)
 let side=NSPanel(contentRect:NSRect(x:100,y:100,width:380,height:650),styleMask:[.titled],backing:.buffered,defer:false)
 side.appearance=NSAppearance(named:.darkAqua);side.orderFrontRegardless()
 for chats in [false,true] {
  model.showingChatsSidebar=chats
  side.contentView=NSHostingView(rootView:ContentView().environment(model).environment(\.colorScheme,.dark))
  try await Task.sleep(for:.milliseconds(700));try save(side.contentView!,chats ? "chats-list" : "projects-cards")
 }
 print("PASS: double-clicking the title renames the session; one named model pill renders; actual picker opens and preserves settings; separate default Cards/List sidebars rendered. Evidence: \(root)")
}
Task { @MainActor in do {try await run();exit(0)}catch{print(error);exit(1)} }
app.run()
