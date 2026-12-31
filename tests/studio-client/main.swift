import SwiftUI

private func check(_ ok: Bool, _ name: String) {
    guard ok else { fatalError("FAIL " + name) }
    print("PASS " + name)
}

private actor Pilot: StudioTransport {
    enum Mode { case online, offline, uncertain }
    var mode = Mode.online
    var sends: [UUID] = []
    var delayed = false
    func slow() { delayed = true }
    func change(_ mode: Mode) { self.mode = mode }
    let a = UUID(), b = UUID()
    func close() {}
    func create(_ request: StudioCreation, operation: UUID) async throws -> StudioThread {
        if mode == .offline { throw StudioLinkError.disconnected }
        if mode == .uncertain { throw StudioLinkError.uncertain }
        return StudioThread(record: .init(id:operation, title:request.title, activeBackend:request.backend,
              updatedAt:Date(),archivedAt:nil,assistantID:nil,items:[]),
              running:false,revision:1,summary:nil,totalCount:0,pendingItems:nil)
    }
    func snapshot(selected: UUID?, knownRevision: Int?, limit: Int) async throws -> StudioSnapshot {
        if mode == .offline { throw StudioLinkError.disconnected }
        if delayed { delayed = false; try await Task.sleep(for: .milliseconds(220)) }
        let rows = [a,b].map { id in
            StudioThread(record: .init(id:id, title:id == a ? "Duo release checks" : "Magazine proofs",
                                         activeBackend:id == a ? "codex":"claude", updatedAt:Date(),archivedAt:nil,assistantID:nil,
                                         items:[.init(id: id, kind:"assistant",text:"The test workspace is ready.",phase:"final",timestamp:Date())]),
                         running:id == b,revision:1,summary:nil,totalCount:1,pendingItems:nil)
        }
        return StudioSnapshot(threads:rows,detail:rows.first { $0.id == selected },pressure:.init(level:"ok",cpuPercent:18,memoryPercent:49),version:"2026.12.22.4")
    }
    func send(_ text:String,to id:UUID,operation:UUID) async throws {
        sends.append(operation)
        try await Task.sleep(for:.milliseconds(100))
        if mode == .uncertain { throw StudioLinkError.uncertain }
    }
    var agentCalls: [JSON] = []
    func agents(_ body: JSON, timeout: Duration) async throws -> JSON {
        if mode == .offline { throw StudioLinkError.disconnected }
        agentCalls.append(body)
        return .object(["ok": .bool(true), "action": body["action"] ?? .null])
    }
    func doodles(_ body: JSON) async throws -> JSON {
        if mode == .offline { throw StudioLinkError.disconnected }
        return .object(["reports": .array([]), "asked": body["action"] ?? .null])
    }
}

