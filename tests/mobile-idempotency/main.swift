import AppKit
import Foundation
import CryptoKit
@testable import ChatterboxTestEngine

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

@MainActor func run() async throws {
    func hash(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format:"%02x", $0) }.joined()
    }
    let old = CompanionServer.Device(name: "Old", tokenHash: hash("old"))
    let pending = CompanionServer.Device(name: "New", tokenHash: hash("secure"), encrypted: true, replacing: old.id)
    let seeded = try JSONEncoder().encode([old, pending])
    UserDefaults.standard.setVolatileDomain(["companionEnabled":true,"keepMacAwake":false,"companionDevices":seeded], forName: UserDefaults.argumentDomain)
    let model = AppModel()
    let server = CompanionServer.shared
    server.model = model
    func checkAccess(_ value: String, authenticated: Bool = false) -> Int {
        let req = HTTPRequest(method: "GET", path: "/v1/addresses", query: [:],
                              headers: [Companion.tokenHeader.lowercased():value, "x-chatterbox-gateway":"spoof"],
                              body: Data(), fromGateway: authenticated)
        return server.respond(to: req).status
    }
    precondition(checkAccess("old") == 200)
    precondition(checkAccess("old", authenticated: true) == 401)
    precondition(checkAccess("secure") == 401)
    precondition(server.device(forToken: "secure") == nil)
    precondition(checkAccess("old") == 200)
    precondition(checkAccess("secure", authenticated: true) == 200)
    precondition(checkAccess("secure") == 401)
    precondition(checkAccess("old") == 401)
    server.forget(pending)
    precondition(checkAccess("secure", authenticated: true) == 401)
    print("PASS old phone held until certificate proof, no downgrade or connector reuse, old pairing retired and new device revocable")
    server.start()
    for _ in 0..<100 where !server.isRunning { try await Task.sleep(for:.milliseconds(30)) }
    precondition(server.isRunning, "Isolated server failed to start")
    let port = CompanionServer.port
    func make(_ host: String, _ path: String, _ method: String, _ body: Data = Data(), _ token: String? = nil) -> URLRequest {
        var r = URLRequest(url: URL(string:"http://\(host):\(port)\(path)")!)
        r.httpMethod = method; r.httpBody = method == "GET" ? nil : body
        r.timeoutInterval = 3; r.cachePolicy = .reloadIgnoringLocalCacheData
        if let token { r.setValue(token,forHTTPHeaderField:Companion.tokenHeader) }
        return r
    }
    let pairing = try Companion.encoder.encode(Companion.PairRequest(code:server.pairingCode,deviceName:"Idempotency fixture"))
    let pair = try await URLSession.shared.data(for:make("127.0.0.1","/v1/pair","POST",pairing))
    precondition((pair.1 as! HTTPURLResponse).statusCode == 200)
    let token = try Companion.decoder.decode(Companion.PairResponse.self,from:pair.0).token
    func validate(_ data: Data, _ response: URLResponse) throws {
        let http = response as! HTTPURLResponse
        if http.statusCode != 200 { throw CompanionRetry.Failure(message:String(data:data,encoding:.utf8) ?? "error") }
    }
    // An icon-only change must invalidate a conditional chat-list GET even if
    // no chat has changed. Use the fixture's volatile overrides exclusively.
    func iconList(_ since: Int? = nil) async throws -> Companion.ChatList {
        let path = "/v1/chats" + (since.map { "?since=\($0)" } ?? "")
        let (data, response) = try await URLSession.shared.data(for: make("127.0.0.1", path, "GET", Data(), token))
        try validate(data, response)
        return try Companion.decoder.decode(Companion.ChatList.self, from: data)
    }
    var overrides = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
    let original = overrides
    overrides[MacToolbarView.preferenceKey] = [String: String]()
    UserDefaults.standard.setVolatileDomain(overrides, forName: UserDefaults.argumentDomain)
    let initial = try await iconList()
    precondition(initial.viewIcons == [:], "initial icons \(String(describing: initial.viewIcons)) from \(CompanionMapper.viewIcons)")
    overrides[MacToolbarView.preferenceKey] = ["hubs":"square.grid.2x2","agents":"brain","unrelated":"other"]
    UserDefaults.standard.setVolatileDomain(overrides, forName: UserDefaults.argumentDomain)
    let customized = try await iconList(initial.revision)
    precondition(customized.revision > initial.revision && customized.viewIcons == ["hubs":"square.grid.2x2","agents":"brain"])
    let cachedRequest = make("127.0.0.1", "/v1/chats?since=\(customized.revision)", "GET", Data(), token)
    let cached = try await URLSession.shared.data(for: cachedRequest)
    let unchanged = try Companion.decoder.decode(Companion.Unchanged.self, from: cached.0)
    precondition(unchanged.unchanged)
    UserDefaults.standard.setVolatileDomain(original, forName: UserDefaults.argumentDomain)
    let reset = try await iconList(customized.revision)
    precondition(reset.revision > customized.revision && reset.viewIcons == [:])
    print("PASS paired chat list publishes only known icons, invalidates on icon changes, caches and resets")
    func writeColors(_ data: Data, _ auth: String?, _ code: Int) async throws -> Data {
        let (bytes, response) = try await URLSession.shared.data(for: make("127.0.0.1","/v1/model-colors","POST",data,auth))
        precondition((response as? HTTPURLResponse)?.statusCode == code)
        return bytes
    }
    var colors = Companion.ModelColors()
    colors.edit(["claude":"pink","bedrock":"#10A37F"])
    let encoded = try Companion.encoder.encode(colors)
    _ = try await writeColors(encoded,nil,401)
    _ = try await writeColors(Data(#"{"choices":{"queued":{"value":"purple","changed":1}}}"#.utf8),token,400)
    let saved = try await writeColors(encoded,token,200)
    let stored = try Companion.decoder.decode(Companion.ModelColors.self, from:saved)
    precondition(stored==colors)
    let changed = try await iconList(reset.revision)
    precondition(changed.modelColors == stored && changed.revision > reset.revision)
    _ = try await writeColors(encoded,token,200)
    let stable = try await iconList()
    precondition(stable.revision == changed.revision)
    print("PASS model colors require pairing, exclude unrelated preferences and invalidate lists once")
    var posts: [(String,String?)] = []
    var discarded: Data?
    func lostReply(_ path: String, body: Data, afterFirst: () -> Void = {}) async throws -> Companion.ChatDetail {
        var first = true
        let result = try await CompanionRetry.load(hosts:["127.0.0.1","localhost"],method:"POST",request:{host,probe in
            make(host,probe ? "/v1/addresses" : path,probe ? "GET" : "POST",body,token)
        },validate:validate,send:{ request in
            let result = try await URLSession.shared.data(for:request)
            if request.httpMethod == "POST" {
                posts.append((request.url!.host!,request.value(forHTTPHeaderField:CompanionRetry.operationHeader)))
                if first {
                    first = false; discarded = result.0; afterFirst()
                    throw URLError(.networkConnectionLost) // Mac applied it; caller loses the entire reply.
                }
                precondition(result.0 == discarded, "Retry didn't return original response bytes")
            }
            return result
        })
        precondition(result.host == "localhost")
        let two = posts.suffix(2)
        precondition(two.count == 2 && two.first!.1 != nil && two.first!.1 == two.last!.1)
        return try Companion.decoder.decode(Companion.ChatDetail.self,from:result.data)
    }
    let regular = model.newChat(backend:.codex)
    regular.isRunning = true // Queue only: no paid model or agent process.
    for chat in [regular] {
        let body = try Companion.encoder.encode(Companion.SendRequest(text:"Intentional identical text"))
        let before = chat.items.filter{$0.kind == .user}.count
        _ = try await lostReply("/v1/chats/\(chat.id)/messages",body:body)
        precondition(chat.items.filter{$0.kind == .user}.count == before+1)
        let firstID = posts.last!.1
        _ = try await lostReply("/v1/chats/\(chat.id)/messages",body:body)
        precondition(chat.items.filter{$0.kind == .user}.count == before+2 && posts.last!.1 != firstID,
                     "Intentional repeated message was deduped by text")
    }
    let count = model.sessions.count
    let created = try await lostReply("/v1/chats",body:Data("{\"backend\":\"codex\"}".utf8),afterFirst:{
        // Make a newly created chat nonempty so a second accidental create cannot be
        // hidden by the app's normal empty-chat reuse.
        model.sessions.first(where:{$0.items.isEmpty && !$0.isRunning})?.appendItem(.init(kind:.assistant,text:"Fixture changed after lost create reply"))
    })
    precondition(model.sessions.count == count+1 && model.sessions.contains{$0.id == created.summary.id})
    let sidechatCount = model.sessions.count
    let selected = model.selectedID
    let named = Companion.NewChatRequest(project: regular.id, title: "Launch ideas")
    let sidechat = try await lostReply("/v1/chats", body: Companion.encoder.encode(named))
    precondition(model.sessions.count == sidechatCount + 1 && model.selectedID == selected)
    precondition(sidechat.summary.sidechatOf == regular.id && sidechat.summary.title == "Launch ideas")
    precondition(model.sessions.contains { $0.id == sidechat.summary.id && $0.title == "Launch ideas" })
    print("PASS a named sidechat keeps its parent and title across a lost creation reply")
    regular.isRunning = false
    let forksBefore = model.sessions.count
    let fork = try await lostReply("/v1/chats/\(regular.id)/fork",body:Data("{}".utf8))
    precondition(model.sessions.count == forksBefore+1 && fork.summary.id != regular.id)
    print("PASS actual authenticated HTTP routes: dropped message replies for ordinary, creates and forks; one effect, same original response; intentional same text gets distinct IDs")

    // Ledger faults, without a real chat mutation.
    let clock = Date(timeIntervalSince1970:1000)
    let ledger = CompanionMutationLedger(maxEntries:2,maxBytes:20)
    let device = UUID(), operation = UUID()
    func req(_ ledger:CompanionMutationLedger, _ op:UUID = operation, _ text:String = "hello", time:Date = clock) -> HTTPRequest {
        var h = ledger.headers(now:time).reduce(into:[String:String]()){$0[$1.key.lowercased()]=$1.value}
        h[CompanionRetry.operationHeader.lowercased()] = op.uuidString
        return .init(method:"POST",path:"/v1/chats/test/messages",query:[:],headers:h,body:Data(text.utf8))
    }
    var effects = 0
    func effect() -> HTTPResponse { effects += 1; return .init(status:200,contentType:"text/plain",body:Data("ok".utf8)) }
    let request = req(ledger)
    precondition(ledger.respond(device:device,request:request,now:clock,execute:effect).status == 200)
    precondition(ledger.respond(device:device,request:request,now:clock,execute:effect).status == 200 && effects == 1)
    precondition(ledger.respond(device:device,request:req(ledger,operation,"different"),now:clock,execute:effect).status == 409 && effects == 1)
    precondition(ledger.respond(device:UUID(),request:request,now:clock,execute:effect).status == 200 && effects == 2)
    precondition(ledger.respond(device:device,request:req(ledger,UUID()),now:clock,execute:effect).status == 503 && effects == 2)
    let expired = Date(timeIntervalSince1970:1600)
    precondition(ledger.respond(device:device,request:request,now:expired,execute:effect).status == 409 && effects == 2)
    let restarted = CompanionMutationLedger()
    precondition(restarted.respond(device:device,request:request,now:clock,execute:effect).status == 409 && effects == 2)
    let small = CompanionMutationLedger(maxBytes:1)
    let largeRequest = req(small)
    precondition(small.respond(device:device,request:largeRequest,now:clock,execute:effect).status == 200)
    let largeCount = effects
    precondition(small.respond(device:device,request:largeRequest,now:clock,execute:effect).status == 409 && effects == largeCount)
    let nowRequest = req(ledger,UUID(),time:expired)
    precondition(ledger.respond(device:device,request:nowRequest,now:expired,execute:effect).status == 200)
    precondition(ledger.respond(device:device,request:request,now:expired,execute:effect).status == 409)
    print("PASS device isolation, payload conflict, bounds, expiry/eviction, incarnation restart, oversize tombstone")

    for scenario in ["legacy","restart","exhausted","http-error"] {
        var attempts = 0; var probes = 0
        let epoch = UUID().uuidString
        do {
            _ = try await CompanionRetry.load(hosts:["first","second"],method:"POST",request:{host,probe in
                make(host,probe ? "/v1/addresses":"/v1/chats","POST") // Fixture distinguishes path.
            },validate:validate,send:{request in
                let probe = request.url!.path == "/v1/addresses"
                var headers = [String:String]()
                if probe {
                    probes += 1
                    if scenario != "legacy" {
                        headers = [CompanionRetry.versionHeader:"1",CompanionRetry.incarnationHeader:scenario == "restart" && probes == 2 ? UUID().uuidString:epoch,CompanionRetry.issuedHeader:"1000"]
                    }
                    return (Data("{}".utf8),HTTPURLResponse(url:request.url!,statusCode:200,httpVersion:nil,headerFields:headers)!)
                }
                attempts += 1
                if scenario == "http-error" {
                    return (Data("rejected".utf8),HTTPURLResponse(url:request.url!,statusCode:400,httpVersion:nil,headerFields:nil)!)
                }
                throw URLError(.networkConnectionLost)
            })
            preconditionFailure("Uncertain request returned success")
        } catch {
            precondition(scenario == "http-error" ? error.localizedDescription == "rejected" : error.localizedDescription.contains("check the session"))
        }
        precondition(attempts == (scenario == "exhausted" ? 2:1))
    }
    print("PASS legacy single attempt, changed incarnation fallback refusal, exhausted retries uncertainty, definitive HTTP failure not retried")
    do {
        let _: Companion.ChatDetail = try CompanionRetry.decode(Companion.ChatDetail.self,data:Data(),method:"POST")
        preconditionFailure("Unreadable mutation reply accepted")
    } catch { precondition(error.localizedDescription.contains("check the session")) }
    print("PASS unreadable successful mutation reply reports uncertainty")
    // Authorization is checked before cached responses can be retrieved.
    let unauthorized = try await URLSession.shared.data(for:make("127.0.0.1","/v1/chats/\(regular.id)/fork","POST",Data("{}".utf8),"revoked-token"))
    precondition((unauthorized.1 as! HTTPURLResponse).statusCode == 401)
    print("PASS unauthenticated mutation rejected before replay")
    // Images and files: a dead address (home Wi-Fi when away) is found by the quick check, not
    // by waiting out the image's minute; the image goes to the address that answers.
    do {
        var sent: [(String, String)] = []
        func image(_ checkFirst: Bool) async throws -> String {
            sent = []
            return try await CompanionRetry.load(hosts:["dead","alive"],method:"GET",request:{host,probe in
                make(host,probe ? "/v1/addresses":"/v1/chats/x/files/y","GET")
            },validate:{_,_ in},checkFirst:{_ in checkFirst},send:{request in
                sent.append((request.url!.host!,request.url!.path))
                if request.url!.host == "dead" { throw URLError(.timedOut) }
                return (Data("image".utf8),HTTPURLResponse(url:request.url!,statusCode:200,httpVersion:nil,headerFields:nil)!)
            }).host
        }
        let checked = try await image(true)
        precondition(checked == "alive")
        precondition(sent.map{$0.0+$0.1} == ["dead/v1/addresses","alive/v1/addresses","alive/v1/chats/x/files/y"],
                     "only the quick check goes to the dead address: \(sent)")
        let unchecked = try await image(false)
        precondition(unchecked == "alive" && sent.first!.1 == "/v1/chats/x/files/y", "without it, the image itself waits on the dead one")
        // Mutations keep their own preflight; checkFirst never adds a second one.
        var probes = 0
        _ = try? await CompanionRetry.load(hosts:["alive"],method:"POST",request:{host,probe in
            make(host,probe ? "/v1/addresses":"/v1/chats","POST")
        },validate:{_,_ in},checkFirst:{_ in true},send:{request in
            if request.url!.path == "/v1/addresses" { probes += 1 }
            return (Data("{}".utf8),HTTPURLResponse(url:request.url!,statusCode:200,httpVersion:nil,headerFields:nil)!)
        })
        precondition(probes == 1, "one preflight for a mutation")
    }
    print("PASS slow reads check an address answers first: a dead one costs the quick check, not the image's minute")
    // Downloads (PDFs, other files): away on Wi-Fi with the home addresses first, each never
    // answering, the one that works is found in about a second.
    do {
        let home = (1...8).map { "home-\($0)" }
        func pick(_ hosts: [String], alive: Set<String>, refused: Set<String> = []) async throws -> (host: String, took: Duration) {
            let start = ContinuousClock.now
            let host = try await CompanionRetry.firstAnswering(hosts) { host in
                if refused.contains(host) { throw URLError(.cannotConnectToHost) }
                if !alive.contains(host) { try await Task.sleep(for:.seconds(4)); throw URLError(.timedOut) }
                try await Task.sleep(for:.milliseconds(host == "internet" ? 5 : 60))
            }
            return (host, ContinuousClock.now - start)
        }
        let away = try await pick(home+["internet"], alive:["internet"])
        precondition(away.host == "internet" && away.took < .seconds(3), "\(away)")
        let atHome = try await pick(["home-1","internet"], alive:["home-1","internet"])
        precondition(atHome.host == "home-1", "the home network wins when both answer, even if it's slower")
        let refused = try await pick(["home-1","home-2"], alive:["home-2"], refused:["home-1"])
        precondition(refused.host == "home-2")
        do { _ = try await pick(["home-1","home-2"], alive:[]); preconditionFailure("No address answers") }
        catch { precondition((error as? URLError)?.code == .timedOut, "\(error)") }
        let cancelled = Task { try await pick(home, alive:[]) }
        try await Task.sleep(for:.milliseconds(200)); cancelled.cancel()
        let start = ContinuousClock.now
        do { _ = try await cancelled.value; preconditionFailure("Cancelled check returned an address") } catch {}
        precondition(ContinuousClock.now - start < .seconds(1), "Cancel Download stops the checks at once")
    }
    print("PASS a download finds the address that answers past eight dead ones, prefers home, and cancels at once")
    do {
        let ts: (String) -> Bool = { $0.hasPrefix("100.") }
        let saved = ["10.0.0.20","100.95.61.124","Mac.local","192.168.1.40","10.0.0.156"]
        let pruned = CompanionRetry.prunedHosts(saved,current:["10.0.0.156","10.0.0.73"],isTailscale:ts)
        precondition(pruned == ["100.95.61.124","Mac.local","10.0.0.156","10.0.0.73"], "\(pruned)")
        precondition(CompanionRetry.prunedHosts(saved,current:[],isTailscale:ts) == saved, "an empty answer prunes nothing")
    }
    print("PASS stale home-network addresses are pruned; Tailscale and names are kept; new ones join")
    // Real loopback uploads, deliberately rich in '/' when encoded. Never run an agent.
    let target = model.newChat(backend: .codex)
    target.isRunning = true
    for extra in [0, 1] {
        let first = Data(repeating: 255, count: 28_000_000)
        let second = Data(repeating: 254, count: 27_000_000 + extra)
        let body = try Companion.SendRequest(text: "Originals", images: [.init(name: "A.mov", data: first),
                                                                          .init(name: "B.mp4", data: second)],
                                             queue: true).encodedForUpload()
        precondition(body.count < Companion.maxRequestBytes - 65_536)
        var req = make("127.0.0.1", "/v1/chats/\(target.id)/messages", "POST", body, token)
        req.timeoutInterval = 60
        let start = Date()
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as! HTTPURLResponse).statusCode
        precondition(code == (extra == 0 ? 200 : 413), "Unexpected \(code), \(String(decoding: data.prefix(200), as: UTF8.self))")
        precondition(target.queuedItems.count == 1, "over-budget request mutated the queue")
        if extra == 0 {
            let files = target.queuedItems[0].attachments!
            let a = try Data(contentsOf: files[0].url), b = try Data(contentsOf: files[1].url)
            precondition(a == first && b == second, "uploads changed")
        }
        print("PASS \(first.count + second.count) bytes, \(body.count) encoded, HTTP \(code) in \(Date().timeIntervalSince(start)) s")
    }
    target.isRunning = false
    server.stop()
}
Task { do { try await run(); exit(0) } catch { print("FAIL",error); exit(1) } }
app.run()
