#if RELAY_TEST
import XCTest

extension HomeNavTests {
    @MainActor func testChatComputerCards() throws {
        let app = XCUIApplication()
        let env = ProcessInfo.processInfo.environment
        continueAfterFailure = false
        app.launchEnvironment = ["RESET_TEST_IDENTITY":"yes", "CHATTERBOX_TEST_HOST":"127.0.0.1",
            "TEST_DIRECT":fixturePort, "TEST_RELAY":try XCTUnwrap(env["RELAY_PORT"]),
            "TEST_INTERNET":try XCTUnwrap(env["INTERNET_PORT"]), "TEST_INVITE":try XCTUnwrap(env["RELAY_INVITE"]),
            "TEST_STUDIO":try XCTUnwrap(env["STUDIO_PORT"]), "TEST_STUDIO_INTERNET":try XCTUnwrap(env["STUDIO_INTERNET_PORT"]),
            "CHATTERBOX_PREFERENCES_SUITE":"relay-test-" + UUID().uuidString]
        app.launchArguments = ["-mobileChatListPage","projects","-deskIntroduced","YES"]
        app.launch()
        XCTAssertTrue(app.buttons["scan-dev-code"].waitForExistence(timeout:12))
        app.buttons["scan-dev-code"].tap()
        XCTAssertTrue(app.buttons["Connection"].waitForExistence(timeout:18))
        app.terminate()
        app.launchEnvironment["RESET_TEST_IDENTITY"] = nil
        app.launchEnvironment["TEST_INVITE"] = try XCTUnwrap(env["STUDIO_INVITE"])
        app.launch()
        func settings() {
            XCTAssertTrue(app.buttons["Connection"].waitForExistence(timeout:14))
            app.buttons["Connection"].tap()
            XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout:6))
            app.buttons["Settings"].tap()
            XCTAssertTrue(app.buttons["settings-add-mac"].waitForExistence(timeout:8))
        }
        settings()
        app.buttons["settings-add-mac"].tap()
        app.buttons["scan-dev-code"].tap()
        XCTAssertTrue(app.buttons["chat-11111111-1111-1111-1111-111111111111"].waitForExistence(timeout:14))
        settings()
        XCTAssertEqual(app.buttons["current-mac"].label, "Test Studio")
        capture("simultaneous-macs", app)
        // Both Macs' versions: the first is behind, the Studio is from before versions.
        let whatsNew = app.descendants(matching: .any)["settings-whats-new"].firstMatch
        for _ in 0..<8 where !(whatsNew.exists && whatsNew.isHittable) { app.swipeUp() }
        whatsNew.tap()
        let versions = app.descendants(matching: .any)["versions-summary"].firstMatch
        XCTAssertTrue(versions.waitForExistence(timeout: 8))
        XCTAssertTrue(versions.label.contains("Relay test Mac") && versions.label.contains("Test Studio") && versions.label.contains("need an update"), versions.label)
        capture("versions-two-macs", app)
        app.buttons["BackButton"].firstMatch.tap()  // on the Duo it's beside the page, not in the bar
        for _ in 0..<8 where !app.buttons["settings-add-mac"].isHittable { app.swipeDown() }
        let icon = app.descendants(matching: .any)["chat-machine-icon-Test Studio"].firstMatch
        for _ in 0..<4 where !icon.isHittable { app.swipeUp() }
        XCTAssertTrue(icon.isHittable)
        icon.tap()
        app.buttons["Star"].tap()
        let nickname = app.textFields["chat-machine-nickname-Test Studio"].firstMatch
        for _ in 0..<2 where !nickname.isHittable { app.swipeUp() }
        XCTAssertTrue(nickname.waitForExistence(timeout: 5))
        nickname.tap()
        nickname.typeText("Studio Box")
        capture("computer-settings", app)
        XCTAssertTrue(icon.label.contains("Star") || icon.value as? String == "Star", "Current icon: \(icon.label), \(String(describing: icon.value))")
        for _ in 0..<3 where !app.buttons["Done"].isHittable { app.swipeDown() }
        app.buttons["Done"].tap()
        tab("Chats",app).tap()
        func pickComputerFilter(_ option: String) {
            let filter = app.buttons["chat-computers"].firstMatch
            XCTAssertTrue(filter.waitForExistence(timeout: 6))
            filter.tap()
            let choice = app.buttons[option].firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 5), "Filter menu should list \(option)")
            choice.tap()
        }
        let chatsFilter = app.buttons["chat-computers"].firstMatch
        XCTAssertTrue(chatsFilter.waitForExistence(timeout: 6))
        XCTAssertFalse(app.segmentedControls["chat-computers"].exists, "Computer filter moved out of top segmented bar")
        XCTAssertEqual(chatsFilter.value as? String, "All")
        let laptop = app.buttons.matching(NSPredicate(format:"label == %@", "Loose chat, Relay test Mac")).firstMatch
        let studio = app.buttons.matching(NSPredicate(format:"label == %@", "Loose chat, Studio Box")).firstMatch
        XCTAssertTrue(laptop.waitForExistence(timeout:12) && studio.waitForExistence(timeout:8))
        // Only independent chats: a project, a Hub thread and that thread's sidequest live elsewhere.
        for title in ["Test project", "Hub thread", "Hub sidequest"] {
            XCTAssertFalse(app.buttons.matching(NSPredicate(format:"label BEGINSWITH %@", title)).firstMatch.exists, "\(title) must not be in Chats")
        }
        XCTAssertFalse(app.segmentedControls["tab-scopes"].exists, "No Chats/All switch with several Macs")
        XCTAssertTrue(app.buttons["layout-cards"].waitForExistence(timeout:5))
        app.buttons["layout-cards"].tap()
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline && (!app.buttons["layout-cards"].isSelected || studio.frame.width > app.frame.width * 0.55) {
            Thread.sleep(forTimeInterval:0.15)
        }
        capture("computer-cards", app)
        XCTAssertTrue(app.buttons["layout-cards"].isSelected)
        XCTAssertLessThan(studio.frame.width, app.frame.width * 0.55)
        XCTAssertEqual(laptop.frame.minY, studio.frame.minY, accuracy:2)
        pickComputerFilter("Studio Box")
        XCTAssertEqual(chatsFilter.value as? String, "Studio Box")
        XCTAssertTrue(laptop.waitForNonExistence(timeout:4))
        XCTAssertTrue(studio.exists)
        pickComputerFilter("All")
        XCTAssertEqual(chatsFilter.value as? String, "All")
        XCTAssertTrue(laptop.waitForExistence(timeout:6))
        laptop.tap()
        XCTAssertTrue(app.buttons["chat-title"].waitForExistence(timeout:14))
        XCTAssertEqual(app.buttons["chat-title"].value as? String,"Relay test Mac")
        let back = app.navigationBars.buttons.element(boundBy: 0)
        if back.exists && back.isHittable { back.tap() }
        tab("Activity", app).tap()
        let activityFilter = app.buttons["chat-computers"].firstMatch
        XCTAssertTrue(activityFilter.waitForExistence(timeout: 6))
        XCTAssertFalse(app.segmentedControls["chat-computers"].exists, "Activity computer filter moved next to search")
        XCTAssertEqual(activityFilter.value as? String, "All")
        let activityLaptop = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Test project", "Relay test Mac")).firstMatch
        let activityStudio = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Test project", "Studio Box")).firstMatch
        XCTAssertTrue(activityLaptop.waitForExistence(timeout: 12) && activityStudio.waitForExistence(timeout: 8))
        let sharedAgents = app.buttons.matching(identifier: "activity-agent-55555555-5555-5555-5555-555555555555")
        XCTAssertTrue(sharedAgents.firstMatch.waitForExistence(timeout: 6))
        XCTAssertEqual(sharedAgents.count, 1, "Shared agents across both Macs must not duplicate")
        capture("computer-activity", app)
        pickComputerFilter("Studio Box")
        XCTAssertEqual(activityFilter.value as? String, "Studio Box")
        capture("computer-activity-filtered", app)
        XCTAssertTrue(activityLaptop.waitForNonExistence(timeout: 4))
        XCTAssertTrue(activityStudio.exists)
        pickComputerFilter("All")
        XCTAssertTrue(activityLaptop.waitForExistence(timeout: 6))
        activityLaptop.tap()
        XCTAssertTrue(app.buttons["chat-title"].waitForExistence(timeout: 14))
        XCTAssertEqual(app.buttons["chat-title"].value as? String, "Relay test Mac")
        // Non-active Mac thread: both the in-chat action button and the globe shortcut must open
        // Agent Browser connected to Relay test Mac (not active Studio Box).
        let openBrowserAction = app.buttons["Open Agent Browser"].firstMatch
        XCTAssertTrue(openBrowserAction.waitForExistence(timeout: 8), "Non-active Mac thread should show Open Agent Browser action")
        openBrowserAction.tap()
        let browserTitle = app.descendants(matching: .any)["browser-session-title"].firstMatch
        XCTAssertTrue(browserTitle.waitForExistence(timeout: 10), "Agent Browser must open from non-active Mac thread")
        XCTAssertEqual(browserTitle.label, "Test project · Relay test Mac")
        capture("browser-non-active-mac", app)
        let closeBrowser = app.buttons["Close Agent Browser"].firstMatch
        XCTAssertTrue(closeBrowser.waitForExistence(timeout: 6))
        closeBrowser.tap()
        XCTAssertTrue(browserTitle.waitForNonExistence(timeout: 6))
        let globeButton = app.buttons["rail-browser"].exists && app.buttons["rail-browser"].isHittable
            ? app.buttons["rail-browser"].firstMatch
            : app.buttons["header-browser"].firstMatch
        XCTAssertTrue(globeButton.waitForExistence(timeout: 6), "Globe button should be available for open thread")
        globeButton.tap()
        XCTAssertTrue(browserTitle.waitForExistence(timeout: 10), "Globe button must open Agent Browser for non-active Mac thread")
        XCTAssertEqual(browserTitle.label, "Test project · Relay test Mac")
        XCTAssertTrue(closeBrowser.waitForExistence(timeout: 6))
        closeBrowser.tap()
        XCTAssertTrue(browserTitle.waitForNonExistence(timeout: 6))
        let activityBack = app.navigationBars.buttons.element(boundBy: 0)
        if activityBack.exists && activityBack.isHittable { activityBack.tap() }
        // Agents tab: unified across paired Macs without duplicates, routed to Mac Studio (Desk host).
        tab("Agents", app).tap()
        let agentCards = app.descendants(matching: .any).matching(identifier: "agent-card-55555555-5555-5555-5555-555555555555")
        XCTAssertTrue(agentCards.firstMatch.waitForExistence(timeout: 10), "Unified Agents tab shows Studio agent")
        XCTAssertEqual(agentCards.count, 1, "Shared agent appears once on unified Agents tab")
        capture("unified-agents", app)
        agentCards.firstMatch.tap()
        XCTAssertTrue(app.buttons["chat-title"].waitForExistence(timeout: 14))
        XCTAssertEqual(app.buttons["chat-title"].value as? String, "Studio Box", "Studio agent opens directly on Mac Studio")
        XCTAssertTrue(openBrowserAction.waitForExistence(timeout: 8))
        openBrowserAction.tap()
        XCTAssertTrue(browserTitle.waitForExistence(timeout: 10), "Agent Browser must open from Studio agent thread")
        XCTAssertEqual(browserTitle.label, "Archie · Studio Box")
        XCTAssertTrue(closeBrowser.waitForExistence(timeout: 6))
        closeBrowser.tap()
        XCTAssertTrue(browserTitle.waitForNonExistence(timeout: 6))
        let agentBack = app.navigationBars.buttons.element(boundBy: 0)
        if agentBack.exists && agentBack.isHittable { agentBack.tap() }
        // Chatterbox tab: enable the Chatterbox project ONLY on the non-active Mac (Relay test Mac),
        // then switch to the Chatterbox tab and verify it locates Chatterbox across paired Macs,
        // displays Main thread + Sidechats, and opens Main thread on Relay test Mac.
        let laptopHTTPPort = try XCTUnwrap(env["LEGACY_PORT"])
        func postLaptop(_ path: String) {
            var req = URLRequest(url: URL(string: "http://127.0.0.1:\(laptopHTTPPort)\(path)")!)
            req.httpMethod = "POST"
            let sem = DispatchSemaphore(value: 0)
            var statusCode = 0
            URLSession.shared.dataTask(with: req) { _, resp, _ in
                statusCode = (resp as? HTTPURLResponse)?.statusCode ?? 0
                sem.signal()
            }.resume()
            XCTAssertEqual(sem.wait(timeout: .now() + 5), .success, "POST \(path) timed out")
            XCTAssertEqual(statusCode, 200, "POST \(path) should return 200")
        }
        postLaptop("/test/chatterbox")
        defer { postLaptop("/test/chatterbox-off") }
        tab("Chatterbox", app).tap()
        let mainThread = app.buttons["chat-88888888-8888-8888-8888-888888888888"]
        let sidechat = app.buttons["chat-99999999-9999-9999-9999-999999999999"]
        XCTAssertTrue(mainThread.waitForExistence(timeout: 15), "Chatterbox tab must populate from whichever paired Mac owns Chatterbox")
        XCTAssertTrue(sidechat.waitForExistence(timeout: 6), "Chatterbox tab must list Sidechats from the owning Mac")
        capture("chatterbox-tab-non-active-mac", app)
        mainThread.tap()
        XCTAssertTrue(app.buttons["chat-title"].waitForExistence(timeout: 14))
        XCTAssertEqual(app.buttons["chat-title"].value as? String, "Relay test Mac", "Chatterbox Main thread opens on its owning Mac")
        // Hubs sync between the paired Macs, so New Space names neither of them.
        app.terminate()
        app.launchEnvironment["TEST_INVITE"] = nil
        app.launchArguments = ["-mobileChatListPage","hubs","-deskIntroduced","YES"]
        app.launch()
        let hub = app.buttons["hub-card-Synced Hub"]
        XCTAssertTrue(hub.waitForExistence(timeout: 15))
        hub.tap()
        // Both Macs' threads, though they share an ID and their home folders differ; one Space.
        let hubLaptop = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "Hub thread", "Relay test Mac")).firstMatch
        let hubStudio = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "Hub thread", "Studio Box")).firstMatch
        XCTAssertTrue(hubLaptop.waitForExistence(timeout: 12) && hubStudio.waitForExistence(timeout: 8), "The Hub lists both Macs' threads")
        let spaces = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "hub-space-project:"))
        XCTAssertEqual(spaces.count, 1, "The same Space on both Macs is one Space")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "family-BBBBBBBB-1111-1111-1111-111111111111").count, 2,
                       "Each Hub thread's sidequest sits inside its own card")
        capture("hub-both-macs", app)
        spaces.firstMatch.tap()
        XCTAssertTrue(hubLaptop.waitForExistence(timeout: 6) && hubStudio.exists, "The Space lists both Macs' threads")
        capture("space-both-macs", app)
        hubLaptop.tap()
        XCTAssertTrue(app.buttons["chat-title"].waitForExistence(timeout: 14))
        XCTAssertEqual(app.buttons["chat-title"].value as? String, "Relay test Mac", "A Hub thread opens on the Mac it's on")
        app.buttons["BackButton"].firstMatch.tap()  // in the closed Duo's rail, not the bar
        XCTAssertTrue(app.buttons["hub-new-space"].waitForExistence(timeout: 6))
        app.buttons["hub-new-space"].tap()
        XCTAssertTrue(app.staticTexts["Makes a folder with its own CONTEXT.md in Synced Hub, synced between your Macs."].waitForExistence(timeout: 6))
        capture("new-space-synced", app)
    }

    /// Every paired Mac gets this phone's Apple address, Settings says which can send, and a
    /// tapped alert opens on the Mac that sent it (both Macs have a chat with the same id).
    @MainActor func testAlertsFromBothMacs() throws {
        executionTimeAllowance = 400  // two pairings and five cold starts
        let app = XCUIApplication()
        let env = ProcessInfo.processInfo.environment
        continueAfterFailure = false
        let laptop = try XCTUnwrap(env["LEGACY_PORT"]), studio = try XCTUnwrap(env["STUDIO_HTTP_PORT"])
        func fixture(_ port: String, _ path: String, post: Bool = false) -> Any? {
            var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
            request.httpMethod = post ? "POST" : "GET"
            let done = DispatchSemaphore(value: 0)
            var body: Data?
            URLSession.shared.dataTask(with: request) { data, _, _ in body = data; done.signal() }.resume()
            _ = done.wait(timeout: .now() + 5)
            return body.flatMap { try? JSONSerialization.jsonObject(with: $0) }
        }
        func registrations(_ port: String) -> [[String: Any]] { fixture(port, "/test/push") as? [[String: Any]] ?? [] }
        func wait(_ what: String, _ check: () -> Bool) {
            let end = Date().addingTimeInterval(15)
            while !check(), Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.3)) }
            XCTAssertTrue(check(), what)
        }
        let address = String(repeating: "ab", count: 32)
        app.launchEnvironment = ["RESET_TEST_IDENTITY":"yes", "CHATTERBOX_TEST_HOST":"127.0.0.1",
            "TEST_DIRECT":fixturePort, "TEST_RELAY":try XCTUnwrap(env["RELAY_PORT"]),
            "TEST_INTERNET":try XCTUnwrap(env["INTERNET_PORT"]), "TEST_INVITE":try XCTUnwrap(env["RELAY_INVITE"]),
            "TEST_STUDIO":try XCTUnwrap(env["STUDIO_PORT"]), "TEST_STUDIO_INTERNET":try XCTUnwrap(env["STUDIO_INTERNET_PORT"]),
            "CHATTERBOX_PREFERENCES_SUITE":"relay-test-" + UUID().uuidString]
        app.launchArguments = ["-mobileChatListPage","projects","-deskIntroduced","YES","-pushEnabled","YES","-apnsToken",address]
        app.launch()
        XCTAssertTrue(app.buttons["scan-dev-code"].waitForExistence(timeout: 12))
        app.buttons["scan-dev-code"].tap()
        XCTAssertTrue(app.buttons["Connection"].waitForExistence(timeout: 18))
        wait("the only Mac is registered, without a name") {
            registrations(laptop).last.map { $0["token"] as? String == address && $0["host"] as? String == "primary" && $0["label"] == nil } ?? false
        }
        app.terminate()
        app.launchEnvironment["RESET_TEST_IDENTITY"] = nil
        app.launchEnvironment["TEST_INVITE"] = try XCTUnwrap(env["STUDIO_INVITE"])
        app.launch()
        func settings() {
            XCTAssertTrue(app.buttons["Connection"].waitForExistence(timeout: 14))
            app.buttons["Connection"].tap()
            XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 6))
            app.buttons["Settings"].tap()
            XCTAssertTrue(app.buttons["settings-add-mac"].waitForExistence(timeout: 8))
        }
        settings()
        app.buttons["settings-add-mac"].tap()
        app.buttons["scan-dev-code"].tap()
        XCTAssertTrue(app.buttons["chat-11111111-1111-1111-1111-111111111111"].waitForExistence(timeout: 14))
        wait("the second Mac is registered too, with its name") {
            registrations(studio).last.map { $0["token"] as? String == address && $0["label"] as? String == "Test Studio" } ?? false
        }
        let studioKey = try XCTUnwrap(registrations(studio).last?["host"] as? String)
        XCTAssertNotNil(UUID(uuidString: studioKey))

        settings()
        let notifications = app.buttons["Notifications"].firstMatch
        // Short drags: a swipe can carry the row under the title bar, where a tap scrolls to the top.
        for _ in 0..<8 where !(notifications.exists && notifications.isHittable) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.7))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)))
        }
        notifications.tap()
        let first = app.descendants(matching: .any)["push-mac-Relay test Mac"].firstMatch
        let second = app.descendants(matching: .any)["push-mac-Test Studio"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 8) && second.waitForExistence(timeout: 4))
        wait("the first Mac sends: \(first.label)") { first.label.contains("Sends alerts") }
        wait("the Studio has no key: \(second.label)") { second.label.contains("Not set up to send") }
        wait("the first Mac now has its name") { registrations(laptop).last?["label"] as? String == "Relay test Mac" }
        capture("alerts-from-both-macs", app)

        func tapAlert(_ chat: String, from host: String?, opensOn mac: String) {
            app.terminate()
            app.launchEnvironment["TEST_INVITE"] = nil
            app.launchEnvironment["CHATTERBOX_TEST_PUSH_CHAT"] = chat
            app.launchEnvironment["CHATTERBOX_TEST_PUSH_HOST"] = host
            app.launch()
            XCTAssertTrue(app.buttons["chat-title"].waitForExistence(timeout: 18), "alert from \(host ?? "an older Mac") opens its chat")
            XCTAssertEqual(app.buttons["chat-title"].value as? String, mac)
        }
        let shared = "11111111-1111-1111-1111-111111111111"
        tapAlert(shared, from: studioKey, opensOn: "Test Studio")
        tapAlert(shared, from: "primary", opensOn: "Relay test Mac")
        // A Hub thread's alert, from the Mac not in use, goes to Hubs. (No starting tab: a launch
        // argument would hold the app on it.)
        app.launchArguments.removeAll { $0 == "-mobileChatListPage" || $0 == "projects" }
        tapAlert("bbbbbbbb-1111-1111-1111-111111111111", from: studioKey, opensOn: "Test Studio")
        if app.buttons["BackButton"].firstMatch.exists { app.buttons["BackButton"].firstMatch.tap() }
        XCTAssertTrue(app.buttons["hub-card-Synced Hub"].waitForExistence(timeout: 8), "it opened in the Hubs tab")
        // An older Mac doesn't say who it is: the chat is only on the Studio.
        _ = fixture(studio, "/test/only-here", post: true)
        tapAlert("22222222-2222-2222-2222-222222222222", from: nil, opensOn: "Test Studio")
        capture("alert-opens-on-its-mac", app)
    }

    @MainActor func testDevRelayPairAndRestore() throws {
        // Includes multiple cold starts for two identities, route fallback and upgrade.
        executionTimeAllowance = 480
        let app = XCUIApplication()
        let env = ProcessInfo.processInfo.environment
        continueAfterFailure = false
        app.launchEnvironment = ["RESET_TEST_IDENTITY":"yes", "CHATTERBOX_TEST_HOST":"127.0.0.1", "TEST_DIRECT": fixturePort, "TEST_RELAY":try XCTUnwrap(env["RELAY_PORT"]),
                                 "TEST_INTERNET":try XCTUnwrap(env["INTERNET_PORT"]), "TEST_INVITE":try XCTUnwrap(env["OTHER_INVITE"]),
                                 "CHATTERBOX_PREFERENCES_SUITE":"relay-test-" + UUID().uuidString]
        app.launchArguments = ["-mobileChatListPage","projects","-deskIntroduced","YES"]
        app.launch()
        XCTAssertTrue(app.buttons["scan-dev-code"].waitForExistence(timeout: 12))
        app.buttons["scan-dev-code"].tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "use different codes")).firstMatch.waitForExistence(timeout: 8))
        app.terminate()
        app.launchEnvironment["TEST_INVITE"] = try XCTUnwrap(env["RELAY_INVITE"])
        app.launch()
        XCTAssertTrue(app.buttons["scan-dev-code"].waitForExistence(timeout: 12))
        capture("dev-pair", app)
        app.buttons["scan-dev-code"].tap()
        guard app.buttons["Connection"].waitForExistence(timeout: 18) else {
            capture("pair-failure", app)
            return XCTFail("Pairing failed. \(app.staticTexts.allElementsBoundByIndex.map(\.label))")
        }
        app.buttons["Connection"].tap()
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 6))
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["dev-route-Direct"].waitForExistence(timeout: 10))
        let toggle = app.switches.matching(identifier: "dev-relay-only").firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertTrue(app.descendants(matching: .any)["dev-route-Local relay"].waitForExistence(timeout: 10))
        capture("dev-local-relay", app)
        let internet = app.switches.matching(identifier: "internet-relay-only").firstMatch
        XCTAssertTrue(internet.waitForExistence(timeout: 5))
        internet.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertTrue(app.descendants(matching: .any)["dev-route-Internet relay"].waitForExistence(timeout: 12))
        XCTAssertEqual(toggle.value as? String, "0")
        capture("dev-internet-relay", app)
        app.terminate()
        app.launchEnvironment["RESET_TEST_IDENTITY"] = nil
        app.launch()
        XCTAssertTrue(app.buttons["Connection"].waitForExistence(timeout: 14))
        app.buttons["Connection"].tap()
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 6))
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["dev-route-Direct"].waitForExistence(timeout: 10))
        // Even with responsive private ports, cellular prefers the internet route.
        app.terminate()
        app.launchEnvironment["TEST_CELLULAR"] = "1"
        app.launch()
        XCTAssertTrue(app.buttons["Connection"].waitForExistence(timeout: 14))
        app.buttons["Connection"].tap()
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["dev-route-Internet relay"].waitForExistence(timeout: 10))
        app.launchEnvironment["TEST_CELLULAR"] = nil
        // With the test switch off and the direct port unavailable, the same
        // saved identity should transparently authenticate over the relay.
        app.terminate()
        app.launchEnvironment["TEST_DIRECT"] = try XCTUnwrap(env["UNAVAILABLE_PORT"])
        app.launch()
        XCTAssertTrue(app.buttons["Connection"].waitForExistence(timeout: 14))
        app.buttons["Connection"].tap()
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 6))
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["dev-route-Local relay"].waitForExistence(timeout: 12))
        XCTAssertEqual(app.switches.matching(identifier: "dev-relay-only").firstMatch.value as? String, "0")
        // Simulate leaving Wi-Fi. Neither LAN endpoint is reachable, and
        // the public route must already be saved without a new invitation.
        app.terminate()
        app.launchEnvironment["TEST_RELAY"] = try XCTUnwrap(env["UNAVAILABLE_PORT"])
        app.launch()
        XCTAssertTrue(app.buttons["Connection"].waitForExistence(timeout: 14))
        app.buttons["Connection"].tap()
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["dev-route-Internet relay"].waitForExistence(timeout: 12))
        XCTAssertEqual(internet.value as? String, "0")
        app.launchEnvironment["TEST_RELAY"] = try XCTUnwrap(env["RELAY_PORT"])
        for _ in 0..<5 where !app.buttons["settings-unpair"].isHittable { app.swipeUp() }
        app.buttons["settings-unpair"].tap()
        app.buttons["Unpair"].tap()
        XCTAssertTrue(app.buttons["scan-dev-code"].waitForExistence(timeout: 8))

        // Start with a working pre-QR phone, upgrade it from Settings and
        // verify that the encrypted identity wins even after a cold start.
        app.terminate()
        app.launchEnvironment["CHATTERBOX_TEST_PORT"] = try XCTUnwrap(env["LEGACY_PORT"])
        app.launchEnvironment["CHATTERBOX_TEST_PAIR_TOKEN"] = "test-phone-credential"
        app.launchEnvironment["TEST_DIRECT"] = fixturePort
        app.launchEnvironment["TEST_INVITE"] = try XCTUnwrap(env["UPGRADE_INVITE"])
        app.launch()
        XCTAssertTrue(app.buttons["Connection"].waitForExistence(timeout: 14))
        app.buttons["Connection"].tap()
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.buttons["Pair securely"].waitForExistence(timeout: 8))
        capture("existing-pairing", app)
        app.buttons["Pair securely"].tap()
        app.buttons["scan-dev-code"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["dev-route-Direct"].waitForExistence(timeout: 15))
        app.terminate()
        app.launchEnvironment["CHATTERBOX_TEST_PAIR_TOKEN"] = nil
        app.launch()
        XCTAssertTrue(app.buttons["Connection"].waitForExistence(timeout: 14))
        app.buttons["Connection"].tap()
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["dev-route-Direct"].waitForExistence(timeout: 10))
        // A second invitation for this Mac cannot overwrite its identity.
        app.buttons["settings-add-mac"].tap()
        app.buttons["scan-dev-code"].tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "already paired")).firstMatch.waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["settings-add-mac"].waitForExistence(timeout: 5))
        app.terminate()

        func settings(route: String = "Direct") {
            XCTAssertTrue(app.buttons["Connection"].waitForExistence(timeout: 14))
            app.buttons["Connection"].tap()
            XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 6))
            app.buttons["Settings"].tap()
            XCTAssertTrue(app.descendants(matching: .any)["dev-route-" + route].waitForExistence(timeout: 12))
        }

        // The two hosts deliberately use the same thread UUID. Check the actual
        // composer after a cold launch to catch both store and disk key collisions.
        func checkDraft(_ expected: String? = nil, write: String? = nil) {
            let copies = app.buttons.matching(identifier: "chat-11111111-1111-1111-1111-111111111111")
            XCTAssertTrue(copies.firstMatch.waitForExistence(timeout: 14))
            // The tab lists both Macs' copies once both have answered.
            let mac = (expected ?? write ?? "").hasPrefix("Studio") ? "Test Studio" : "Relay test Mac"
            let named = copies.matching(NSPredicate(format: "label CONTAINS %@", mac)).firstMatch
            let chat = named.waitForExistence(timeout: 6) ? named : copies.firstMatch
            chat.tap()
            let composer = app.descendants(matching: .any)["messageComposer"].firstMatch
            XCTAssertTrue(composer.waitForExistence(timeout: 10))
            if let expected {
                let end = Date().addingTimeInterval(5)
                while composer.value as? String != expected, Date() < end { Thread.sleep(forTimeInterval: 0.2) }
                XCTAssertEqual(composer.value as? String, expected, "on \(app.buttons["chat-title"].value as? String ?? "?")")
            }
            if let write {
                composer.tap()
                composer.typeText(write)
                XCTAssertEqual(composer.value as? String, write)
                Thread.sleep(forTimeInterval: 1.5)  // typing is saved a moment after it stops; terminate() is a force quit
            }
            app.terminate()
            app.launch()
        }

        app.launchEnvironment["TEST_INVITE"] = try XCTUnwrap(env["STUDIO_INVITE"])
        app.launchEnvironment["TEST_STUDIO"] = try XCTUnwrap(env["STUDIO_PORT"])
        app.launchEnvironment["TEST_STUDIO_INTERNET"] = try XCTUnwrap(env["STUDIO_INTERNET_PORT"])
        app.launch()
        checkDraft(write: "Laptop draft")
        settings()
        app.buttons["settings-add-mac"].tap()
        app.buttons["scan-dev-code"].tap()
        checkDraft(write: "Studio draft")
        settings()
        XCTAssertEqual(app.buttons["current-mac"].label, "Test Studio")
        XCTAssertEqual(app.buttons["switch-mac"].label, "Relay test Mac")
        capture("two-paired-macs", app)
        // Both Macs advertise the same public IP. Only the Studio listener
        // can authenticate this session. Force that route, then cold-start it.
        XCTAssertTrue(internet.waitForExistence(timeout: 6))
        internet.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertTrue(app.descendants(matching: .any)["dev-route-Internet relay"].waitForExistence(timeout: 12))
        capture("studio-internet", app)
        app.terminate()
        app.launchEnvironment["TEST_STUDIO"] = try XCTUnwrap(env["UNAVAILABLE_PORT"])
        app.launch()
        settings(route: "Internet relay")
        XCTAssertEqual(app.buttons["current-mac"].label, "Test Studio")
        app.launchEnvironment["TEST_STUDIO"] = try XCTUnwrap(env["STUDIO_PORT"])
        app.terminate()
        app.launch()
        settings()
        XCTAssertEqual(app.buttons["current-mac"].label, "Test Studio")
        app.buttons["switch-mac"].tap()
        checkDraft("Laptop draft")
        let plus = app.buttons["New Chat"].firstMatch
        XCTAssertTrue(plus.waitForExistence(timeout: 12))
        plus.tap()
        let prompt = app.alerts["New Chat"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 6))
        prompt.textFields.firstMatch.typeText("Choose host")
        XCTAssertTrue(prompt.buttons["Create on Relay test Mac"].exists)
        capture("choose-host", app)
        prompt.buttons["Create on Test Studio"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["messageComposer"].firstMatch.waitForExistence(timeout: 14))
        capture("created-on-studio", app)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["chat-22222222-2222-2222-2222-222222222222"].waitForExistence(timeout: 12))
        settings()
        XCTAssertEqual(app.buttons["current-mac"].label, "Test Studio")
        app.buttons["switch-mac"].tap()
        checkDraft("Laptop draft")
        settings()
        XCTAssertEqual(app.buttons["current-mac"].label, "Relay test Mac")
        app.buttons["Done"].tap()
        app.buttons["Connection"].tap()
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["switch-mac-menu"].exists, "Switch Mac is no longer in the connection menu")
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.buttons["switch-mac"].waitForExistence(timeout: 5))
        app.buttons["switch-mac"].tap()
        checkDraft("Studio draft")
        // The same UUID on the two computers must produce two independently
        // selectable rows. Selecting the laptop opens its own isolated draft.
        let chatsTab = tab("Chats",app)
        XCTAssertTrue(chatsTab.waitForExistence(timeout: 12))
        chatsTab.tap()
        func pickComputerFilter(_ option: String) {
            let filter = app.buttons["chat-computers"].firstMatch
            XCTAssertTrue(filter.waitForExistence(timeout: 6))
            filter.tap()
            let choice = app.buttons[option].firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 5), "Filter menu should list \(option)")
            Thread.sleep(forTimeInterval: 0.6)  // a tap while the menu is still opening is lost
            choice.tap()
        }
        let filterButton = app.buttons["chat-computers"].firstMatch
        XCTAssertTrue(filterButton.waitForExistence(timeout: 6))
        XCTAssertEqual(filterButton.value as? String, "All", "Both computers are visible by default")
        let laptop = app.buttons.matching(NSPredicate(format:"label == %@", "Loose chat, Relay test Mac")).firstMatch
        let studio = app.buttons.matching(NSPredicate(format:"label == %@", "Loose chat, Test Studio")).firstMatch
        XCTAssertTrue(laptop.waitForExistence(timeout: 12) && studio.waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["All Threads"].exists)
        capture("all-computers", app)
        pickComputerFilter("Test Studio")
        XCTAssertTrue(laptop.waitForNonExistence(timeout: 4))
        XCTAssertTrue(studio.exists)
        pickComputerFilter("Relay test Mac")
        XCTAssertTrue(studio.waitForNonExistence(timeout: 4))
        XCTAssertTrue(laptop.waitForExistence(timeout: 6))
        pickComputerFilter("All")
        XCTAssertTrue(studio.waitForExistence(timeout: 6))
        // The drafts are in the project, which is in the Chatterbox tab, not Chats.
        XCTAssertFalse(app.buttons.matching(NSPredicate(format:"label BEGINSWITH %@", "Test project")).firstMatch.exists)
        tab("Chatterbox",app).tap()
        let project = app.buttons.matching(NSPredicate(format:"label == %@", "Test project, Relay test Mac")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 8))
        project.tap()
        let field = app.descendants(matching:.any)["messageComposer"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 12))
        XCTAssertEqual(field.value as? String,"Laptop draft")
        XCTAssertEqual(app.buttons["chat-title"].value as? String,"Relay test Mac")
        capture("laptop-from-studio",app)
        app.terminate()
        app.launch()
        settings()
        XCTAssertEqual(app.buttons["current-mac"].label, "Test Studio")
        for _ in 0..<5 where !app.buttons["settings-unpair"].isHittable { app.swipeUp() }
        app.buttons["settings-unpair"].tap()
        app.buttons["Unpair"].tap()
        XCTAssertTrue(app.buttons["Connection"].waitForExistence(timeout: 10))
        app.terminate()
        app.launch()
        settings()
        XCTAssertFalse(app.buttons["switch-mac"].exists)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Relay test Mac")).firstMatch.exists)
        for _ in 0..<5 where !app.buttons["settings-unpair"].isHittable { app.swipeUp() }
        app.buttons["settings-unpair"].tap()
        app.buttons["Unpair"].tap()
        XCTAssertTrue(app.buttons["scan-dev-code"].waitForExistence(timeout: 8))
    }
}
#endif
