import AppKit
import CryptoKit
import ScreenCaptureKit
import SwiftUI
import Vision
@testable import ChatterboxTestEngine
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
@MainActor func run() async throws {
    let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CHATTERBOX_DATA_DIR"]!)
    precondition(root.path.hasPrefix("/tmp/chatterbox-push."))
    UserDefaults.standard.setVolatileDomain(["companionEnabled":true,"keepMacAwake":false,"mobilePushConfigured":false,
        "themeBackground":"black", "companionDevices":Data()], forName:UserDefaults.argumentDomain)
    let key = P256.Signing.PrivateKey()
    let credentials = PushCredentials(keyID:"ABCDEFGHIJ",teamID:"9F3MKVW9C5",pem:key.pemRepresentation)
    let jwt = try APNsJWT.make(credentials,now:Date(timeIntervalSince1970:1234))
    let pieces = jwt.split(separator:".").map(String.init)
    func decode(_ s:String)->Data { let v=s.replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/"); return Data(base64Encoded:v+String(repeating:"=",count:(4-v.count%4)%4))! }
    let sig = try P256.Signing.ECDSASignature(rawRepresentation:decode(pieces[2]))
    precondition(key.publicKey.isValidSignature(sig,for:Data((pieces[0]+"."+pieces[1]).utf8)))
    let claims = try JSONSerialization.jsonObject(with:decode(pieces[1])) as! [String:Any]
    precondition(claims["iat"] as? Int == 1234 && claims["iss"] as? String == "9F3MKVW9C5")
    print("PASS ES256 JWT signature and claims")
    let chatID=UUID()
    let event=MobilePush.Event(title:"Private email",body:"Private contents",chat:chatID,kind:"email")
    let redacted = try JSONSerialization.jsonObject(with:MobilePush.payload(event,previews:false,sound:false)) as! [String:Any]
    let redactedData=try JSONSerialization.data(withJSONObject:redacted)
    precondition(!String(decoding:redactedData,as:UTF8.self).contains("Private"))
    precondition(redacted["chat"] as? String == chatID.uuidString)
    let aps=redacted["aps"] as! [String:Any];precondition(aps["sound"]==nil)
    let request=APNsProvider.request(token:String(repeating:"a",count:64),environment:"sandbox",jwt:jwt,payload:Data(),collapse:"test")
    precondition(request.url!.host=="api.sandbox.push.apple.com" && request.value(forHTTPHeaderField:"apns-topic")==APNsProvider.topic)
    // Rich push media metadata sets mutable-content: 1 when previews are on and omits it when previews are off.
    let imgID = UUID()
    let mediaEvent = MobilePush.Event(title: "Playcase ads", body: String(repeating: "a", count: 700), chat: chatID, kind: "replies",
                                      media: [MobilePush.PushMedia(id: imgID, name: "v4-card-01.jpg", revision: "1|200", maxPixels: 540, isImage: true)])
    let richRaw = try MobilePush.payload(mediaEvent, previews: true, sound: true)
    precondition(richRaw.count <= 3600, "Rich push payload must stay under APNs cap")
    let rich = try JSONSerialization.jsonObject(with: richRaw) as! [String: Any]
    let richAps = rich["aps"] as! [String: Any]
    precondition(richAps["mutable-content"] as? Int == 1)
    let richMedia = rich["media"] as? [[String: Any]]
    precondition(richMedia?.count == 1 && richMedia?.first?["id"] as? String == imgID.uuidString && richMedia?.first?["max"] as? Int == 540)
    let privateMedia = try JSONSerialization.jsonObject(with: MobilePush.payload(mediaEvent, previews: false, sound: true)) as! [String: Any]
    precondition((privateMedia["aps"] as! [String: Any])["mutable-content"] == nil && privateMedia["media"] == nil)
    // The key's access list, on a throwaway keychain: exactly the programs named, over an entry
    // anyone could read, and a failed save leaves the old key alone.
    do {
        let file = root.appendingPathComponent("push-test.keychain-db").path
        var made: SecKeychain?
        precondition(SecKeychainCreate(file, 4, "test", false, nil, &made) == errSecSuccess)
        let keychain = made!
        defer { SecKeychainDelete(keychain) }
        let entry: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: PushCredentials.service, kSecAttrAccount: "provider"]
        func readersOfKey() -> [String]? {
            var find = entry; find[kSecMatchSearchList] = [keychain]; find[kSecReturnRef] = true
            var item: CFTypeRef?, access: SecAccess?
            precondition(SecItemCopyMatching(find as CFDictionary, &item) == errSecSuccess)
            precondition(SecKeychainItemCopyAccess(item as! SecKeychainItem, &access) == errSecSuccess)
            let acl = (SecAccessCopyMatchingACLList(access!, kSecACLAuthorizationDecrypt) as! [SecACL])[0]
            var programs: CFArray?, about: CFString?, prompt = SecKeychainPromptSelector()
            precondition(SecACLCopyContents(acl, &programs, &about, &prompt) == errSecSuccess)
            return (programs as? [SecTrustedApplication])?.map { program in
                var path: CFData?; SecTrustedApplicationCopyData(program, &path)
                return String(decoding: (path! as Data).filter { $0 != 0 }, as: UTF8.self)
            }
        }
        func value() -> String? {
            var find = entry; find[kSecMatchSearchList] = [keychain]; find[kSecReturnData] = true
            var data: CFTypeRef?
            _ = KeychainQuietly.run { SecItemCopyMatching(find as CFDictionary, &data) }
            return (data as? Data).map { String(decoding: $0, as: UTF8.self) }
        }
        // As Keychain Access leaves it after "Allow all applications".
        var open: SecAccess?; SecAccessCreate("open" as CFString, nil, &open)
        for acl in SecAccessCopyMatchingACLList(open!, kSecACLAuthorizationDecrypt) as! [SecACL] {
            precondition(SecACLSetContents(acl, nil, "open" as CFString, SecKeychainPromptSelector()) == errSecSuccess)
        }
        var add = entry; add[kSecUseKeychain] = keychain; add[kSecValueData] = Data("old".utf8); add[kSecAttrAccess] = open!
        precondition(SecItemAdd(add as CFDictionary, nil) == errSecSuccess)
        precondition(readersOfKey() == nil, "anyone")
        let me = Bundle.main.executableURL!.path
        do { try PushCredentials.store(Data("bad".utf8), readers: [me, "/nowhere/chatterboxd"], in: keychain); preconditionFailure("saved for a missing program") }
        catch { precondition(value() == "old") }
        try PushCredentials.store(Data("new".utf8), readers: [me, "/bin/ls"], in: keychain)
        precondition(readersOfKey() == [Bundle.main.bundlePath, "/bin/ls"],  // an app goes by its bundle
                     "\(String(describing: readersOfKey()))")
        precondition(value() == "new")
        let bin = root.appendingPathComponent("Fake.app/Contents/MacOS")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        precondition(PushCredentials.readers(executable: bin.appendingPathComponent("Chatterbox")).isEmpty)
        let daemon = bin.appendingPathComponent(Flavor.current.daemonName)
        try FileManager.default.copyItem(atPath: "/bin/ls", toPath: daemon.path)
        for program in ["Chatterbox", Flavor.current.daemonName] {
            precondition(PushCredentials.readers(executable: bin.appendingPathComponent(program)) == [root.appendingPathComponent("Fake.app").path, daemon.path])
        }
        print("PASS the push key is readable by the app and its service only, and a failed save keeps the old one")
    }
    // Two Macs, one phone: each alert says which Mac, and only the same news replaces itself.
    let named = try JSONSerialization.jsonObject(with: MobilePush.payload(event, previews: true, sound: true, host: "primary", label: "Studio")) as! [String: Any]
    precondition(named["host"] as? String == "primary")
    precondition(((named["aps"] as! [String: Any])["alert"] as! [String: Any])["subtitle"] as? String == "Studio")
    precondition(redacted["host"] == nil && (aps["alert"] as! [String: Any])["subtitle"] == nil, "older phones get what they did")
    var numbered = event; numbered.id = "event-7"
    let macA = MobilePush.collapseID(numbered, host: "primary"), macB = MobilePush.collapseID(numbered, host: UUID().uuidString)
    precondition(macA != macB && macA == MobilePush.collapseID(numbered, host: "primary") && macA.utf8.count <= 64)
    precondition(MobilePush.collapseID(numbered, host: nil) == "event-7")
    let reset = Date(timeIntervalSince1970: 1_800_000_000)
    func warning(_ left: Double, _ resets: Date) -> UsageWarning {
        UsageWarning(backend: .claude, window: UsageWindow(id: "five_hour", label: "5-hour", utilization: 1 - left, resetsAt: resets), left: left)
    }
    let usage = warning(0.2, reset).pushIdentity
    precondition(usage == warning(0.2, reset.addingTimeInterval(40)).pushIdentity && usage.utf8.count <= 64)
    precondition(usage != warning(0.05, reset).pushIdentity && usage != warning(0.2, reset.addingTimeInterval(18_000)).pushIdentity)
    let limit = MobilePush.Event(title: "t", body: "b", chat: nil, kind: "usage", id: usage)
    precondition(MobilePush.collapseID(limit, host: "primary") == MobilePush.collapseID(limit, host: UUID().uuidString))
    // A phone paired twice with this Mac gets one alert, through the pairing it used last.
    func phone(_ name: String, _ token: String, seen: TimeInterval) throws -> CompanionServer.Device {
        var device = try JSONDecoder().decode(CompanionServer.Device.self, from: JSONSerialization.data(withJSONObject:
            ["id": UUID().uuidString, "name": name, "tokenHash": "hash", "pairedAt": 0, "lastSeen": seen]))
        device.push = Companion.PushRegistration(token: String(repeating: token, count: 64), environment: "sandbox", enabled: true)
        return device
    }
    let phones = try [phone("old", "a", seen: 10), phone("new", "a", seen: 20), phone("duo", "c", seen: 5)]
    precondition(MobilePush.targets(phones, for: event).map(\.name) == ["new", "duo"])
    var toOld = event; toOld.target = phones[0].id
    precondition(MobilePush.targets(phones, for: toOld).map(\.name) == ["old"])
    print("PASS alerts from two Macs: who sent it, what replaces what, one per phone")
    // Binary batch framing round-trip (in-memory and streaming disk reader >64 KB + 0-byte skip).
    let f1 = UUID(), f2 = UUID(), f3 = UUID()
    let bigPayload = Data((0..<140_000).map { UInt8($0 & 0xFF) })
    let framed = MobileSharedMedia.encodeBatchFrame(id: f1, data: Data([1, 2, 3]))
        + MobileSharedMedia.encodeBatchFrame(id: f3, data: Data())
        + MobileSharedMedia.encodeBatchFrame(id: f2, data: bigPayload)
    let decoded = MobileSharedMedia.decodeBatchFrames(framed)
    precondition(decoded.count == 2 && decoded[0].id == f1 && decoded[0].data == Data([1, 2, 3]) && decoded[1].id == f2 && decoded[1].data == bigPayload)
    let batchFile = root.appendingPathComponent("batch.bin")
    try framed.write(to: batchFile)
    let out1 = root.appendingPathComponent("out1.bin")
    let out2 = root.appendingPathComponent("out2.bin")
    let streamed = MobileSharedMedia.streamBatchFrames(from: batchFile) { id in
        id == f1 ? out1 : id == f2 ? out2 : nil
    }
    let out1Data = try Data(contentsOf: out1)
    let out2Data = try Data(contentsOf: out2)
    precondition(streamed.count == 2 && out1Data == Data([1, 2, 3]) && out2Data == bigPayload)
    print("PASS payload privacy, rich push mutable-content/media, batch framing, deep-link chat ID and APNs request headers")
    _ = AppModel()
    CompanionServer.shared.setEnabled(true)
    try await Task.sleep(for:.milliseconds(400))
    func call(_ path:String,method:String="POST",body:Data?=nil,token:String?=nil) async throws -> (Data,Int) {
        var r=URLRequest(url:URL(string:"http://127.0.0.1:\(CompanionServer.port)"+path)!);r.httpMethod=method;r.httpBody=body
        if let token {r.setValue(token,forHTTPHeaderField:Companion.tokenHeader)}
        let (data,response)=try await URLSession.shared.data(for:r);return(data,(response as! HTTPURLResponse).statusCode)
    }
    let registration=Companion.PushRegistration(token:String(repeating:"b",count:64),environment:"sandbox",enabled:true)
    let encoded=try JSONEncoder().encode(registration)
    let unauth=try await call("/v1/push",body:encoded);precondition(unauth.1==401)
    let paired=try await call("/v1/pair",body:JSONEncoder().encode(Companion.PairRequest(code:CompanionServer.shared.pairingCode,deviceName:"Push test")))
    let pair=try Companion.decoder.decode(Companion.PairResponse.self,from:paired.0)
    let invalid=try await call("/v1/push",body:Data("{\"token\":\"bad\",\"environment\":\"production\",\"enabled\":true}".utf8),token:pair.token);precondition(invalid.1==400)
    let accepted=try await call("/v1/push",body:encoded,token:pair.token);precondition(accepted.1==200)
    precondition(CompanionServer.shared.devices.first!.push==registration)
    let answer=try Companion.decoder.decode(Companion.PushReply.self,from:accepted.0);precondition(answer.ok && answer.sends==false,"no push key here, and the phone is told")
    var hosted=registration;hosted.host="primary";hosted.label=String(repeating:"n",count:90)
    let withHost=try await call("/v1/push",body:JSONEncoder().encode(hosted),token:pair.token);precondition(withHost.1==200)
    precondition(CompanionServer.shared.devices.first!.push?.host=="primary" && CompanionServer.shared.devices.first!.push?.label?.count==60)
    hosted.host="not a key!"
    let badHost=try await call("/v1/push",body:JSONEncoder().encode(hosted),token:pair.token);precondition(badHost.1==400)
    var disabled=registration;disabled.enabled=false
    let off=try await call("/v1/push",body:JSONEncoder().encode(disabled),token:pair.token);precondition(off.1==200 && CompanionServer.shared.devices.first!.push?.enabled==false)
    let oldData=try JSONSerialization.data(withJSONObject:["id":UUID().uuidString,"name":"Old phone","tokenHash":"hash","pairedAt":0])
    let oldDevice=try JSONDecoder().decode(CompanionServer.Device.self,from:oldData)
    precondition(oldDevice.push==nil)
    let deleted=try await call("/v1/push",method:"DELETE",token:pair.token);precondition(deleted.1==200 && CompanionServer.shared.devices.first!.push==nil)
    CompanionServer.shared.forget(CompanionServer.shared.devices.first!)
    let revoked=try await call("/v1/push",body:encoded,token:pair.token);precondition(revoked.1==401)
    print("PASS pairing-auth registration, invalid-token rejection, disable, deletion, revocation and old-device decoding")
    CompanionServer.shared.setEnabled(false)
    let panel=NSPanel(contentRect:NSRect(x:20,y:20,width:640,height:700),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
    panel.appearance=NSAppearance(named:.darkAqua)
    func capture(_ window:NSWindow,_ name:String) async throws {
        try await Task.sleep(for:.seconds(2))
        let cg=windowImage(window)
        try NSBitmapImageRep(cgImage:cg).representation(using:.png,properties:[:])!.write(to:root.appendingPathComponent(name+".png"))
    }
    panel.contentView=NSHostingView(rootView:Form{MobilePushSettings()}.formStyle(.grouped));panel.orderFrontRegardless()
    try await capture(panel,"setup")
    panel.orderOut(nil)
    print("PASS rendered Mac push setup (review screenshot)")
}
Task {do {try await run();exit(0)}catch{print("FAIL \(error)");exit(1)}}
app.run()

/// The window server's image of one of this process's own windows. Needs no screen-recording
/// permission, which ScreenCaptureKit now asks for even for your own windows.
func windowImage(_ window: NSWindow) -> CGImage {
    window.displayIfNeeded()
    typealias CaptureFn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    let capture = unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"), to: CaptureFn.self)
    guard let image = capture(.null, 8, UInt32(window.windowNumber), 1 | 8)?.takeRetainedValue() else { fatalError("Couldn't capture the test window") }
    return image
}
