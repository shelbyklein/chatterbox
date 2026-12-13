#if RELAY_TEST
import XCTest

extension HomeNavTests {
    @MainActor func testDevRelayPairAndRestore() throws {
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
        for _ in 0..<5 where !app.buttons["settings-unpair"].isHittable { app.swipeUp() }
        app.buttons["settings-unpair"].tap()
        app.buttons["Unpair"].tap()
        XCTAssertTrue(app.buttons["scan-dev-code"].waitForExistence(timeout: 8))
    }
}
#endif
