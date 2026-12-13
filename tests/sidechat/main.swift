@testable import Chatterbox
import AppKit
import SwiftUI
let app=NSApplication.shared
app.setActivationPolicy(.accessory)
@MainActor func run() async throws {
    let root=URL(fileURLWithPath:ProcessInfo.processInfo.environment["CHATTERBOX_DATA_DIR"]!)
    precondition(root.path.hasPrefix("/tmp/chatterbox-sidechat."))
    UserDefaults.standard.setVolatileDomain(["companionEnabled":false,"notifyNeeds":false,"notifyFinished":false,"keepMacAwake":false,"sidebarProjectsCollapsed":false,"sidebarStudiosCollapsed":false,"sidebarChatsCollapsed":false,"sidebarSectionWeights":"1,1,1"],forName:UserDefaults.argumentDomain)
    let model=AppModel()
    var record=ConversationRecord(model:"opus",effort:"medium",personality:.pragmatic)
    record.title="Chatterbox";record.projectFolder=root.path;record.projectNickname="Chatterbox"
    record.activeBackend = .codex
    record.codex=CodexSettings(threadId:"original-thread",model:"gpt-6.1-sol",effort:"high",fastMode:true,folder:root.path,canEdit:true,mode:"ask",route:"direct")
    record.claudeSessionID="original-claude"
    record.items=[DisplayItem(kind:.assistant,text:"Parent history stays here",phase:.final)]
    let parent=model.insertSession(record)
    parent.draft="Original draft";parent.isRunning=true
    let encoder=JSONEncoder();encoder.outputFormatting = .sortedKeys
    let original=try encoder.encode(parent.record)
    let window=NSPanel(contentRect:NSRect(x:40,y:90,width:280,height:80),styleMask:[.titled,.closable],backing:.buffered,defer:false)
    window.contentView=NSHostingView(rootView:NewSidechatControl(parent:parent,iconOnly:true).environment(model).padding().frame(width:280,height:80))
    window.orderFrontRegardless()
    try await Task.sleep(for:.milliseconds(250))
    for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
        let event=NSEvent.mouseEvent(with:type,location:NSPoint(x:140,y:40),modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
        window.sendEvent(event)
    }
    try await Task.sleep(for:.milliseconds(300))
    // The button asks through the New Session sheet (a name, Put on the Desk); starting it unnamed
    // is the sheet's Start.
    guard let request=model.namingNewSession, request.sidechatOf==parent.id else {throw NSError(domain:"Native Sidechat button didn't ask for the new Sidechat",code:1)}
    model.namingNewSession=nil
    model.startNewSession(request,name:"")
    guard let side=model.selected, side.id != parent.id, side.record.sidechatOf==parent.id else {throw NSError(domain:"Native Sidechat button failed",code:1)}
    precondition(try! encoder.encode(parent.record)==original && parent.draft=="Original draft" && parent.isRunning)
    precondition(side.items.isEmpty && side.draft.isEmpty && side.record.codex?.threadId==nil && side.record.claudeSessionID==nil && side.record.codex?.forkFrom==nil)
    precondition(side.record.parentContext?.sourceID==parent.id && side.record.parentContext?.text.contains("Parent history stays here")==true)
    precondition(side.record.pendingHandoff?.contains("<parent_context>")==true && !side.isRunning,"Context is ready without an agent turn")
    precondition(side.record.navigationMetadata().parentContext==nil,"Sidebar metadata must not copy handoff text")
    precondition(side.workingFolder==parent.workingFolder && side.record.codex?.route=="direct" && side.record.codex?.effort=="high" && side.mode.id=="planning" && side.mode.title=="Planning" && side.record.codex?.canEdit==false && side.record.codex?.fastMode==true)
    side.setMode("fullAccess")
    precondition(side.mode.id=="planning" && side.record.codex?.canEdit==false, "Sidechat stays in Planning mode even if escalation is requested")
    let sideCompanionOptions = CompanionMapper.options(side)
    precondition(sideCompanionOptions.modes.count == 1 && sideCompanionOptions.mode == "planning" && sideCompanionOptions.modes.first?.title == "Planning", "Mobile options lock Sidechat to Planning mode")
    precondition(side.record.worktreeOf==nil && side.record.projectFolder==nil && side.record.sidechatProjectFolder==root.path)
    precondition(!model.sidebarChats.contains {$0.id==side.id} && model.sidechats(of:parent).contains {$0.id==side.id})
    // Codex Planning sandbox: cwd & writableRoots stay scoped to the Sidechat folder with network enabled and no nagging approvals.
    let sideDir = side.ensureSidechatWorkspace()!
    let sideCodexSettings = side.record.codex!
    let codexPolicy = side.sandboxPolicy(sideCodexSettings)
    precondition(side.codexExecutionFolder(sideCodexSettings) == sideDir.path, "Codex Sidechat executes in its own Sidechat folder")
    precondition(parent.codexExecutionFolder(parent.record.codex!) == root.path, "Parent Codex session still executes in the project folder")
    precondition(codexPolicy["type"]?.string == "workspaceWrite" && codexPolicy["networkAccess"]?.bool == true)
    precondition(codexPolicy["writableRoots"]?.array?.compactMap(\.string) == [sideDir.path], "Codex writableRoots excludes parent project folder")
    precondition(side.approvalPolicy(sideCodexSettings) == .string("never"))
    // SidechatGuard path & symlink containment
    let escapeLink = sideDir.appendingPathComponent("escape")
    try? FileManager.default.removeItem(at: escapeLink)
    try FileManager.default.createSymbolicLink(at: escapeLink, withDestinationURL: root)
    precondition(SidechatGuard.isWritablePath(sideDir.appendingPathComponent("plan.md").path, workingFolder: root.path, sidechatFolder: sideDir.path))
    precondition(SidechatGuard.isWritablePath(sideDir.appendingPathComponent("mockups/v1.html").path, workingFolder: root.path, sidechatFolder: sideDir.path))
    precondition(SidechatGuard.isWritablePath("/tmp/sidechat-preview.html", workingFolder: root.path, sidechatFolder: sideDir.path))
    precondition(!SidechatGuard.isWritablePath(root.appendingPathComponent("Core/App.swift").path, workingFolder: root.path, sidechatFolder: sideDir.path))
    precondition(!SidechatGuard.isWritablePath("Core/App.swift", workingFolder: root.path, sidechatFolder: sideDir.path))
    precondition(!SidechatGuard.isWritablePath(escapeLink.appendingPathComponent("App.swift").path, workingFolder: root.path, sidechatFolder: sideDir.path), "Symlink escape into project must be blocked")
    precondition(!SidechatGuard.isWritablePath(sideDir.appendingPathComponent("../other/plan.md").path, workingFolder: root.path, sidechatFolder: sideDir.path))
    // SidechatGuard shell command filtering
    precondition(!SidechatGuard.blocksShellCommand("git status && git diff HEAD~1", workingFolder: root.path, sidechatFolder: sideDir.path))
    precondition(!SidechatGuard.blocksShellCommand("grep -rn foo Core/ 2>/dev/null", workingFolder: root.path, sidechatFolder: sideDir.path))
    precondition(!SidechatGuard.blocksShellCommand("tell parent \"Plan ready\"", workingFolder: root.path, sidechatFolder: sideDir.path))
    precondition(!SidechatGuard.blocksShellCommand("agent-browser open https://example.com", workingFolder: root.path, sidechatFolder: sideDir.path))
    precondition(!SidechatGuard.blocksShellCommand("cat > '\(sideDir.path)/mockup.html'", workingFolder: root.path, sidechatFolder: sideDir.path))
    precondition(!SidechatGuard.blocksShellCommand("cd '\(sideDir.path)' && touch notes.md && rm notes.md", workingFolder: root.path, sidechatFolder: sideDir.path))
    precondition(SidechatGuard.blocksShellCommand("git commit -m \"oops\"", workingFolder: root.path, sidechatFolder: sideDir.path))
    precondition(SidechatGuard.blocksShellCommand("git -C Core push origin main", workingFolder: root.path, sidechatFolder: sideDir.path))
    precondition(SidechatGuard.blocksShellCommand("scripts/install.sh", workingFolder: root.path, sidechatFolder: sideDir.path))
    precondition(SidechatGuard.blocksShellCommand("xcodebuild -scheme Chatterbox", workingFolder: root.path, sidechatFolder: sideDir.path))
    precondition(SidechatGuard.blocksShellCommand("sed -i '' 's/a/b/' Core/File.swift", workingFolder: root.path, sidechatFolder: sideDir.path))
    precondition(SidechatGuard.blocksShellCommand("rm Core/File.swift", workingFolder: root.path, sidechatFolder: sideDir.path))
    precondition(SidechatGuard.blocksShellCommand("echo hi > Core/File.swift", workingFolder: root.path, sidechatFolder: sideDir.path))
    precondition(SidechatGuard.blocksShellCommand("ls && git reset --hard", workingFolder: root.path, sidechatFolder: sideDir.path))
    precondition(SidechatGuard.blocksShellCommand("mv Core/File.swift '\(sideDir.path)/File.swift'", workingFolder: root.path, sidechatFolder: sideDir.path))
    // Claude & Gemini permission hook decisions
    precondition(side.claudeSidechatDecision(tool: "Write", input: ["file_path": .string(sideDir.appendingPathComponent("mockup.html").path)])?.allow == true)
    precondition(side.claudeSidechatDecision(tool: "Edit", input: ["file_path": .string(root.appendingPathComponent("Core/App.swift").path)])?.allow == false)
    precondition(side.claudeSidechatDecision(tool: "Bash", input: ["command": "git status"])?.allow == true)
    precondition(side.claudeSidechatDecision(tool: "Bash", input: ["command": "git commit -m x"])?.allow == false)
    precondition(side.claudeSidechatDecision(tool: "WebSearch", input: ["query": "swiftui"])?.allow == true)
    precondition(side.claudeSidechatDecision(tool: "AskUserQuestion", input: [:]) == nil, "Questions still show interactive cards")
    precondition(side.claudeSidechatDecision(tool: "ExitPlanMode", input: [:])?.allow == false)
    precondition(side.geminiSidechatAllow(call: ["kind": "edit", "locations": [["path": .string(sideDir.appendingPathComponent("mockup.html").path)]]]))
    precondition(!side.geminiSidechatAllow(call: ["kind": "edit", "locations": [["path": .string(root.appendingPathComponent("Core/App.swift").path)]]]))
    precondition(side.geminiSidechatAllow(call: ["kind": "execute", "rawInput": ["CommandLine": "git diff"]]))
    precondition(!side.geminiSidechatAllow(call: ["kind": "execute", "rawInput": ["CommandLine": "scripts/ship.sh"]]))
    precondition(side.geminiSidechatAllow(call: ["kind": "fetch", "title": "Fetch docs"]))
    let regular=model.newChat(backend:.claude);regular.setTitle("Design question")
    let other=model.newSidechat(of:regular)
    precondition(other.workingFolder==regular.workingFolder && other.record.claudeSessionID==nil && other.mode.id=="planning" && other.record.claudeCanEdit==false)
    other.setMode("bypassPermissions")
    precondition(other.mode.id=="planning", "Claude Sidechat stays in Planning mode")
    other.setBackend(.gemini)
    precondition(other.mode.id=="planning", "Switching a Sidechat to Gemini keeps Planning mode")
    other.setBackend(.codex)
    precondition(other.mode.id=="planning", "Switching a Sidechat to Codex keeps Planning mode")
    other.setBackend(.claude)
    let parentInstructions = Prompts.fullInstructions(.pragmatic, backend: .claude, projectFolder: root.path, readOnlySidechat: true, sidechatFolder: sideDir.path)
    precondition(parentInstructions.contains("Planning Sidechat") && parentInstructions.contains("upstream"))
    precondition(parentInstructions.contains("save_file") && parentInstructions.contains("send_message") && parentInstructions.contains(sideDir.path))
    precondition(sideCompanionOptions.modes.first?.detail.contains("Project files can't be edited") == true)
    precondition(side.sidechatServer != nil && parent.sidechatServer == nil)
    let studio=model.newStudio(named:"Creative")!
    let studioParent=model.chats(in:studio).first!
    let studioSide=model.newSidechat(of:studioParent)
    precondition(!model.chats(in:studio).contains {$0.id==studioSide.id})
    let again=model.newSidechat(of:side)
    precondition(again.record.sidechatOf==parent.id)
    precondition(again.record.parentContext?.sourceID==side.id && again.record.pendingHandoff?.contains("Parent history stays here")==true,"An empty child's inherited context reaches its child")
    // The compact context row is fully clickable, and inspecting it never starts a turn.
    window.setContentSize(NSSize(width:560,height:80))
    window.contentView=NSHostingView(rootView:ParentContextBanner(context:side.record.parentContext!).frame(width:560,height:80))
    try await Task.sleep(for:.milliseconds(250))
    for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
        window.sendEvent(NSEvent.mouseEvent(with:type,location:NSPoint(x:200,y:40),modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,eventNumber:3,clickCount:1,pressure:1)!)
    }
    try await Task.sleep(for:.milliseconds(300))
    let popover=NSApplication.shared.windows.first {$0 !== window && $0.isVisible && $0.frame.width >= 500 && $0.frame.height >= 400}
    precondition(popover != nil,"Context click must open the handoff")
    let handoffView=popover!.contentView!;handoffView.layoutSubtreeIfNeeded()
    let handoffRep=handoffView.bitmapImageRepForCachingDisplay(in:handoffView.bounds)!
    handoffView.cacheDisplay(in:handoffView.bounds,to:handoffRep)
    try handoffRep.representation(using:.png,properties:[:])!.write(to:root.appendingPathComponent("context-handoff.png"))
    precondition(side.items.isEmpty && !side.isRunning && side.record.pendingHandoff != nil)
    popover!.close()
    window.setContentSize(NSSize(width:280,height:80))
    var questRecord=ChatSession.sidequestRecord(of:parent,anchor:parent,number:4,backend:.claude,task:"Review the changes")
    questRecord.pendingHandoff=nil
    let quest=model.insertSession(questRecord)
    precondition(model.showsInsideParentCard(side) && model.showsInsideParentCard(again) && model.showsInsideParentCard(quest),"children must not occupy separate cards")
    precondition(Set(model.childChats(of:parent).map(\.id))==Set([side.id,again.id,quest.id]),"both child kinds belong inside the parent card")
    precondition(model.showsInsideParentCard(studioSide) && model.childChats(of:studioParent).contains { $0.id==studioSide.id },"Studio sidechats share the same grouping")
    // A child's whole row opens the existing session and leaves the parent intact.
    model.selectedID=parent.id
    window.contentView=NSHostingView(rootView:ChildChatCardRow(chat:side).environment(model).frame(width:280,height:80))
    try await Task.sleep(for:.milliseconds(250))
    for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
        window.sendEvent(NSEvent.mouseEvent(with:type,location:NSPoint(x:230,y:40),modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,eventNumber:2,clickCount:1,pressure:1)!)
    }
    precondition(model.selectedID==side.id,"child row opens its existing session")
    precondition(try! encoder.encode(parent.record)==original && parent.draft=="Original draft" && parent.isRunning)
    side.isRunning=true
    window.setContentSize(NSSize(width:320,height:380))
    window.appearance=NSAppearance(named:.darkAqua)
    window.contentView=NSHostingView(rootView:ThreadCard(session:parent) {model.selectedID=parent.id}.environment(model).environment(\.colorScheme,.dark).frame(width:280).padding(20).frame(height:380).background(Color(white:0.06)))
    try await Task.sleep(for:.milliseconds(500))
    let cardView=window.contentView!;cardView.layoutSubtreeIfNeeded()
    let cardRep=cardView.bitmapImageRepForCachingDisplay(in:cardView.bounds)!;cardView.cacheDisplay(in:cardView.bounds,to:cardRep)
    try cardRep.representation(using:.png,properties:[:])!.write(to:root.appendingPathComponent("child-card.png"))
    side.isRunning=false
    let ids=CompanionMapper.chatList(model).groups.flatMap(\.chats).map(\.id)
    precondition(Set(ids).count==ids.count)
    for chat in [side,other,studioSide,again] {precondition(ids.contains(chat.id),"Empty sidechat missing on mobile")}
    var legacy=try JSONSerialization.jsonObject(with:JSONEncoder().encode(record)) as! [String:Any]
    for key in ["sidechatOf","sidechatFolder","sidechatProjectFolder"] {legacy.removeValue(forKey:key)}
    let old=try JSONDecoder().decode(ConversationRecord.self,from:JSONSerialization.data(withJSONObject:legacy))
    precondition(old.sidechatOf==nil && old.boundFolder==root.path)
    parent.isRunning=false
    model.selectedID=side.id
    window.setContentSize(NSSize(width:280,height:760))
    window.contentView=NSHostingView(rootView:ContentView().environment(model).environment(\.colorScheme,.dark))
    window.appearance=NSAppearance(named:.darkAqua)
    try await Task.sleep(for:.milliseconds(600))
    let view=window.contentView!
    view.layoutSubtreeIfNeeded()
    let rep=view.bitmapImageRepForCachingDisplay(in:view.bounds)!
    view.cacheDisplay(in:view.bounds,to:rep)
    try rep.representation(using:.png,properties:[:])!.write(to:root.appendingPathComponent("sidebar.png"))
    model.archive(again)
    precondition(again.record.archivedAt != nil && model.sessions.contains {$0.id==again.id},"Empty ended Sidechat was deleted")
    try await Task.sleep(for:.seconds(1))
    let decoder=JSONDecoder();decoder.dateDecodingStrategy = .iso8601
    let records=try FileManager.default.contentsOfDirectory(at:root.appendingPathComponent("Conversations"),includingPropertiesForKeys:nil).filter { $0.pathExtension == "json" }.map { try decoder.decode(ConversationRecord.self,from:Data(contentsOf:$0)) }
    precondition(records.contains {$0.id==side.id && $0.sidechatOf==parent.id})
    precondition(records.first {$0.id==side.id}?.parentContext?.text==side.record.parentContext?.text,"Saved context survives persistence")
    precondition(records.contains {$0.id==again.id && $0.archivedAt != nil})
    // Main Chatterbox project thread cannot be archived or deleted, while its sidechats still can.
    precondition(parent.record.isMainChatterboxThread && !side.record.isMainChatterboxThread)
    model.archive(parent)
    precondition(parent.record.archivedAt == nil && model.sessions.contains { $0.id == parent.id }, "Main Chatterbox thread must not be archived")
    model.delete(parent)
    precondition(model.sessions.contains { $0.id == parent.id }, "Main Chatterbox thread must not be deleted")
    // Archiving an ordinary project parent still exposes its children as standalone cards.
    var normalParentRecord = ConversationRecord(model: "opus", effort: "medium", personality: .pragmatic)
    normalParentRecord.title = "SDHQ"; normalParentRecord.projectFolder = root.appendingPathComponent("sdhq").path; normalParentRecord.projectNickname = "SDHQ"
    let normalParent = model.insertSession(normalParentRecord)
    let normalSide = model.newSidechat(of: normalParent)
    let normalQuest = model.insertSession(ChatSession.sidequestRecord(of: normalParent, anchor: normalParent, number: 2, backend: .claude, task: "Check"))
    model.archive(normalParent)
    precondition(model.sidebarChats.contains {$0.id==normalSide.id},"Archived parent hid Sidechat")
    precondition(!model.showsInsideParentCard(normalSide) && !model.showsInsideParentCard(normalQuest),"archiving the parent restores standalone child cards")
    print("PASS native icon create; inspectable inherited handoff without a turn; fresh sessions/same folder/settings; unchanged parent; compact sidechat and sidequest grouping; child row click; unique mobile list; persistence/archive; orphan card visibility")
    print("Proof: \(root.appendingPathComponent("sidebar.png").path)")
    window.orderOut(nil)
}
Task {do {try await run();exit(0)} catch {print(error);exit(1)}}
app.run()
