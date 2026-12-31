import ImageIO
import AppKit
import Foundation
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
@MainActor func run() async throws {
 let root=ProcessInfo.processInfo.environment["CHATTERBOX_DATA_DIR"]!
 precondition(root.hasPrefix("/tmp/chatterbox-pdf-mac."))
 UserDefaults.standard.setVolatileDomain(["companionEnabled":true,"notifyNeeds":false,"notifyFinished":false,"keepMacAwake":false],forName:UserDefaults.argumentDomain)
 let model=AppModel();let chat=model.newChat(backend:.claude)
 let url=URL(fileURLWithPath:root).appendingPathComponent("Review proof.pdf")
 var box=CGRect(x:0,y:0,width:612,height:792)
 let context=CGContext(url as CFURL,mediaBox:&box,nil)!
 for _ in 0..<3 {context.beginPDFPage(nil);context.setFillColor(NSColor.blue.cgColor);context.fill(box);context.endPDFPage()};context.closePDF()
 // A large file exercises multiple bounded chunks rather than a single whole-file response.
 let handle=try FileHandle(forWritingTo:url);try handle.seekToEnd();try handle.write(contentsOf:Data(repeating:32,count:8*1024*1024));try handle.close()
 let text="Review [Review PDF](<\(url.path)>)."
 let item=DisplayItem(kind:.assistant,text:text)
 chat.appendItem(item)
 let mapped=CompanionMapper.item(item,folder:root)
 let original=try Data(contentsOf:url)
 precondition(mapped.attachments.count==1 && mapped.attachments[0].byteCount==Int64(original.count))
 let id=mapped.attachments[0].id
 precondition(mapped.text.contains("chatterbox-document://\(id.uuidString)"))
 precondition(item.text==text)
 let relative=CompanionMapper.item(DisplayItem(kind:.assistant,text:"[Review PDF](Review%20proof.pdf)"),folder:root)
 precondition(relative.text.contains("chatterbox-document://"))
 // Paired like a phone, over the phone port.
 try await Task.sleep(for:.milliseconds(500))
 var pair=URLRequest(url:URL(string:"http://127.0.0.1:\(CompanionServer.port)/v1/pair")!);pair.httpMethod="POST"
 pair.httpBody=try Companion.encoder.encode(Companion.PairRequest(code:CompanionServer.shared.pairingCode,deviceName:"PDF fixture"))
 let (paired,_)=try await URLSession.shared.data(for:pair)
 let token=try Companion.decoder.decode(Companion.PairResponse.self,from:paired).token
 func request(_ path:String,authenticated:Bool=true) async throws -> (Data,Int) {
  var r=URLRequest(url:URL(string:"http://127.0.0.1:\(CompanionServer.port)"+path)!)
  if authenticated {r.setValue(token,forHTTPHeaderField:Companion.tokenHeader)}
  let (data,response)=try await URLSession.shared.data(for:r);return (data,(response as! HTTPURLResponse).statusCode)
 }
 let path="/v1/chats/\(chat.id.uuidString)/files/\(id.uuidString)"
 let unauthorized=try await request(path,authenticated:false);precondition(unauthorized.1==401)
 let unknown=try await request("/v1/chats/\(chat.id.uuidString)/files/\(UUID().uuidString)");precondition(unknown.1==404)
 async let transfer = request(path)
 let list = try await request("/v1/chats"); precondition(list.1 == 200)
 let download = try await transfer;precondition(download.1==200 && download.0 == original)
 let attachment=Attachment(name:"Review proof.pdf",path:url.path,mediaType:"application/pdf",kind:.pdf)
 chat.appendItem(DisplayItem(kind:.user,text:"Attached proof",attachments:[attachment]))
 let attached=try await request("/v1/chats/\(chat.id.uuidString)/files/\(attachment.id.uuidString)")
 precondition(attached.1==200 && attached.0==original)
 let imageURL=URL(fileURLWithPath:root).appendingPathComponent("existing-image.png")
 let bitmap=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:640,pixelsHigh:480,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
 let graphics=NSGraphicsContext(bitmapImageRep:bitmap)!
 NSGraphicsContext.saveGraphicsState();NSGraphicsContext.current=graphics
 NSColor.blue.setFill();NSRect(x:0,y:0,width:640,height:480).fill()
 NSGraphicsContext.restoreGraphicsState()
 let pixels=bitmap.representation(using:.png,properties:[:])!
 try pixels.write(to:imageURL)
 let image=Attachment(name:"existing-image.png",path:imageURL.path,mediaType:"image/png",kind:.image)
 chat.appendItem(DisplayItem(kind:.user,text:"Attached image",attachments:[image]))
 let existingImage=try await request("/v1/chats/\(chat.id.uuidString)/files/\(image.id.uuidString)")
 precondition(existingImage.1==200 && existingImage.0==pixels)
 let thumbnail=CompanionMapper.summary(chat).thumbnail!
 precondition(thumbnail.id==ChatSession.mediaID(imageURL.path))
 let thumbPath="/v1/chats/\(chat.id.uuidString)/thumbnail/\(thumbnail.id.uuidString)"
 let thumb=try await request(thumbPath)
 precondition(thumb.1==200)
 let thumbSource=CGImageSourceCreateWithData(thumb.0 as CFData,nil)!
 let thumbImage=CGImageSourceCreateImageAtIndex(thumbSource,0,nil)!
 precondition(thumbImage.width == 320 && thumbImage.height == 240)
 let thumbUnauthorized=try await request(thumbPath,authenticated:false);precondition(thumbUnauthorized.1==401)
 // Images for the chat at the phone's size: a large render comes resized (JPEG without
 // transparency), the original without ?max, and an image already small comes as it is.
 func pixelSize(_ data:Data)->(Int,Int) { let i=CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(data as CFData,nil)!,0,nil)!; return (i.width,i.height) }
 let render=URL(fileURLWithPath:root).appendingPathComponent("hero-render.jpg")
 let big=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:3000,pixelsHigh:2000,bitsPerSample:8,samplesPerPixel:3,hasAlpha:false,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
 try big.representation(using:.jpeg,properties:[.compressionFactor:0.9])!.write(to:render)
 let reply=DisplayItem(kind:.assistant,text:"Here it is: [render](<\(render.path)>)",phase:.final)
 chat.appendItem(reply)
 let mappedReply=CompanionMapper.item(reply,folder:root)
 guard let renderFile=mappedReply.attachments.first(where:{$0.isImage && $0.name=="hero-render.jpg"}) else { print("FAIL: the render travels with the reply: \(mappedReply.attachments.map(\.name)) refs \(PathLinks.referencedFiles(in:reply.text,folder:root)) text \(reply.text)");exit(1) }
 precondition(renderFile.revision != nil,"a pointed-to image carries a revision")
 let renderPath="/v1/chats/\(chat.id.uuidString)/files/\(renderFile.id.uuidString)"
 let sized=try await request(renderPath+"?max=1200");precondition(sized.1==200)
 precondition(pixelSize(sized.0)==(1200,800),"resized to 1200 on its longer side: \(pixelSize(sized.0))")
 let full=try await request(renderPath);let renderBytes=try Data(contentsOf:render);precondition(full.1==200 && full.0==renderBytes,"the original without ?max")
 precondition(sized.0.count < full.0.count,"the chat-size copy is smaller")
 let small=try await request("/v1/chats/\(chat.id.uuidString)/files/\(image.id.uuidString)?max=1200")
 precondition(small.1==200 && small.0==pixels,"an image already small comes as it is")
 print("PASS: chat-size images (\(sized.0.count / 1024) KB instead of \(full.0.count / 1024) KB), originals, and small images as they are")
 let other=model.newChat(backend:.claude)
 let cross=try await request("/v1/chats/\(other.id.uuidString)/files/\(id.uuidString)");precondition(cross.1==404)
 let crossThumb=try await request("/v1/chats/\(other.id.uuidString)/thumbnail/\(thumbnail.id.uuidString)");precondition(crossThumb.1==404)
 // An old chat with three destinations in a single paragraph. A file name in
 // backticks alone must not make arbitrary documents available on the phone.
 let work = URL(fileURLWithPath:root).resolvingSymlinksInPath().appendingPathComponent("Old session")
 try FileManager.default.createDirectory(at:work,withIntermediateDirectories:true)
 let page = work.appendingPathComponent("compare (six).html")
 let sheet = work.appendingPathComponent("shoot-4x2.png")
 let archive = work.appendingPathComponent("art assets.zip")
 let notes = work.appendingPathComponent("notes.txt")
 let hidden = work.appendingPathComponent(".private")
 let alias = work.appendingPathComponent("hidden-alias.txt")
 try FileManager.default.createSymbolicLink(at:alias,withDestinationURL:hidden)
 try Data("<button>Compare sizes</button>".utf8).write(to:page)
 try pixels.write(to:sheet)
 try Data([80,75,3,4,0,255,10]).write(to:archive)
 try Data("Notes".utf8).write(to:notes)
 try Data("private".utf8).write(to:hidden)
 let links = "[Compare all six sizes](<\(page.path)>) · [48×48 sprite sheet](\(sheet.path)) · [Download all assets](\(archive.absoluteString))"
 let local = DisplayItem(kind:.assistant,text:links,phase:.final)
 chat.appendItem(local)
 let projection = CompanionMapper.item(local,folder:work.path)
 precondition(local.text==links && !projection.text.contains(work.path))
 precondition(projection.text.components(separatedBy:"chatterbox-document://").count==4)
 precondition(projection.attachments.count==3 && projection.attachments.filter(\.isImage).count==1)
 for file in [page,sheet,archive] {
  let f=projection.attachments.first { $0.name==file.lastPathComponent }!
  precondition(projection.text.contains("](chatterbox-document://\(f.id.uuidString))"))
  let filePath="/v1/chats/\(chat.id.uuidString)/files/\(f.id.uuidString)"
  let got=try await request(filePath)
  let expected=try Data(contentsOf:file)
  precondition(got.1==200 && got.0==expected)
  let wrong=try await request("/v1/chats/\(other.id.uuidString)/files/\(f.id.uuidString)")
  let denied=try await request(filePath,authenticated:false)
  precondition(wrong.1==404 && denied.1==401)
 }
 let unlisted=try await request("/v1/chats/\(chat.id.uuidString)/files/\(ChatSession.mediaID(notes.path).uuidString)")
 precondition(unlisted.1==404)
 let restricted="[web](https://example.test/page.html) [folder](\(work.path)) [alias](\(alias.path)) [private](\(hidden.path)) [gone](missing.zip) `\(notes.path)`"
 let untouched=CompanionMapper.item(DisplayItem(kind:.assistant,text:restricted,phase:.final),folder:work.path)
 precondition(untouched.attachments.isEmpty && untouched.text==restricted)
 let rel=CompanionMapper.item(DisplayItem(kind:.assistant,text:"[ZIP](art%20assets.zip) [Notes](notes.txt) [Again](notes.txt)",phase:.final),folder:work.path)
 precondition(rel.attachments.count==2 && rel.text.components(separatedBy:"chatterbox-document://").count==4)
 // A report comes with its picture folded in; the original on the Mac isn't touched.
 let report = work.appendingPathComponent("report.html"), reportText = "<html><head></head><body><img src=\"shoot-4x2.png\"></body></html>"
 try Data(reportText.utf8).write(to:report)
 let reportItem = DisplayItem(kind:.assistant,text:"[Report](report.html)",phase:.final)
 let reportChat = model.newChat(backend:.claude); reportChat.appendItem(DisplayItem(kind:.assistant,text:"[Report](<\(report.path)>)",phase:.final))
 precondition(CompanionMapper.item(reportItem,folder:work.path).attachments.count==1)
 let packed = try await request("/v1/chats/\(reportChat.id.uuidString)/files/\(ChatSession.mediaID(report.path).uuidString)")
 let packedText = String(decoding:packed.0,as:UTF8.self)
 precondition(packed.1==200 && packedText.contains("src=\"data:image/png;base64,\(pixels.base64EncodedString())\""),"the picture travels in the page")
 let kept = try String(contentsOf:report,encoding:.utf8); precondition(kept==reportText)
 print("PASS: a report's picture comes with it")
 try FileManager.default.removeItem(at:archive)
 let gone = try await request("/v1/chats/\(chat.id.uuidString)/files/\(ChatSession.mediaID(archive.path).uuidString)")
 precondition(gone.1==404)
 print("PASS: HTML, image and ZIP links, exact transfers, names with parentheses/spaces, relative paths, duplicates, cross-chat and unlisted file rejection")
 try FileManager.default.removeItem(at:url)
 let missing=try await request(path);precondition(missing.1==404)
 print("PASS: portable relative/absolute links, unchanged transcript, authenticated byte-identical 8 MiB transfer, cross-chat/unknown/missing rejection, attachment and image transfer compatibility")
}
Task { @MainActor in
 do {try await run();exit(0)}catch{print("FAIL: \(error)");exit(1)}
}
app.run()