@main struct StudioCheck {
    @MainActor static func main() async throws {
        check(Flavor.current.rawValue == CommandLine.arguments[2], "testing the expected Mac edition")
        check(Flavor.studioHost == Flavor.current, "each client connects to the same edition on the Studio")
        let real = CommandLine.arguments[2] == "real"
        check(Flavor.studioHost.serviceLabel == (real ? "com.shelbyklein.chatterboxd" : "com.shelbyklein.chatterboxd.dev")
              && Flavor.studioHost.studioServiceMarker == (real ? "CHATTERBOX_STUDIO_HOST" : "CHATTERBOX_DEV_PILOT"),
              "distinct service names and host markers prevent falling back to the wrong Studio")
        let name = "studio-test-" + UUID().uuidString
        let defaults = UserDefaults(suiteName:name)!
        defer { defaults.removePersistentDomain(forName:name) }
        let link = Pilot()
        let cache = URL(fileURLWithPath:CommandLine.arguments[1]).appendingPathComponent("directory.json")
        let index = StudioClient(defaults:defaults, cache:cache, makeLink:{ link })
        check(index.peerVersion == nil, "the other Mac's version isn't known before it's reached")
        await index.refreshDirectory()
        check(index.peerVersion == "2026.12.22.4", "the other Mac's version arrives with its threads")
        check(StudioClient(defaults:defaults, cache:cache, makeLink:{ link }).peerVersion == "2026.12.22.4", "and is kept for when it's offline")
        check(index.directory.count == 2 && !index.active && index.detail == nil, "browsing does not open a transcript")
        let localHost = index.directory.first?.computer == "MacBook" ? "Mac Studio" : "MacBook"
        let local = ThreadListing(computer:localHost,label:localHost,chat:link.a,title:"Local brief",backend:"claude",
                                  date:.distantFuture,running:false,waiting:false)
        let merged = ThreadListing.sorted([[local,local],index.directory],matching:"")
        check(merged.count == 3 && merged.first == local && Set(merged.map(\.id)).count == 3,
              "same chat ID on two Macs is distinct, repeat on the same Mac is deduplicated")
        check(ThreadListing.sorted([merged],matching:"\(localHost) brief") == [local],"search matches computer and title together")
        let restored = StudioClient(defaults:defaults, cache:cache, makeLink:{ link })
        check(restored.directory == index.directory, "last known directory survives relaunch")
        await link.change(.offline)
        restored.openFromDirectory(link.a)
        await restored.refresh()
        check(restored.selected == link.a && restored.detail == nil && !restored.canSend && restored.selectedTitle != nil,
              "offline selection remains pinned to the requested host and chat")
        await link.change(.online)
        await restored.refresh()
        check(restored.detail?.id == link.a && restored.connected,"reconnect restores the chosen remote chat")
        restored.select(nil)
        restored.leave()
        let creator = StudioClient(defaults:defaults,cache:cache,makeLink:{link})
        let request = StudioCreation(title:"Poster brief",backend:"gemini")
        let id = UUID()
        await link.change(.offline)
        do { try await creator.create(request,operation:id); fatalError("offline creation succeeded") }
        catch StudioLinkError.disconnected {}
        check(!creator.active && creator.threads.isEmpty, "offline create stays on the original Mac")
        await link.change(.online)
        try await creator.create(request,operation:id)
        check(creator.active && creator.selected == id && creator.detail?.title == request.title &&
              creator.current?.backend == "gemini" && creator.draft.text.isEmpty, "create opens an empty thread on Studio")
        try await creator.create(request,operation:id)
        check(creator.threads.count == 1 && !creator.creating, "receipt replay selects just one thread")
        let afterCreate = StudioClient(defaults:defaults,cache:cache,makeLink:{link})
        check(afterCreate.directory.filter { $0.chat == id }.count == 1 && afterCreate.directory.count == 3,
              "remote creation persists immediately without replacing the rest of the directory")
        creator.select(nil)
        creator.leave()
        let c = StudioClient(defaults:defaults,makeLink:{link})
        check(!c.active && !c.canSend, "starts on this Mac")
        let other = Flavor.current.isDev ? Flavor.real : Flavor.dev
        let otherPrefix = other.appBundleID + ".studio." + Flavor.studioDestination + "."
        defaults.set(link.b.uuidString, forKey: otherPrefix + "selection")
        c.enter()
        check(c.selected == nil, "the other edition’s saved selection is isolated")
        await c.refresh()
        await c.refresh()
        check(c.detail?.id == link.a && c.threads.count == 2, "Studio detail is scoped to selection")
        c.edit("!touch test")
        check(!c.canSend, "no shell shortcut")
        c.edit("alpha")
        await link.slow()
        let old = Task { await c.refresh(force:true) }
        try await Task.sleep(for:.milliseconds(20))
        c.select(link.b)
        await c.refresh()
        await old.value
        check(c.detail?.id == link.b && c.draft.text.isEmpty, "late results and drafts do not cross threads")
        c.edit("bravo")
        check(!c.canSend, "a busy chat accepts a draft only")
        c.select(link.a)
        await c.refresh()
        await link.change(.offline)
        await c.refresh()
        check(!c.connected && !c.canSend && c.draft.text == "alpha", "offline retains draft and disables sending")
        c.edit("offline change")
        c.leave()
        check(c.detail == nil && c.threads.isEmpty && c.draft.text.isEmpty, "returning to this Mac clears remote state")
        await link.change(.online)
        c.enter()
        await c.refresh()
        check(c.draft.text == "offline change" && c.canSend, "reconnect restores only selected draft")
        let submission = Task { await c.submit() }
        try await Task.sleep(for:.milliseconds(20))
        await c.submit()
        c.select(link.b)
        await submission.value
        check(await link.sends.count == 1 && c.draft.text == "bravo", "one request, acknowledgement isolated from next draft")
        c.select(link.a)
        await c.refresh()
        check(c.draft.text.isEmpty, "acknowledgement clears original draft")
        c.edit("did this arrive?")
        await link.change(.uncertain)
        await c.submit()
        c.leave()
        let relaunched = StudioClient(defaults:defaults,makeLink:{link})
        relaunched.enter()
        await relaunched.refresh()
        await relaunched.submit()
        check(await link.sends.count == 2 && relaunched.draft.pending != nil && !relaunched.canSend, "unconfirmed send survives quit and never auto-retries")
        relaunched.resolve(keep:true)
        check(relaunched.canSend && relaunched.draft.text == "did this arrive?", "user can recover the original text")
        // Two folders with the same prefix are separate spaces. Work threads can
        // have a private work directory yet still belong under the parent's space.
        let hub = UUID(), category = UUID()
        let archive = """
        {"version":1,"hubs":[{"id":"\(hub)","name":"Projects","folder":"/Hubs/Projects",
          "spaces":[{"name":"Shop","folder":"/Hubs/Projects/shop","icon":"cart","context":"Shop guide","tools":["browser"],"skills":["design"],"unavailable":["local"]},
                    {"name":"Shop mobile","folder":"/Hubs/Projects/shop-mobile"}]}],
         "playbooks":[],"nested":[{"name":"Orders","folder":"/Hubs/Projects/shop/orders"},
           {"name":"Forms","folder":"/Hubs/Projects/shop/orders/forms"}],
         "categories":[{"id":"\(category)","name":"Research","sortOrder":0}],
         "tools":["browser"],"skills":["design"],"unavailable":["local"]}
        """
        let catalog = try JSONDecoder().decode(StudioCatalog.self,from:Data(archive.utf8))
        let primary = catalog.hubs[0].root
        let spaces = catalog.children(of:primary)
        check(spaces.map(\.name)==["Shop","Shop mobile"] && spaces.first?.icon=="cart", "custom order, name and symbol")
        check(catalog.children(of:spaces[0]).map(\.name)==["Orders"] && catalog.parent(of:catalog.nested[1].folder)?.name=="Orders", "nested context keeps its parent")
        check(spaces[0].context=="Shop guide" && spaces[0].tools==["browser"] && spaces[0].unavailable==["local"] && spaces[0].skills==["design"], "context and scoped capabilities")
        func scoped(_ index:Int, _ parent:UUID?=nil) -> StudioThread {
            var record = StudioThread.Record(id:UUID(),title:"Chat",activeBackend:"codex",updatedAt:Date(),archivedAt:nil,assistantID:nil,items:[])
            record.studioWorkingFolder = parent == nil ? spaces[index].folder : nil
            record.sidechatOf = parent
            return StudioThread(record:record,running:false,revision:1,summary:nil,totalCount:0,pendingItems:nil)
        }
        let shop = scoped(0), child = scoped(0,shop.id), sibling = scoped(1)
        check(catalog.threads(in:spaces[0],all:[shop,child,sibling]).map(\.id)==[shop.id,child.id], "scoped threads include sidechats without prefix collisions")
        check(catalog.threads(in:primary,all:[shop,child,sibling]).count==3, "Hub includes all descendant spaces")
        // ThreadListing.agentID excludes remote agents from peerChats, and StudioClient.agents routes Agents RPCs over StudioLink.
        let agentID = UUID(), agentChat = UUID()
        let agentListing = ThreadListing(computer:"Mac Studio",label:"Mac Studio",chat:agentChat,title:"Archie",backend:"claude",
                                         date:Date(),running:false,waiting:false,agentID:agentID)
        let normalListing = ThreadListing(computer:"Mac Studio",label:"Mac Studio",chat:link.a,title:"Normal",backend:"claude",
                                          date:Date(),running:false,waiting:false,agentID:nil)
        check([agentListing, normalListing].filter { $0.agentID == nil }.map(\.chat) == [link.a],
              "ThreadListing.agentID excludes remote agent threads from Chats sidebar")
        // Each row says where it belongs; a list saved before that has no answer, so isn't in Chats.
        let row = try JSONDecoder().decode(StudioThread.self, from: Data("""
            {"record":{"id":"\(UUID().uuidString)","updatedAt":0,"items":[]},"running":false,"revision":1,
             "place":{"chat":false,"nested":false,"hubID":"\(agentID.uuidString)","folder":"~/Hubs/SKD"}}
            """.utf8))
        check(row.place?.chat == false && row.place?.hubID == agentID && row.place?.localFolder == NSHomeDirectory() + "/Hubs/SKD",
              "a peer thread's Hub and Space folder decode, under this Mac's home folder")
        var chatRow = normalListing
        check(!chatRow.isIndependentChat, "a row without a place isn't taken for an independent chat")
        chatRow.place = .init(chat: true)
        let saved = try JSONDecoder().decode(ThreadListing.self, from: JSONEncoder().encode(chatRow))
        check(saved == chatRow && saved.isIndependentChat, "an independent chat stays one when the list is saved")
        let agentClient = StudioClient(defaults:defaults, cache:cache, makeLink:{ link })
        await link.change(.online)
        let agentsReply = try await agentClient.agents(.object(["action": .string("get")]))
        check(agentsReply["ok"]?.bool == true && agentsReply["action"]?.string == "get",
              "StudioClient.agents routes Agents RPCs over StudioTransport")
        let doodles = try await agentClient.doodles(["action": "list"])
        check(doodles["asked"]?.string == "list" && !agentClient.active, "the other Mac's doodles come over the same connection, without opening it")
        await link.change(.offline)
        do {
            _ = try await agentClient.agents(.object(["action": .string("get")]))
            fatalError("offline StudioClient.agents succeeded")
        } catch StudioLinkError.disconnected {}
        check(true, "offline StudioClient.agents surfaces StudioLinkError.disconnected")
        await link.change(.online)
        agentClient.openRemoteThread(link.b)
        check(agentClient.active && agentClient.inChats && agentClient.selected == link.b,
              "openRemoteThread selects Studio thread directly")
        agentClient.leave()

        // Production chatterboxd signs with its bare executable identifier ("chatterboxd"),
        // whereas Dev signs with "com.shelbyklein.Chatterbox.dev.Daemon".
        check(RuntimePeerIdentity.isTrustedIdentifier("chatterboxd", allowDaemon: true, flavor: .real)
              && !RuntimePeerIdentity.isTrustedIdentifier("chatterboxd", allowDaemon: false, flavor: .real)
              && !RuntimePeerIdentity.isTrustedIdentifier("chatterboxd", allowDaemon: true, flavor: .dev)
              && RuntimePeerIdentity.isTrustedIdentifier("com.shelbyklein.Chatterbox.dev.Daemon", allowDaemon: true, flavor: .dev)
              && RuntimePeerIdentity.isTrustedIdentifier("com.shelbyklein.Chatterbox", allowDaemon: false, flavor: .real),
              "PeerIdentity trusts production chatterboxd identifier for daemon peers without weakening Dev isolation")

        // Unified Mac machine filter defaults to All machines and toggles cleanly.
        let filter = MacMachineFilter.shared
        filter.selected = ""
        check(filter.isAll && filter.displayLabel == "All machines" && filter.showsLocal,
              "MacMachineFilter defaults to All machines")
        filter.selected = "MacBook"
        check(!filter.isAll && filter.selected == "MacBook", "MacMachineFilter selects MacBook")
        filter.selected = "Mac Studio"
        check(!filter.isAll && filter.selected == "Mac Studio", "MacMachineFilter selects Mac Studio")
        filter.selected = ""

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let panel = NSPanel(contentRect:NSRect(x:0,y:0,width:1250,height:740),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        panel.appearance = NSAppearance(named:.darkAqua)
        let view = NSHostingView(rootView:StudioWorkspace(client:relaunched,openLocal:{}).environment(\.colorScheme,.dark))
        panel.contentView = view
        panel.orderFrontRegardless()
        try await Task.sleep(for:.milliseconds(550))
        view.layoutSubtreeIfNeeded()
        let bitmap = view.bitmapImageRepForCachingDisplay(in:view.bounds)!
        view.cacheDisplay(in:view.bounds,to:bitmap)
        let output = URL(fileURLWithPath:CommandLine.arguments[1]).appendingPathComponent("workspace.png")
        try bitmap.representation(using:.png,properties:[:])!.write(to:output)
        check(bitmap.pixelsWide >= 1000, "rendered native workspace")
        panel.orderOut(nil)
        relaunched.leave()
    }
}
