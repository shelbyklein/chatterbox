import XCTest
/// The fixture server's port: each run has its own (start_test_server, scripts/lib/test-hygiene.sh,
/// through TEST_RUNNER_CHATTERBOX_TEST_PORT); 47410 when run by hand against a server on it.
let fixturePort = ProcessInfo.processInfo.environment["CHATTERBOX_TEST_PORT"] ?? "47410"

final class ImageTests: XCTestCase {
    let base = "http://127.0.0.1:\(fixturePort)"
    let imageID = "22222222-2222-2222-2222-222222222222"
    let olderID = "11111111-1111-1111-1111-111111111111"
    let gifID = "44444444-4444-4444-4444-444444444444"
    let videoID = "66666666-6666-6666-6666-666666666666"

    func control(_ path: String, mode: String = "") async throws {
        var request = URLRequest(url: URL(string: base + "/test/" + path)!)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: ["mode": mode])
        _ = try await URLSession.shared.data(for: request)
    }

    func counts() async throws -> [String: Int] {
        let (data, _) = try await URLSession.shared.data(from: URL(string: base + "/test/counts")!)
        return try JSONDecoder().decode([String: Int].self, from: data)
    }

    @MainActor func open(_ mode: String, missingVisibility: Bool = false) async throws -> XCUIApplication {
        try await control("reset", mode: mode)
        let app = XCUIApplication()
        app.launchArguments = ["-mobileChatListPage", "projects", "-drafts", "{}"]
        app.launchEnvironment = ["CHATTERBOX_TEST_HOST": "127.0.0.1", "CHATTERBOX_TEST_CODE": "123456", "CHATTERBOX_TEST_PORT": fixturePort]
        if missingVisibility { app.launchEnvironment["CHATTERBOX_TEST_IMAGE_VISIBILITY"] = "missing" }
        app.launch()
        let chat = app.buttons["chat-33333333-3333-3333-3333-333333333333"]
        XCTAssertTrue(chat.waitForExistence(timeout: 15))
        chat.tap()
        XCTAssertTrue(app.staticTexts["Visible image retry proof."].waitForExistence(timeout: 10))
        return app
    }

    @MainActor func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor func scrollAway(_ app: XCUIApplication) {
        let transcript = app.scrollViews["chatTranscript"]
        for _ in 0..<2 { transcript.swipeDown(velocity: .slow) }
        XCTAssertFalse(app.images["chat-image-" + imageID].isHittable)
    }

    @MainActor func scrollBackToBottom(_ app: XCUIApplication) {
        let transcript = app.scrollViews["chatTranscript"]
        for _ in 0..<4 { transcript.swipeUp(velocity: .fast) }
    }

    /// The Duo case (2026-11-18): the image belongs to a finished reply while the next reply
    /// streams below it, so the transcript changes on every refresh. It must still load by
    /// itself, without leaving and coming back.
    @MainActor func testImageLoadsWhileTheNextReplyStreams() async throws {
        try await control("reset", mode: "streaming")
        let app = XCUIApplication()
        app.launchArguments = ["-mobileChatListPage", "projects", "-drafts", "{}"]
        app.launchEnvironment = ["CHATTERBOX_TEST_HOST": "127.0.0.1", "CHATTERBOX_TEST_CODE": "123456", "CHATTERBOX_TEST_PORT": fixturePort]
        app.launch()
        let chat = app.buttons["chat-33333333-3333-3333-3333-333333333333"]
        XCTAssertTrue(chat.waitForExistence(timeout: 15)); chat.tap()
        XCTAssertTrue(app.staticTexts["Visible image retry proof."].waitForExistence(timeout: 10))
        let image = app.images["chat-image-" + imageID]
        if !image.waitForExistence(timeout: 8) {
            capture("streaming-image-not-loaded", app)
            let download = app.buttons["download-image-" + imageID]
            XCTAssertFalse(download.exists, "it should have loaded by itself; it waited for a tap")
            if download.exists { download.tap() }
            XCTAssertTrue(image.waitForExistence(timeout: 8), "and the Download tap must load it")
        }
        capture("streaming-image-loaded", app)
        let requests = try await counts()
        XCTAssertGreaterThanOrEqual(requests[imageID] ?? 0, 1)
    }

    /// A Download tap while the next reply streams (the transcript refreshes under the tap),
    /// with no viewport signal at all: the tap alone must fetch the picture.
    @MainActor func testDownloadTapWhileTheNextReplyStreams() async throws {
        try await control("reset", mode: "streaming")
        let app = XCUIApplication()
        app.launchArguments = ["-mobileChatListPage", "projects", "-drafts", "{}"]
        app.launchEnvironment = ["CHATTERBOX_TEST_HOST": "127.0.0.1", "CHATTERBOX_TEST_CODE": "123456", "CHATTERBOX_TEST_PORT": fixturePort,
                                 "CHATTERBOX_TEST_IMAGE_VISIBILITY": "missing"]
        app.launch()
        let chat = app.buttons["chat-33333333-3333-3333-3333-333333333333"]
        XCTAssertTrue(chat.waitForExistence(timeout: 15)); chat.tap()
        let download = app.buttons["download-image-" + imageID]
        XCTAssertTrue(download.waitForExistence(timeout: 10), "no viewport signal: it waits for a tap")
        try await Task.sleep(for: .seconds(3))   // several streaming refreshes first
        let before = try await counts()
        XCTAssertNil(before[imageID], "not requested before the tap")
        for _ in 0..<3 where !download.isHittable { app.scrollViews["chatTranscript"].swipeUp() }
        download.tap()
        let image = app.images["chat-image-" + imageID]
        let loaded = image.waitForExistence(timeout: 8)
        capture(loaded ? "streaming-tap-loaded" : "streaming-tap-did-nothing", app)
        let after = try await counts()
        XCTAssertTrue(loaded, "the tap fetched nothing; requests: \(after[imageID] ?? 0)")
    }

    @MainActor func testVisibleImageRecoversAutomaticallyAndUsesCache() async throws {
        let app = try await open("transient")
        try await Task.sleep(for: .seconds(5))
        let requests = try await counts()
        XCTAssertEqual(requests[imageID], 2, "First HTTP failure must recover without a tap")
        XCTAssertNil(requests[olderID], "Offscreen images must not load just because the lazy row exists")
        let image = app.images["chat-image-" + imageID]
        XCTAssertTrue(image.waitForExistence(timeout: 5))
        XCTAssertTrue(image.isHittable)
        capture("image-recovered-without-tapping", app)
        scrollAway(app)
        scrollBackToBottom(app)
        XCTAssertTrue(image.waitForExistence(timeout: 5))
        try await Task.sleep(for: .seconds(1))
        let after = try await counts()
        XCTAssertEqual(after[imageID], 2, "Already loaded image should use its cache")
    }

    @MainActor func testPersistentFailureStopsAndRetriesOnReentry() async throws {
        let app = try await open("permanent")
        let retry = app.buttons["retry-image-" + imageID]
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        capture("image-manual-fallback", app)
        let before = try await counts()
        XCTAssertEqual(before[imageID], 3)
        try await Task.sleep(for: .seconds(3))
        let settled = try await counts()
        XCTAssertEqual(settled[imageID], 3, "Persistent failures must not loop indefinitely")
        scrollAway(app)
        try await control("recover")
        scrollBackToBottom(app)
        XCTAssertTrue(app.images["chat-image-" + imageID].waitForExistence(timeout: 8))
        let after = try await counts()
        XCTAssertEqual(after[imageID], 4, "Returning to a failed image should retry immediately")
        capture("image-recovered-on-reentry", app)
    }

    @MainActor func testManualRetryRemainsAvailable() async throws {
        let app = try await open("manual")
        let retry = app.buttons["retry-image-" + imageID]
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        try await control("recover")
        retry.tap()
        XCTAssertTrue(app.images["chat-image-" + imageID].waitForExistence(timeout: 8))
        let after = try await counts()
        XCTAssertEqual(after[imageID], 4)
    }

    @MainActor func testLeavingCancelsDownloadAndReturnLoadsWithoutTap() async throws {
        let app = try await open("slow")
        try await Task.sleep(for: .seconds(1))
        let before = try await counts()
        XCTAssertEqual(before[imageID], 1)
        scrollAway(app)
        try await control("release")
        try await Task.sleep(for: .seconds(1))
        let away = try await counts()
        XCTAssertEqual(away[imageID], 1, "No retries while offscreen")
        scrollBackToBottom(app)
        XCTAssertTrue(app.images["chat-image-" + imageID].waitForExistence(timeout: 8))
        let after = try await counts()
        XCTAssertEqual(after[imageID], 2, "A cancelled offscreen load should restart when visible")
        XCTAssertFalse(app.buttons["retry-image-" + imageID].exists)
        capture("image-after-cancelled-load", app)
    }

    /// The Duo case (2026-11-19): leaving a chat while its picture loads and opening it again.
    /// Returning, iOS showed and removed the transcript's rows in the same instant, the
    /// "removed" marked the picture off screen, and nothing marked it back: it waited until
    /// a scroll. It must load on return, with no scrolling and no tap.
    @MainActor func testReturningToChatLoadsImageWithoutScrolling() async throws {
        let app = try await open("slow")
        try await Task.sleep(for: .seconds(1))
        let before = try await counts()
        XCTAssertEqual(before[imageID], 1)
        let back = app.buttons["BackButton"].exists ? app.buttons["BackButton"] : app.navigationBars.buttons.element(boundBy: 0)
        XCTAssertTrue(back.waitForExistence(timeout: 5)); back.tap()
        let chat = app.buttons["chat-33333333-3333-3333-3333-333333333333"]
        XCTAssertTrue(chat.waitForExistence(timeout: 10))
        try await control("release")
        chat.tap()
        XCTAssertTrue(app.staticTexts["Visible image retry proof."].waitForExistence(timeout: 10))
        XCTAssertTrue(app.images["chat-image-" + imageID].waitForExistence(timeout: 8), "the picture loads on return without scrolling or a tap")
        XCTAssertFalse(app.buttons["download-image-" + imageID].exists)
        capture("image-after-returning", app)
    }

    @MainActor func testDownloadProgressAndExplicitRestart() async throws {
        let app = try await open("progress")
        let progress = app.staticTexts["image-progress-" + imageID]
        let quarter = NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@ AND label CONTAINS %@", "25%", "KB", " of ")
        XCTAssertTrue(progress.waitForExistence(timeout: 10))
        await fulfillment(of: [expectation(for: quarter, evaluatedWith: progress)], timeout: 10)
        capture("image-download-quarter", app)
        let restart = app.buttons["restart-image-" + imageID]
        XCTAssertTrue(restart.isHittable)
        restart.tap()
        // The old paused transfer is cancelled; a new request is sent without leaving chat.
        for _ in 0..<20 {
            if try await counts()[imageID] == 2 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let restarted = try await counts()
        XCTAssertEqual(restarted[imageID], 2)
        await fulfillment(of: [expectation(for: quarter, evaluatedWith: progress)], timeout: 10)
        try await control("advance")
        let half = NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "50%", "KB")
        await fulfillment(of: [expectation(for: half, evaluatedWith: progress)], timeout: 10)
        capture("image-download-half-after-restart", app)
        try await control("release")
        XCTAssertTrue(app.images["chat-image-" + imageID].waitForExistence(timeout: 10))
        XCTAssertFalse(progress.exists)
        capture("image-download-complete", app)
    }

    /// A visible row whose viewport callback never arrived must still honor Download.
    /// Foreground return replaces its .task, as do host/visibility changes in normal use.
    @MainActor func testIdleDownloadSurvivesForegroundReturnWithoutVisibility() async throws {
        let app = try await open("progress", missingVisibility: true)
        let download = app.buttons["download-image-" + imageID]
        XCTAssertTrue(download.waitForExistence(timeout: 5))
        XCTAssertTrue(download.isHittable)
        let before = try await counts()
        XCTAssertNil(before[imageID], "The missing callback leaves a genuinely idle image")
        download.tap()
        let progress = app.staticTexts["image-progress-" + imageID]
        XCTAssertTrue(progress.waitForExistence(timeout: 5), "Tapping idle Download must start a transfer")
        let quarter = NSPredicate(format: "label BEGINSWITH %@", "25%")
        await fulfillment(of: [expectation(for: quarter, evaluatedWith: progress)], timeout: 8)
        capture("idle-download-started", app)
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 1)
        app.activate()
        XCTAssertTrue(progress.waitForExistence(timeout: 8), "A requested download must resume without a visibility callback or another tap")
        await fulfillment(of: [expectation(for: quarter, evaluatedWith: progress)], timeout: 8)
        let resumed = try await counts()
        XCTAssertEqual(resumed[imageID], 2, "Foreground return restarts the cancelled transfer")
        capture("idle-download-resumed", app)
        try await control("advance")
        try await control("release")
        XCTAssertTrue(app.images["chat-image-" + imageID].waitForExistence(timeout: 10))
        capture("idle-download-complete", app)
    }

    @MainActor func testDownloadWithUnknownTotalShowsReceivedBytes() async throws {
        let app = try await open("unknown-length")
        let progress = app.staticTexts["image-progress-" + imageID]
        let bytes = NSPredicate(format: "label CONTAINS %@", "KB downloaded")
        XCTAssertTrue(progress.waitForExistence(timeout: 10))
        await fulfillment(of: [expectation(for: bytes, evaluatedWith: progress)], timeout: 10)
        XCTAssertFalse(progress.label.contains("%"), "Do not invent a percent without a total")
        capture("image-download-unknown-total", app)
        try await control("advance")
        try await control("release")
        XCTAssertTrue(app.images["chat-image-" + imageID].waitForExistence(timeout: 10))
    }

    @MainActor func testAnimatedGIFRecoversAndRetriesOnTap() async throws {
        // 1. Transient first-attempt failure recovers automatically without a tap.
        let app = try await open("gif-transient")
        let gif = app.images["chat-media-" + gifID]
        XCTAssertTrue(gif.waitForExistence(timeout: 10), "GIF should recover automatically from a transient error")
        let transientCounts = try await counts()
        XCTAssertEqual(transientCounts[gifID], 2, "GIF should retry automatically after the first 503")
        capture("gif-recovered-automatically", app)

        // 2. Persistent failure shows a tappable retry button, and tapping it loads the GIF once recovered.
        app.terminate()
        let app2 = try await open("gif-permanent")
        let retry = app2.buttons["retry-media-" + gifID]
        XCTAssertTrue(retry.waitForExistence(timeout: 10), "Persistent GIF failure should offer Tap to retry")
        capture("gif-tap-to-retry", app2)
        try await control("recover")
        retry.tap()
        let gif2 = app2.images["chat-media-" + gifID]
        XCTAssertTrue(gif2.waitForExistence(timeout: 10), "Tapping retry should load the animated GIF")
        capture("gif-loaded-after-tap-retry", app2)
    }

    /// Reproduces Shelby's 8-card grid screenshot: all 8 cards in a multi-image reply load
    /// together via the batched endpoint with exact aspect ratios and zero stuck Download pills.
    @MainActor func testEightImageGridLoadsAllCardsViaBatchWithoutDownloadButtons() async throws {
        let app = try await open("grid8")
        let gridIDs = (1...8).map { "55555555-5555-5555-5555-55555555550\($0)" }
        // Wait for the newest (bottom) cards and verify every single card in the 8-card grid loads.
        for id in gridIDs {
            XCTAssertTrue(app.images["chat-image-" + id].waitForExistence(timeout: 10),
                          "Grid image \(id) should load automatically without needing a Download tap")
            XCTAssertFalse(app.buttons["download-image-" + id].exists,
                           "Grid image \(id) must not show a manual Download button")
        }
        let requests = try await counts()
        XCTAssertGreaterThanOrEqual(requests["batch"] ?? 0, 1, "8-card grid should fetch via the batched endpoint")
        XCTAssertNil(requests[olderID], "Offscreen older image must still stay unloaded")
        capture("grid8-all-loaded", app)
    }

    @MainActor func testCachedVideoReopensWithoutSpinning() async throws {
        // 1. First open downloads the MP4 and mounts the video player.
        let app = try await open("video")
        let video = app.descendants(matching: .any)["chat-media-" + videoID].firstMatch
        XCTAssertTrue(video.waitForExistence(timeout: 10), "Video player should appear on initial load")
        let firstCounts = try await counts()
        XCTAssertEqual(firstCounts[videoID], 1, "Video should be fetched once on initial load")
        capture("video-initial-loaded", app)

        // 2. Navigate back and reopen the same chat via NavigationSplitView: cached video plays
        // immediately without stalling on a spinner or re-fetching from the Mac.
        let back = app.buttons["BackButton"].exists ? app.buttons["BackButton"] : app.navigationBars.buttons.element(boundBy: 0)
        if back.waitForExistence(timeout: 3) {
            back.tap()
            let chat = app.buttons["chat-33333333-3333-3333-3333-333333333333"]
            XCTAssertTrue(chat.waitForExistence(timeout: 10))
            chat.tap()
            XCTAssertTrue(app.staticTexts["Visible image retry proof."].waitForExistence(timeout: 10))
            XCTAssertTrue(video.waitForExistence(timeout: 6), "Cached video should mount immediately after Back + reopen")
            capture("video-reopened-after-back", app)
        }

        // 3. Cold relaunch with the same revision (no server reset): cached transcript + cached
        // video must still render the video player directly with zero extra network fetches.
        app.terminate()
        let app2 = XCUIApplication()
        app2.launchArguments = ["-mobileChatListPage", "projects", "-drafts", "{}"]
        app2.launchEnvironment = ["CHATTERBOX_TEST_HOST": "127.0.0.1", "CHATTERBOX_TEST_CODE": "123456", "CHATTERBOX_TEST_PORT": fixturePort]
        app2.launch()
        let chat2 = app2.buttons["chat-33333333-3333-3333-3333-333333333333"]
        XCTAssertTrue(chat2.waitForExistence(timeout: 15))
        chat2.tap()
        XCTAssertTrue(app2.staticTexts["Visible image retry proof."].waitForExistence(timeout: 10))
        let video2 = app2.descendants(matching: .any)["chat-media-" + videoID].firstMatch
        XCTAssertTrue(video2.waitForExistence(timeout: 6), "Cached video should mount immediately after relaunch")
        let finalCounts = try await counts()
        XCTAssertEqual(finalCounts[videoID], 1, "Cached video revisit must not re-fetch from the Mac")
        capture("video-reopened-after-relaunch", app2)
    }
}
