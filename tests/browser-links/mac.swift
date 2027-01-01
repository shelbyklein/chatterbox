@testable import ChatterboxTestEngine
import AppKit

// Links and buttons that open one Agent Browser tab: the shared rules (BrowserLink), then the Mac
// app's browser following them in real headless Chrome, with a throwaway browser folder and port.
setvbuf(stdout, nil, _IOLBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
var failures = 0
func check(_ ok: Bool, _ text: String) { print("\(ok ? "PASS" : "FAIL"): \(text)"); if !ok { failures += 1 } }
typealias Group = Companion.BrowserTabGroup
typealias Saved = Companion.SavedBrowserTab

func rules() {
    let id = "A1b2C3d4E5f6A7b8C9d0E1f2A3b4C5d6"
    func link(_ text: String) -> BrowserLink? { BrowserLink(text) }
    check(link("chatterbox://browser")?.isPlain == true && link(" open:browser ")?.isPlain == true && link("chatterbox://browser/")?.isPlain == true, "plain links stay plain")
    check(link("ship") == nil && link("chatterbox://browsers?tab=1") == nil && link("chatterbox://chat/1") == nil && link("https://a.com/?u=chatterbox://browser") == nil, "other text isn't a browser link")
    check(link("Chatterbox://Browser?tab=\(id)") == BrowserLink(tab: id), "a tab's ID keeps its capitals")
    check(link("chatterbox-dev://browser?tab=x") == nil, "the other copy's links aren't this one's")
    check(link("chatterbox://browser?tab=\(id)&url=https%3A%2F%2Fa.com%2Fx%3Fa%3D1%26b%3D2%23top") == BrowserLink(tab: id, url: "https://a.com/x?a=1&b=2#top"), "an encoded address comes out whole")
    check(link("chatterbox://browser?tab=\(id)&url=https://a.com/x?a=1&b=2#top") == BrowserLink(tab: id, url: "https://a.com/x?a=1&b=2#top"), "so does one written in as it is")
    check(link("chatterbox://browser?url=https://a.com/x?a=1&tab=\(id)") == BrowserLink(tab: id, url: "https://a.com/x?a=1"), "with the tab after it too")
    check(link("chatterbox://browser?url=https://a.com/?tab=2&page=3")?.url == "https://a.com/?tab=2&page=3", "a page's own tab= is the page's")
    check(link("chatterbox://browser?url=localhost:3000/x")?.url == "http://localhost:3000/x" && link("chatterbox://browser?url=site.com:8080")?.url == "https://site.com:8080", "addresses without a scheme still work")
    for bad in ["javascript:alert(1)", "data:text/html,x", "chrome://settings", "javascript%3Aalert(1)", "ftp://a.com", "about:blank"] {
        check(link("chatterbox://browser?url=\(bad)")?.isPlain == true, "\(bad) isn't opened")
    }
    check(BrowserLink.same("HTTPS://A.com", "https://a.com/") && BrowserLink.same("https://a.com:443/x", "https://a.com/x"), "capitals in the host and an empty path don't matter")
    check(!BrowserLink.same("https://a.com/x?a=1", "https://a.com/x?a=2") && !BrowserLink.same("https://a.com/#a", "https://a.com/#b") && !BrowserLink.same("https://a.com/X", "https://a.com/x"), "query, fragment and path do")

    let chat = "11111111-AAAA-4AAA-8AAA-111111111111", page = "https://a.com/x"
    let tabs = [BrowserLink.Page(id: "T1", url: page), .init(id: "T2", url: page), .init(id: "T3", url: "https://b.com/"), .init(id: "T4", url: "about:blank"), .init(id: "T5", url: "https://c.com/")]
    let mine = Group(id: "g1", name: "Mine", color: "blue", sessionID: chat.lowercased(), activeTabID: "T2", tabIDs: ["T1", "T2"])
    let other = Group(id: "g2", name: "Other", color: "teal", sessionID: "22222222-AAAA-4AAA-8AAA-111111111111", activeTabID: "T3", tabIDs: ["T3"])
    func step(_ link: BrowserLink, _ groups: [Group] = [mine, other], chat: String? = chat, canRestore: Bool = true) -> BrowserLink.Step { link.step(tabs: tabs, groups: groups, chat: chat, canRestore: canRestore) }
    check(step(.init(tab: "T1", url: "https://z.com")) == .select("T1", byAddress: false), "an open tab is shown, wherever it went since")
    check(step(.init(tab: "T3")) == .select("T3", byAddress: false), "another chat's tab too, when the link names it")
    check(step(.init(url: page)) == .select("T2", byAddress: true), "of two tabs with the page, the chat's current one")
    check(step(.init(url: "https://b.com")) == .open("https://b.com", into: .group("g1"), reusing: "T4"), "another chat's tab is never taken by address")
    check(step(.init(url: "https://c.com")) == .select("T5", byAddress: true), "a tab in no group is")
    check(step(.init(tab: "gone", url: "https://new.com")) == .open("https://new.com", into: .group("g1"), reusing: "T4"), "a closed tab's page opens in the chat's group")
    check(step(.init(tab: "gone")) == .usual(closed: true) && step(.init()) == .usual(closed: false), "without a page: the usual tab")
    check(step(.init(url: "https://new.com"), [other]) == .open("https://new.com", into: .newGroup(chat: chat), reusing: "T4"), "a chat without tabs gets its group")
    check(step(.init(url: "https://new.com"), [other], chat: nil) == .open("https://new.com", into: .ungrouped, reusing: "T4"), "outside a chat, no group")
    let saved = Group(id: "g1", name: "Mine", color: "blue", sessionID: chat, savedTabs: [Saved(url: "https://s.com/1", title: ""), Saved(url: "https://s.com/2", title: "")])
    check(step(.init(tab: "gone", url: "https://s.com/2"), [saved]) == .restore(group: "g1", showing: 1), "after a restart the chat's tabs come back first, at the linked one")
    check(step(.init(tab: "gone", url: "https://new.com"), [saved]) == .restore(group: "g1", showing: nil), "also when its page wasn't saved, so none are lost")
    check(step(.init(url: "https://new.com"), [saved], canRestore: false) == .open("https://new.com", into: .ungrouped, reusing: "T4"), "tabs that can't come back stay saved")

    let long = "chatterbox://browser?tab=\(id)&url=https://a.com/?q=" + String(repeating: "x", count: 3000)
    let actions = ReplyActions.parse("One | \(long)\nTwo | " + String(repeating: "y", count: 3000))
    check(actions[0].message == long && actions[0].browserLink?.tab == id, "a button's long link isn't cut")
    check(actions[1].message.count == 2000 && actions[1].browserLink == nil, "a long message still is")
}

@MainActor func run() async throws {
    rules()
    let folder = URL(fileURLWithPath: CommandLine.arguments[1])
    func page(_ name: String) throws -> String {
        let file = folder.appendingPathComponent("\(name).html")
        try "<!doctype html><title>\(name)</title><input id=f><script>window.opened=Math.random()</script>".write(to: file, atomically: true, encoding: .utf8)
        return file.absoluteString
    }
    let one = try page("one"), two = try page("two with space") + "?a=1&b=2%20c#part", three = try page("three"), four = try page("four")
    let client = AgentBrowserClient.shared, chat = UUID(), otherChat = UUID()
    client.sessionTitleLookup = { $0 == chat ? "Linked chat" : "Other chat" }

    func agent(_ arguments: [String], chat: UUID? = nil) throws -> [String: Any] {
        let task = Process(), out = Pipe()
        task.executableURL = URL(fileURLWithPath: "bin/agent-browser"); task.arguments = arguments; task.standardOutput = out
        var environment = ProcessInfo.processInfo.environment
        environment["CHATTERBOX_CHAT_ID"] = chat?.uuidString
        task.environment = environment
        try task.run()
        let data = out.fileHandleForReading.readDataToEndOfFile(); task.waitUntilExit()
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }
    struct Shown { var id: String?; var url: String; var count: Int }
    func pages() async throws -> [AgentBrowserClient.Tab] {
        let (data, _) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(client.activePort)/json/list")!)
        return try JSONDecoder().decode([AgentBrowserClient.Tab].self, from: data).filter { ($0.type ?? "page") == "page" }
    }
    /// What the pane shows once it has settled on `url`.
    func shown(_ url: String, seconds: Double = 12) async throws -> Shown {
        let end = Date().addingTimeInterval(seconds)
        var last = Shown(id: nil, url: "", count: 0)
        while Date() < end {
            try await Task.sleep(for: .milliseconds(200))
            guard let live = try? await pages() else { continue }
            last = Shown(id: client.selectedTabID, url: live.first { $0.id == client.selectedTabID }?.url ?? "", count: live.count)
            if BrowserLink.same(last.url, url), client.state == .connected, BrowserLink.same(client.currentURL, url) { break }
        }
        return last
    }
    func script(_ tab: String, _ text: String) throws -> String {
        let reply = try agent(["eval", text, "--tab", tab])
        return "\(reply["value"] ?? reply["result"] ?? reply)"
    }
    func appear() { client.showSessionTab(chat); client.attach() }   // as AgentBrowserView does

    // Stopped browser: the link starts it, and leaves no empty tab behind.
    client.open(BrowserLink(url: one), forSession: chat); appear()
    var now = try await shown(one, seconds: 30)
    let first = now.id ?? ""
    check(BrowserLink.same(now.url, one) && now.count == 1, "a link starts the browser at its page, in one tab (\(now))")
    check(client.group(forSession: chat)?.tabIDs == [first] && client.group(forSession: chat)?.name == "Linked chat", "the tab belongs to the chat")

    _ = try script(first, "document.getElementById('f').value='half filled'; window.opened=7; 1")
    client.open(BrowserLink(url: two), forSession: chat)
    now = try await shown(two)
    let second = now.id ?? ""
    check(BrowserLink.same(now.url, two) && second != first && now.count == 2, "a second page opens in a tab of its own (\(now))")
    client.open(BrowserLink(tab: first, url: one), forSession: chat)
    now = try await shown(one)
    check(now.id == first && now.count == 2, "its link goes back to the first tab")
    check(try script(first, "document.getElementById('f').value+window.opened") .contains("half filled7"), "which wasn't reloaded: what was typed is still there")
    client.open(BrowserLink(url: two), forSession: chat)
    now = try await shown(two)
    check(now.id == second && now.count == 2, "a page that's open is switched to, not opened twice (\(now))")

    // A report that was written again is shown new.
    _ = try script(first, "window.opened=7; 1")
    try await Task.sleep(for: .milliseconds(1100)); _ = try page("one")
    client.open(BrowserLink(url: one), forSession: chat)
    now = try await shown(one); try await Task.sleep(for: .seconds(1))
    check(try now.id == first && !script(first, "'v'+window.opened").contains("v7"), "a report changed on disk is loaded again")

    // Another chat's tab: only by name, and the browser appearing afterwards doesn't leave it.
    let theirs = try agent(["open", three, "--new-tab"], chat: otherChat)["tabId"] as? String ?? ""
    client.detach(); try await Task.sleep(for: .milliseconds(300))
    client.open(BrowserLink(tab: theirs, url: three), forSession: chat); appear()
    now = try await shown(three)
    check(now.id == theirs, "a link reaches another chat's tab by its ID (\(now))")
    client.attach(); client.open(BrowserLink(tab: theirs), forSession: chat); client.showSessionTab(chat); client.detach()
    now = try await shown(three)
    check(now.id == theirs, "also with the small preview already showing")
    client.open(BrowserLink(url: three), forSession: chat)
    try await Task.sleep(for: .seconds(1)); now = try await shown(three)
    check(now.id != theirs && client.group(forSession: chat)?.tabIDs.count == 3, "by address this chat gets its own (\(now))")
    check(client.group(forSession: otherChat)?.tabIDs == [theirs], "and the other chat keeps its tab")

    // Two links at once: the last one wins.
    client.open(BrowserLink(tab: first), forSession: chat); client.open(BrowserLink(tab: second), forSession: chat)
    try await Task.sleep(for: .seconds(1)); now = try await shown(two)
    check(now.id == second, "the last of two quick taps wins")

    client.open(BrowserLink(), forSession: chat); client.selectSessionTab(chat)
    try await Task.sleep(for: .seconds(1))
    check(client.selectedTabID == second, "a plain link shows the chat's usual tab")
    client.open(BrowserLink(tab: "0000"), forSession: chat)
    try await Task.sleep(for: .seconds(1))
    check(client.selectedTabID == second && client.savedSecretBanner == "That tab was closed." && !client.savedBannerIsGood, "a closed tab without a page says so")

    // What the agent gets to link with.
    let listed = try agent(["tabs"], chat: chat)["tabs"] as? [[String: Any]] ?? []
    let links = Dictionary(uniqueKeysWithValues: listed.map { ($0["id"] as? String ?? "", $0["link"] as? String) })
    check((links[second] ?? nil).flatMap(BrowserLink.init) == BrowserLink(tab: second, url: now.url), "tabs hands out a link that reads back to the same tab and page (\((links[second] ?? nil) ?? "none"))")
    check(links[theirs] == .some(nil), "but none to another chat's tab")
    let secret = try agent(["open", one + "?access_token=abc123", "--new-tab"], chat: chat)
    check(secret["link"] as? String == "chatterbox://browser?tab=\(secret["tabId"] as? String ?? "?")", "an address with a token stays out of the link")
    _ = try agent(["close", "--tab", secret["tabId"] as? String ?? ""], chat: chat)

    // The browser restarts: the tabs are gone, their pages aren't.
    await client.refreshTabs(autoConnect: true); try await Task.sleep(for: .seconds(3))
    let before = client.group(forSession: chat)?.savedTabs.map(\.url) ?? []
    client.detach(); _ = try agent(["stop"]); try await Task.sleep(for: .seconds(1))
    client.open(BrowserLink(tab: second, url: two), forSession: chat); appear()
    now = try await shown(two, seconds: 30)
    check(BrowserLink.same(now.url, two) && now.id != second, "after a restart the same link reaches its page (\(now))")
    try await Task.sleep(for: .seconds(3))
    let after = try await pages().map(\.url)
    check(before.count >= 3 && before.allSatisfy { url in after.filter { BrowserLink.same($0, url) }.count == 1 }, "with the chat's other tabs, each once (\(before.count) saved, \(after.count) open)")
    client.detach(); _ = try agent(["stop"]); try await Task.sleep(for: .seconds(1))
    client.open(BrowserLink(tab: second, url: four), forSession: chat); appear()
    now = try await shown(four, seconds: 30); try await Task.sleep(for: .seconds(3))
    check(BrowserLink.same(now.url, four) && client.group(forSession: chat)?.tabIDs.count == before.count + 1, "a page that wasn't saved opens beside them (\(client.group(forSession: chat)?.tabIDs.count ?? 0) tabs)")
    check(try await !pages().contains { $0.url == "about:blank" }, "no empty tab is left")
    client.detach()
    print(failures == 0 ? "All Mac browser link checks passed." : "\(failures) Mac browser link checks failed.")
}
Task { @MainActor in
    do { try await run(); exit(failures == 0 ? 0 : 1) } catch { print("FAIL: \(error)"); exit(1) }
}
DispatchQueue.global().asyncAfter(deadline: .now() + 170) { print("FAIL: stopped answering"); exit(1) }
app.run()
