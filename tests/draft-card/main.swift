@testable import ChatterboxTestEngine
import AppKit
import SwiftUI
// A ```draft block in a reply: rendered as a card, with the email's subject apart and the
// text copied clean. Evidence: draft-card.png.
let app=NSApplication.shared
app.setActivationPolicy(.accessory)
@MainActor func run() async throws {
 let root=ProcessInfo.processInfo.environment["CHATTERBOX_DATA_DIR"]!
 precondition(root.hasPrefix("/tmp/chatterbox-draft-card."))
 let reply="""
 Here's a draft to Lauren.

 ```draft
 Subject: USA Archery website: feedback and next steps

 Hey Lauren,

 Could you walk us through the following?

 - **Site audit:** Was an audit done?
 - **Sitemap:** Where will today's menu items live?

 Thanks,
 Shelby
 ```

 Before you send: the doc still mixes stages.
 """
 let card=DraftCard(draft:"Subject: USA Archery website: feedback and next steps\n\nHey Lauren,\n\n- **Site audit:** Was an audit done?\n  - *nested* point\n\nThanks,\nShelby")
 precondition(card.parts.subject=="USA Archery website: feedback and next steps","the subject is apart")
 precondition(card.parts.body.hasPrefix("Hey Lauren,"),"the body starts after the subject")
 let plain=DraftCard.plain(card.parts.body)
 precondition(plain=="Hey Lauren,\n\n• Site audit: Was an audit done?\n    • nested point\n\nThanks,\nShelby","plain copy drops Markdown marks: \(plain)")
 let rich=DraftCard.rich(card.parts.body)!
 let back=NSAttributedString(rtf:rich,documentAttributes:nil)!
 precondition(back.string==plain,"the formatted copy has the same text")
 var bold=false
 back.enumerateAttribute(.font,in:NSRange(location:0,length:back.length)) { v,_,_ in if let f=v as? NSFont, NSFontManager.shared.traits(of:f).contains(.boldFontMask) || (f.fontDescriptor.object(forKey:.traits) as? [NSFontDescriptor.TraitKey:Any])?[.weight] as? CGFloat ?? 0 > 0 { bold=true } }
 precondition(bold,"the formatted copy keeps bold")
 let mail=DraftCard.mailURL(subject:"Hi & bye",body:"Line one\nLine two")!.absoluteString
 precondition(mail.hasPrefix("mailto:?subject=Hi") && mail.contains("body=Line%20one%0ALine%20two"),"a mail link with subject and body: \(mail)")
 precondition(DraftCard(draft:"Just a text message").parts.subject==nil,"no subject: a plain draft")
 // In-place editing helpers: compose & exact fenced-block replacement.
 let composed=DraftCard.compose(subject:"Updated Subject",body:"Line A\n\nLine B")
 precondition(composed=="Subject: Updated Subject\n\nLine A\n\nLine B","compose joins subject and body")
 precondition(DraftCard.compose(subject:nil,body:"  Plain note  ")=="Plain note","compose trims plain draft")
 let editedReply=DraftCard.replacingDraft(at:0,in:reply,with:composed)!
 precondition(editedReply.hasPrefix("Here's a draft to Lauren.") && editedReply.hasSuffix("Before you send: the doc still mixes stages."),"surrounding prose preserved")
 precondition(editedReply.contains("Subject: Updated Subject\n\nLine A\n\nLine B") && !editedReply.contains("Hey Lauren,"),"draft block replaced")
 let multi="""
 Intro

 ```swift
 let x = 1
 ```

 ```draft
 First draft
 ```

 Middle

 ```email
 Subject: Second

 Body two
 ```
 """
 let editedSecond=DraftCard.replacingDraft(at:1,in:multi,with:"Subject: Revised\n\nUpdated body")!
 precondition(editedSecond.contains("let x = 1") && editedSecond.contains("First draft") && editedSecond.contains("Subject: Revised\n\nUpdated body") && !editedSecond.contains("Body two"),"only target draft block replaced")
 // Session item text persistence + pendingDraftEdits -> <app_note> injection checks
 let extractedMulti=Prompts.extractDraftBlocks(in:multi)
 precondition(extractedMulti.count==2 && extractedMulti[0]=="First draft" && extractedMulti[1].contains("Body two"),"extractDraftBlocks finds draft and email blocks only")
 let model=AppModel()
 var rec=ConversationRecord(model:"opus",effort:"medium",personality:.pragmatic)
 let item=DisplayItem(kind:.assistant,text:reply,phase:.final)
 rec.items=[item]
 let session=model.insertSession(rec)
 session.updateItemText(item.id,text:editedReply)
 precondition(session.items.first?.text==editedReply,"session item updated in place")
 precondition(session.record.pendingDraftEdits?.count==1,"editing a draft records pendingDraftEdits")
 precondition(session.record.pendingDraftEdits?.first?.text==composed,"pendingDraftEdits stores exact edited draft text")
 // Editing the same draft card twice overwrites instead of duplicating.
 let secondEdit=DraftCard.compose(subject:"Updated Subject",body:"Line A\n\nI'm free today so call me.")
 let editedTwice=DraftCard.replacingDraft(at:0,in:editedReply,with:secondEdit)!
 session.updateItemText(item.id,text:editedTwice)
 precondition(session.record.pendingDraftEdits?.count==1,"re-editing the same draft card replaces its pending edit")
 precondition(session.record.pendingDraftEdits?.first?.text==secondEdit,"pendingDraftEdits holds the latest edit")
 // Backward-compatible Codable persistence + metadata stripping.
 let encoded=try JSONEncoder().encode(session.record)
 let decoded=try JSONDecoder().decode(ConversationRecord.self,from:encoded)
 precondition(decoded.pendingDraftEdits==session.record.pendingDraftEdits,"pendingDraftEdits survives ConversationRecord Codable round-trip")
 precondition(session.record.navigationMetadata().pendingDraftEdits==nil,"navigationMetadata strips pendingDraftEdits")
 precondition(session.record.indexMetadata().pendingDraftEdits==nil,"indexMetadata strips pendingDraftEdits")
 // Pending draft edit injects an <app_note> into Gemini's prompt builder and clears once taken.
 let geminiBlocks=session.geminiContent(for:UserMessage(text:"Send the email",attachments:[]))
 let geminiTexts=geminiBlocks.compactMap { $0["text"]?.string }
 precondition(geminiTexts.contains(where:{ $0.contains("<app_note>") && $0.contains("I'm free today so call me.") }),"geminiContent injects <app_note> with edited draft text")
 precondition(geminiTexts.last=="Send the email","user message follows the <app_note>")
 precondition(session.record.pendingDraftEdits==nil,"pendingDraftEdits cleared after injection")
 precondition(session.takeDraftEditsUpdate()==nil,"second takeDraftEditsUpdate returns nil")
 // ActiveDraftEditors auto-commits registered editors synchronously before send.
 var committed=false
 let editorID=UUID()
 ActiveDraftEditors.register(editorID) { committed=true }
 ActiveDraftEditors.commitAll()
 precondition(committed,"ActiveDraftEditors.commitAll commits open draft editor")
 committed=false
 ActiveDraftEditors.commitAll()
 precondition(!committed,"ActiveDraftEditors.commitAll clears registry after commit")
 // Original message support: parsed cleanly for reference without leaking into Copy/Mail/Edit.
 let replyWithOriginal="""
 Subject: Re: JCC website forms

 Hey Justin, happy Friday!

 Thanks,
 Shelby

 ---original---
 From: Justin <justin@jccrochester.org>
 Date: Dec 11, 2026 at 11:42 AM

 Hey Shelby, please route Contact and Membership Cancellation to membership@jccrochester.org.
 """
 let origCard=DraftCard(draft:replyWithOriginal)
 precondition(origCard.parts.subject=="Re: JCC website forms","reply subject parsed with original present")
 precondition(origCard.parts.body=="Hey Justin, happy Friday!\n\nThanks,\nShelby","outgoing body excludes original message")
 precondition(origCard.originalMessage?.from=="Justin <justin@jccrochester.org>","original From parsed")
 precondition(origCard.originalMessage?.date=="Dec 11, 2026 at 11:42 AM","original Date parsed")
 precondition(origCard.originalMessage?.body.contains("membership@jccrochester.org")==true,"original body parsed")
 precondition(!DraftCard.strippingOriginal(replyWithOriginal).contains("---original---"),"strippingOriginal drops original block")
 let recomposedWithOrig=DraftCard.compose(subject:"Re: JCC website forms",body:"Sounds good!",original:origCard.originalMessage?.raw)
 let recomposedCard=DraftCard(draft:recomposedWithOrig)
 precondition(recomposedCard.parts.body=="Sounds good!" && recomposedCard.originalMessage?.from=="Justin <justin@jccrochester.org>","editing draft preserves original message")
 print("PASS subject apart, plain and formatted copies, mail link, inline edit replacement, original message block, pendingDraftEdits <app_note> injection, and auto-commit")
 let panel=NSPanel(contentRect:NSRect(x:40,y:80,width:640,height:520),styleMask:[.titled],backing:.buffered,defer:false)
 panel.appearance=NSAppearance(named:.darkAqua)
 panel.contentView=NSHostingView(rootView:MarkdownText(text:reply).environment(\.onEditDraft,{_,_ in}).padding(20).frame(width:640,alignment:.topLeading).background(Color(white:0.1)).environment(\.colorScheme,.dark))
 panel.orderFrontRegardless()
 try await Task.sleep(for:.milliseconds(700))
 let view=panel.contentView!;view.layoutSubtreeIfNeeded()
 let rendered=view.bitmapImageRepForCachingDisplay(in:view.bounds)!
 view.cacheDisplay(in:view.bounds,to:rendered)
 try rendered.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:root).appendingPathComponent("draft-card.png"))
 panel.close()
 print("PASS rendered. Evidence: \(root)/draft-card.png")
}
Task { @MainActor in do {try await run();exit(0)}catch{print(error);exit(1)} }
app.run()
