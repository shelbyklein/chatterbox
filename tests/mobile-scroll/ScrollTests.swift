import XCTest
/// The fixture server's port: each run has its own (start_test_server, scripts/lib/test-hygiene.sh,
/// through TEST_RUNNER_CHATTERBOX_TEST_PORT); 47410 when run by hand against a server on it.
let fixturePort = ProcessInfo.processInfo.environment["CHATTERBOX_TEST_PORT"] ?? "47410"
final class ScrollTests: XCTestCase {
 override func setUp() { continueAfterFailure = false }
 let base = "http://127.0.0.1:\(fixturePort)"
 let chat = "chat-33333333-3333-3333-3333-333333333333"
 func control(_ path: String, body: [String: Any] = [:]) async throws {
  var request = URLRequest(url: URL(string: base + "/test/" + path)!)
  request.httpMethod = "POST"
  request.httpBody = try JSONSerialization.data(withJSONObject: body)
  _ = try await URLSession.shared.data(for: request)
 }
 @MainActor func openChat(keyboardButton: String? = nil, delayedSend: Bool = false) -> XCUIApplication {
  let app = XCUIApplication()
  app.launchArguments = ["-mobileChatListPage", "projects", "-drafts", "{}"]
  if delayedSend { app.launchArguments += ["-sendDelayEnabled", "YES", "-sendDelaySeconds", "30"] }
  if let keyboardButton { app.launchArguments += ["-mobileHideKeyboardButtonPosition", keyboardButton] }
  app.launchEnvironment = ["CHATTERBOX_TEST_HOST": "127.0.0.1", "CHATTERBOX_TEST_CODE": "123456", "CHATTERBOX_TEST_PORT": fixturePort]
  app.launch()
  let row = app.buttons[chat]
  XCTAssertTrue(row.waitForExistence(timeout: 15)); row.tap()
  XCTAssertTrue(text(app, "Answer 30").waitForExistence(timeout: 10))
  return app
 }
 @MainActor func scrollBackToEnd(_ app: XCUIApplication) {
  let transcript = app.scrollViews["chatTranscript"]
  for _ in 0..<8 {
   if atEnd(app) { break }
   transcript.swipeUp(velocity: .fast)
  }
 }
 @MainActor func composer(_ app: XCUIApplication) -> XCUIElement {
  app.textViews["messageComposer"].exists ? app.textViews["messageComposer"] : app.textFields["messageComposer"]
 }
 func advance() async throws {
  var request = URLRequest(url: URL(string: base + "/test/advance")!); request.httpMethod = "POST"
  _ = try await URLSession.shared.data(for: request)
 }
 func text(_ app: XCUIApplication, _ part: String) -> XCUIElement {
  app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
 }
 @MainActor func readingAnchor(_ app: XCUIApplication) throws -> XCUIElement {
  // Every row is in accessibility (the transcript isn't lazy): read the tree once and take the
  // first "Answer" row inside the visible transcript, rather than asking each row in turn,
  // which takes seconds over 60 rows (long enough for a held send to time out).
  let transcript = app.scrollViews["chatTranscript"]
  let top = max(transcript.frame.minY, app.navigationBars.firstMatch.frame.maxY), bottom = transcript.frame.maxY
  func rows(_ s: XCUIElementSnapshot) -> [XCUIElementSnapshot] { [s] + s.children.flatMap(rows) }
  let row = try rows(transcript.snapshot()).first {
   $0.elementType == .staticText && $0.label.hasPrefix("Answer ") && $0.frame.minY > top && $0.frame.maxY < bottom
  }
  let label = try XCTUnwrap(row?.label)
  return app.staticTexts.containing(NSPredicate(format: "label == %@", label)).firstMatch
 }
 @MainActor func assertAtBottom(_ app: XCUIApplication, _ last: XCUIElement) {
  XCTAssertFalse(app.staticTexts["latest-response"].exists)
  XCTAssertTrue(last.isHittable)
  let gap = composer(app).frame.minY - last.frame.maxY
  XCTAssertGreaterThanOrEqual(gap, 0, "Last row is above the composer")
  XCTAssertLessThan(gap, 105, "No reply-sized gap under the last row")
 }
 // Start from the actual end, read back a screen, then drag partway toward the end.
 @MainActor func revealJump(_ app: XCUIApplication) {
  let area = app.scrollViews["chatTranscript"].frame
  let origin = app.coordinate(withNormalizedOffset: .zero)
  let start = origin.withOffset(CGVector(dx: area.midX, dy: 140))
  let end = origin.withOffset(CGVector(dx: area.midX, dy: 390))
  for _ in 0..<2 {
   start.press(forDuration:0.05, thenDragTo:end, withVelocity:.slow, thenHoldForDuration:0.15)
  }
  dragTowardEnd(app)
 }
 // Scroll upward until `first` (the start of the latest reply) sits well below the viewport,
 // then drag slightly downward so ↓ ("Jump to latest reply") appears with `first` still offscreen.
 @MainActor func revealJumpAbove(_ app: XCUIApplication, above first: XCUIElement) {
  let transcript = app.scrollViews["chatTranscript"]
  let cutoff = composer(app).frame.minY + 180
  for _ in 0..<12 {
   if first.exists && first.frame.minY > cutoff { break }
   transcript.swipeDown(velocity: .fast)
  }
  dragTowardEnd(app)
 }
 @MainActor func dragTowardEnd(_ app: XCUIApplication) {
  let area = app.scrollViews["chatTranscript"].frame
  let origin = app.coordinate(withNormalizedOffset: .zero)
  let start = origin.withOffset(CGVector(dx: area.midX, dy: 330))
  let end = origin.withOffset(CGVector(dx: area.midX, dy: 210))
  start.press(forDuration:0.05, thenDragTo:end, withVelocity:.slow, thenHoldForDuration:0.15)
 }
 @MainActor func assertJumpAtTop(_ app:XCUIApplication, _ first:XCUIElement) {
  // Duo retracts the navigation bar while scrolling down. Its accessibility
  // frame still describes the expanded bar, even when the title is offscreen.
  let bar = app.navigationBars.firstMatch.frame
  let area = app.scrollViews["chatTranscript"].frame
  let top = max(area.minY,bar.minY)
  let expanded = max(area.minY,bar.maxY)
  let y = first.frame.minY
  XCTAssertTrue(first.isHittable)
  XCTAssertTrue((top - 1...top + 19).contains(y) || (expanded - 1...expanded + 19).contains(y),
                "First line at \(y) should start at the visible top (\(top) collapsed, \(expanded) expanded)")
 }
 @MainActor func dragAcross(_ app: XCUIApplication, y: CGFloat, from: CGFloat, to: CGFloat) {
  // The transcript extends under the Duo rail. Use the editor's horizontal
  // bounds so these swipes stay in the content and clear both edge gestures.
  let frame = composer(app).frame
  let origin = app.coordinate(withNormalizedOffset: .zero)
  let start = origin.withOffset(CGVector(dx: frame.minX + frame.width * from, dy: y))
  let end = origin.withOffset(CGVector(dx: frame.minX + frame.width * to, dy: y))
  start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0)
 }

 @MainActor func testSmallTablesFitConversation() async throws {
  try await control("reset")
  try await control("table")
  let app = openChat()
  let label = text(app,"Balance after covering")
  XCTAssertTrue(label.waitForExistence(timeout: 6))
  try await Task.sleep(for: .seconds(1.3))
  capture("compact-tables", app)
  let value = text(app,"$3,080.00")
  let first = text(app,"$5,200.00")
  let rightEdge = composer(app).frame.maxX + 12
  XCTAssertTrue(first.isHittable)
  XCTAssertTrue(value.isHittable)
  XCTAssertLessThanOrEqual(value.frame.maxX, rightEdge)
  XCTAssertGreaterThan(label.frame.height, value.frame.height * 1.5)
  XCTAssertLessThan(label.frame.maxX, value.frame.minX)
  XCTAssertEqual(first.frame.maxX, value.frame.maxX, accuracy: 2)
  XCTAssertLessThan(label.frame.maxY, text(app,"Next period").frame.minY)
  let actual = text(app,"$399.00")
  XCTAssertTrue(actual.exists)
  XCTAssertLessThanOrEqual(actual.frame.maxX, rightEdge)
  XCTAssertLessThan(text(app,"$420.00").frame.maxX, actual.frame.minX)
 }

 @MainActor func testWideTableStillScrolls() async throws {
  try await control("reset")
  try await control("wide-table")
  let app = openChat()
  let first = text(app,"Period 01")
  XCTAssertTrue(first.waitForExistence(timeout: 6))
  try await Task.sleep(for: .seconds(1.3))
  let y = text(app,"$100.00").frame.midY
  XCTAssertGreaterThan(first.frame.width, 110, "Wide tables preserve the width of longer headers")
  let x = first.frame.minX
  dragAcross(app, y: y, from: 0.8, to: 0.2)
  XCTAssertLessThan(first.frame.minX, x - 20)
  capture("wide-table-scrolled", app)
  dragAcross(app, y: y, from: 0.25, to: 0.8)
  XCTAssertTrue(first.isHittable, "Scrolling back inside a wide table must keep the chat open")
 }

 @MainActor func testRightSwipeFromMiddleOfThread() async throws {
  try await control("reset")
  try await control("long")
  let app = openChat()
  let transcript = app.scrollViews["chatTranscript"]
  let y = (app.navigationBars.firstMatch.frame.maxY + composer(app).frame.minY) / 2
  dragAcross(app, y: y, from: 0.74, to: 0.24)
  XCTAssertTrue(transcript.isHittable, "A left swipe inside the conversation leaves it open")
  dragAcross(app, y: y, from: 0.4, to: 0.48)
  XCTAssertTrue(transcript.isHittable, "Small sideways movements should not navigate")
  capture("before-right-swipe", app)
  dragAcross(app, y: y, from: 0.38, to: 0.88)
  XCTAssertTrue(app.buttons[chat].waitForExistence(timeout: 5))
  XCTAssertTrue(app.buttons[chat].isHittable)
  capture("after-right-swipe", app)
 }

 @MainActor func testBackSwipeLeavesCodeAndComposerAlone() async throws {
  try await control("reset")
  try await control("code")
  let app = openChat()
  let code = text(app,"horizontalExample")
  XCTAssertTrue(code.waitForExistence(timeout: 5))
  try await Task.sleep(for: .seconds(1.2))
  let y = code.frame.midY
  let originalX = code.frame.minX
  capture("code-before-swipe", app)
  dragAcross(app, y: y, from: 0.8, to: 0.2)
  capture("code-after-swipe", app)
  XCTAssertLessThan(code.frame.minX, originalX - 10, "Code scrolls horizontally")
  dragAcross(app, y: y, from: 0.25, to: 0.8)
  XCTAssertTrue(code.exists, "A right swipe in the code scroller should leave the thread open")
  dragAcross(app, y: composer(app).frame.midY, from: 0.25, to: 0.8)
  XCTAssertTrue(app.scrollViews["chatTranscript"].isHittable)
 }

 @MainActor func testOpenAndJumpToWholeAnswer() async throws {
  try await control("reset")
  try await control("multipart")
  let app = openChat()
  let first = text(app,"The layout is ready")
  XCTAssertTrue(first.waitForExistence(timeout: 6))
  try await Task.sleep(for: .seconds(1.4))
  XCTAssertFalse(first.isHittable)
  XCTAssertTrue(text(app,"End of this answer").isHittable)
  XCTAssertFalse(app.staticTexts["latest-response"].exists)
  capture("whole-answer",app)
  revealJumpAbove(app, above: first)
  let jump = app.buttons["scroll-to-bottom"]
  XCTAssertTrue(jump.waitForExistence(timeout: 3))
  XCTAssertEqual(jump.label, "Jump to latest reply")
  jump.tap()
  try await Task.sleep(for: .milliseconds(400))
  assertJumpAtTop(app,first)
  XCTAssertTrue(text(app,"Layout preview").isHittable)
  XCTAssertFalse(text(app,"End of this answer").isHittable)
 }

 @MainActor func testOpenRunningThread() async throws {
  try await control("reset")
  try await control("long")
  try await control("live")
  let app = openChat()
  let progress = text(app,"Latest progress update")
  XCTAssertTrue(progress.waitForExistence(timeout: 6))
  try await Task.sleep(for: .seconds(1.5))
  XCTAssertTrue(progress.isHittable)
  XCTAssertFalse(app.staticTexts["latest-response"].exists)
  let y = progress.frame.minY
  for _ in 0..<5 { try await advance() }
  try await Task.sleep(for: .seconds(2.4))
  XCTAssertEqual(progress.frame.minY,y,accuracy: 3)
  capture("open-running",app)
 }

 @MainActor func testOpenAtBottomAfterInlineQuestion() async throws {
  try await control("reset")
  try await control("async")
  let app = openChat()
  let ask = text(app,"Which size should I use?")
  XCTAssertTrue(ask.waitForExistence(timeout:6))
  try await Task.sleep(for:.seconds(1.5))
  capture("open-inline-question",app)
  XCTAssertFalse(ask.isHittable)
  XCTAssertTrue(text(app,"Last progress line").isHittable)
  XCTAssertFalse(app.staticTexts["latest-response"].exists)
 }

 @MainActor func testImageAboveAnswerResizesAfterOpening() async throws {
  try await control("reset")
  try await control("hold-image")
  let app = openChat()
  let anchor = text(app,"Answer 30")
  try await Task.sleep(for:.seconds(2))
  XCTAssertTrue(anchor.isHittable)
  let preceding = text(app,"Answer 29")
  let oldY = preceding.frame.minY
  // Offscreen images don't download until visible. Send the actual dimensions
  // with the next revision and check that the placeholder really grew.
  try await control("image-size")
  XCTAssertTrue(text(app,"Image dimensions received").waitForExistence(timeout:8))
  try await Task.sleep(for:.seconds(1))
  try await control("release-image")
  XCTAssertLessThan(preceding.frame.minY, oldY - 100)
  assertAtBottom(app,text(app,"Image dimensions received"))
 }

 @MainActor func testOpenAtBottomAfterApproval() async throws {
  try await control("reset")
  try await control("long")
  try await control("pending")
  let app = openChat()
  let ask = text(app,"Review this change?")
  XCTAssertTrue(ask.waitForExistence(timeout: 6))
  try await Task.sleep(for: .seconds(1.4))
  capture("open-approval",app)
  XCTAssertFalse(ask.isHittable)
  XCTAssertTrue(text(app,"Last status line").isHittable)
  XCTAssertFalse(app.staticTexts["latest-response"].exists)
 }

 @MainActor func testIncomingTurnFollowsBottom() async throws {
  try await control("reset")
  try await control("long")
  let app = openChat()
  let end = text(app, "End of the long reply")
  XCTAssertTrue(end.waitForExistence(timeout: 8))
  try await Task.sleep(for: .seconds(1.5))
  XCTAssertTrue(end.isHittable)
  // A small nudge that leaves us in the bottom zone must not disable following.
  let area = app.scrollViews["chatTranscript"].frame
  let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: area.midX, dy: 230))
  let before = end.frame.minY
  start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 26)),
              withVelocity: .slow, thenHoldForDuration: 0.3)
  try await Task.sleep(for: .milliseconds(600))
  XCTAssertLessThan(abs(end.frame.minY - before), 40)
  XCTAssertTrue(end.isHittable)
  try await control("multipart")
  let last = text(app, "End of this answer")
  XCTAssertTrue(last.waitForExistence(timeout: 10))
  try await Task.sleep(for: .seconds(1.4))
  capture("incoming-at-bottom", app)
  XCTAssertTrue(last.isHittable, "Follow the new turn all the way to its last line")
  XCTAssertLessThan(last.frame.maxY, composer(app).frame.minY)
  XCTAssertFalse(text(app,"The layout is ready").isHittable)
 }

 @MainActor func testNewTurnKeepsReadingPosition() async throws {
  try await control("reset")
  let app = openChat()
  let older = text(app,"Answer 29")
  // A short answer may already leave the previous turn visible at the bottom.
  readOlder(app)
  for _ in 0..<4 where !older.isHittable { readOlder(app) }
  XCTAssertTrue(older.isHittable)
  try await Task.sleep(for: .milliseconds(700))
  let before = older.frame
  try await control("new-turn")
  XCTAssertTrue(text(app,"Reply from another device").waitForExistence(timeout: 10))
  XCTAssertTrue(older.isHittable)
  XCTAssertEqual(older.frame.minY,before.minY,accuracy:1)
  app.terminate()
  let reopened = openChat()
  XCTAssertFalse(text(reopened,"Answer 29").exists, "Only two turns survive reopening")
 }

 @MainActor func testOpenAtLastMessage() async throws {
  try await control("reset")
  try await control("long")
  let app=openChat()
  let first=text(app,"Start of the long reply")
  XCTAssertTrue(first.waitForExistence(timeout:8))
  try await Task.sleep(for:.seconds(1.6))
  capture("open-long-answer",app)
  XCTAssertFalse(first.isHittable)
  XCTAssertTrue(text(app,"End of the long reply").isHittable)
  XCTAssertFalse(app.staticTexts["latest-response"].exists)
  XCTAssertTrue(app.buttons["Queued draft"].exists, "The queue stays available and does not count as a turn")
  XCTAssertTrue(text(app,"Question 29").exists)
  XCTAssertFalse(text(app,"Question 28").exists)
  // With a queue showing the transcript extends under the composer. Measure the
  // actual offset change, even if the final line is still in the scroll view.
  let last = text(app,"End of the long reply")
  let originalY = last.frame.minY
  readOlder(app)
  try await Task.sleep(for:.seconds(1))
  capture("reading-after-open",app)
  XCTAssertGreaterThan(last.frame.minY,originalY + 75,"The opening anchor yields to the reader")
 }
 @MainActor func testArrowNearBottomWithQueuedDraft() async throws {
  try await control("reset")
  try await control("long")
  let app = openChat()
  let last = text(app,"End of the long reply")
  XCTAssertTrue(last.waitForExistence(timeout:8))
  try await Task.sleep(for: .seconds(1.5))
  let originalY = last.frame.maxY
  let jump = app.buttons["scroll-to-bottom"]
  let area = app.scrollViews["chatTranscript"].frame
  let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: area.midX, dy: 260))
  func move(_ dy: CGFloat) {
   start.press(forDuration:0.05, thenDragTo:start.withOffset(CGVector(dx:0,dy:dy)),
               withVelocity:.slow, thenHoldForDuration:0.3)
  }
  move(94)
  move(-70)
  try await Task.sleep(for:.milliseconds(400))
  let remaining = last.frame.maxY - originalY
  capture("just-above-end",app)
  XCTAssertTrue((2..<40).contains(remaining), "Remaining distance was \(remaining)")
  XCTAssertTrue(jump.isHittable, "Keep the down arrow available until the actual end")
  jump.tap()
  try await Task.sleep(for:.milliseconds(650))
  XCTAssertEqual(last.frame.maxY,originalY,accuracy:2)
  XCTAssertFalse(jump.exists)
  capture("exact-end",app)
 }

 @MainActor func testJumpToLatestReply() async throws {
  try await control("reset")
  try await control("long")
  let app=openChat()
  let first=text(app,"Start of the long reply")
  XCTAssertTrue(first.waitForExistence(timeout:8))
  let jump=app.buttons["scroll-to-bottom"]
  revealJumpAbove(app, above: first)
  XCTAssertTrue(jump.waitForExistence(timeout:3))
  XCTAssertEqual(jump.label,"Jump to latest reply")
  XCTAssertFalse(first.isHittable)
  jump.tap()
  XCTAssertEqual(jump.label,"Scroll to bottom")
  try await Task.sleep(for:.milliseconds(400))
  capture("jump-to-reply",app)
  assertJumpAtTop(app,first)
  XCTAssertFalse(text(app,"End of the long reply").isHittable)
  XCTAssertTrue(app.buttons["Queued draft"].exists)
 }

 @MainActor func testSecondTapJumpsToEnd() async throws {
  try await control("reset")
  try await control("long")
  let app=openChat()
  let first=text(app,"Start of the long reply")
  let jump=app.buttons["scroll-to-bottom"]
  revealJumpAbove(app, above: first)
  XCTAssertTrue(jump.waitForExistence(timeout:3))
  XCTAssertEqual(jump.label,"Jump to latest reply")
  // Keep the two taps together. Inspecting the whole accessibility tree can
  // take longer than the three-second timeout on a busy simulator.
  jump.tap()
  jump.tap()
  XCTAssertTrue(jump.waitForNonExistence(timeout:3))
  try await Task.sleep(for:.seconds(1.2))
  XCTAssertFalse(first.isHittable)
  XCTAssertTrue(text(app,"End of the long reply").isHittable)
  capture("second-tap-bottom",app)
 }

 @MainActor func testReplyJumpResetsOnDrag() async throws {
  try await control("reset")
  try await control("long")
  let app=openChat()
  let first=text(app,"Start of the long reply")
  let transcript=app.scrollViews["chatTranscript"]
  let jump=app.buttons["scroll-to-bottom"]
  revealJumpAbove(app, above: first)
  XCTAssertTrue(jump.waitForExistence(timeout:3))
  XCTAssertEqual(jump.label,"Jump to latest reply")
  jump.tap()
  XCTAssertEqual(jump.label,"Scroll to bottom")
  // Dragging further down into the long reply keeps the down arrow targeting the bottom
  // (never jumping back up to the start of the reply).
  transcript.swipeUp()
  XCTAssertEqual(jump.label,"Scroll to bottom")
  try await Task.sleep(for:.milliseconds(600))
  XCTAssertFalse(first.isHittable)
  // Scrolling back above the latest reply resets the down arrow to Jump to latest reply.
  revealJumpAbove(app, above: first)
  XCTAssertTrue(jump.waitForExistence(timeout:3))
  XCTAssertEqual(jump.label,"Jump to latest reply")
 }

 /// Inside a long reply (already past its first line), scrolling down shows ⤓ (Scroll to bottom)
 /// and a single tap jumps straight to the end rather than jumping upward to the reply's start.
 @MainActor func testDownArrowInsideLongReplyJumpsStraightToBottom() async throws {
  try await control("reset")
  try await control("long")
  let app = openChat()
  let first = text(app, "Start of the long reply")
  let end = text(app, "End of the long reply")
  XCTAssertTrue(end.waitForExistence(timeout: 8))
  try await Task.sleep(for: .seconds(1.2))
  // Scroll up ~2 screens while staying inside the long reply (below its start).
  revealJump(app)
  XCTAssertFalse(first.isHittable, "Still inside the long reply, below its first line")
  XCTAssertFalse(end.isHittable, "Scrolled away from the bottom")
  let jump = app.buttons["scroll-to-bottom"]
  XCTAssertTrue(jump.waitForExistence(timeout: 3))
  XCTAssertEqual(jump.label, "Scroll to bottom", "Inside a long reply, down arrow goes straight to bottom")
  capture("inside-long-reply-scroll-to-bottom", app)
  jump.tap()
  XCTAssertTrue(jump.waitForNonExistence(timeout: 3))
  try await Task.sleep(for: .milliseconds(900))
  XCTAssertTrue(end.isHittable, "Single tap reached the very bottom of the long reply")
  XCTAssertFalse(first.isHittable)
  capture("inside-long-reply-at-bottom", app)
 }

 /// Tapping ↓ once on a short reply adds tail padding so it sits at the top, and that spacer
 /// clears cleanly when the button auto-hides after 3s or when the user drags instead of tapping ⤓.
 @MainActor func testShortReplyJumpClearsSpacerAfterAutoHideAndDrag() async throws {
  try await control("reset")
  let app = openChat()
  let answer = text(app, "Answer 30")
  XCTAssertTrue(answer.waitForExistence(timeout: 8))
  try await Task.sleep(for: .seconds(1.2))
  let transcript = app.scrollViews["chatTranscript"]
  for _ in 0..<6 where !text(app, "Answer 27").exists { transcript.swipeDown(velocity: .fast) }
  XCTAssertTrue(text(app, "Answer 27").waitForExistence(timeout: 6))
  for _ in 0..<3 { transcript.swipeDown(velocity: .fast) }
  dragTowardEnd(app)
  let jump = app.buttons["scroll-to-bottom"]
  XCTAssertTrue(jump.waitForExistence(timeout: 3))
  XCTAssertEqual(jump.label, "Jump to latest reply")
  jump.tap()
  XCTAssertEqual(jump.label, "Scroll to bottom")
  try await Task.sleep(for: .milliseconds(400))
  assertJumpAtTop(app, answer)
  capture("short-reply-top-with-spacer", app)
  // Wait for 3s auto-hide without tapping ⤓: spacer must clear so no blank void remains.
  XCTAssertTrue(jump.waitForNonExistence(timeout: 4.5))
  try await Task.sleep(for: .milliseconds(500))
  assertAtBottom(app, answer)
  capture("short-reply-spacer-cleared-after-autohide", app)
  // Repeat and drag manually right after Tap 1: spacer must also clear on drag.
  for _ in 0..<4 { transcript.swipeDown(velocity: .fast) }
  dragTowardEnd(app)
  XCTAssertTrue(jump.waitForExistence(timeout: 3))
  jump.tap()
  try await Task.sleep(for: .milliseconds(400))
  assertJumpAtTop(app, answer)
  dragTowardEnd(app)
  try await Task.sleep(for: .milliseconds(700))
  assertAtBottom(app, answer)
  capture("short-reply-spacer-cleared-after-drag", app)
 }

 /// Flinging downward and tapping ⤓ while still decelerating must reach the bottom and stay
 /// hidden (never re-shown by a stale idle callback), even with a queued-draft tray present.
 @MainActor func testTapDownArrowWhileDeceleratingStaysHiddenAtBottom() async throws {
  try await control("reset")
  try await control("long")
  let app = openChat()
  let first = text(app, "Start of the long reply")
  let end = text(app, "End of the long reply")
  XCTAssertTrue(end.waitForExistence(timeout: 8))
  try await Task.sleep(for: .seconds(1.2))
  let transcript = app.scrollViews["chatTranscript"]
  // Scroll up near the top of the long reply so a fast flick down still coasts above the bottom.
  for _ in 0..<6 where !first.isHittable { transcript.swipeDown(velocity: .fast) }
  // Fast flick downward, then immediately tap the scroll button while still decelerating.
  let area = transcript.frame
  let origin = app.coordinate(withNormalizedOffset: .zero)
  let start = origin.withOffset(CGVector(dx: area.midX, dy: area.minY + 340))
  let dest = origin.withOffset(CGVector(dx: area.midX, dy: area.minY + 140))
  start.press(forDuration: 0.02, thenDragTo: dest, withVelocity: .fast, thenHoldForDuration: 0)
  let jump = app.buttons["scroll-to-bottom"]
  XCTAssertTrue(jump.waitForExistence(timeout: 2))
  jump.tap()
  if jump.exists && jump.label == "Scroll to bottom" {
   jump.tap()
  }
  XCTAssertTrue(jump.waitForNonExistence(timeout: 3))
  try await Task.sleep(for: .seconds(1.2))
  XCTAssertTrue(end.isHittable, "Reached the bottom after tapping during deceleration")
  XCTAssertFalse(jump.exists, "Down arrow stayed hidden after landing at bottom")
  // Rubber-banding downward while already at the exact bottom must not falsely show the down arrow.
  dragTowardEnd(app)
  try await Task.sleep(for: .milliseconds(500))
  XCTAssertFalse(jump.exists, "At exact bottom with queued draft, down arrow stays hidden")
  capture("decelerating-tap-stayed-hidden", app)
 }

 @MainActor func testArrowInsideLongStream() async throws {
  try await control("reset")
  try await control("long")
  for _ in 0..<28 { try await advance() }
  let app = openChat()
  let reply = text(app, "Streaming reply")
  XCTAssertTrue(reply.waitForExistence(timeout: 8))
  try await Task.sleep(for: .seconds(1.5))
  let bottomY = reply.frame.maxY
  XCTAssertLessThan(bottomY, composer(app).frame.minY)
  revealJump(app)
  let jump = app.buttons["scroll-to-bottom"]
  XCTAssertTrue(jump.waitForExistence(timeout: 3))
  XCTAssertGreaterThan(reply.frame.maxY, bottomY + 100)
  capture("working-before-jump", app)
  jump.tap()
  try await Task.sleep(for: .seconds(1.2))
  capture("working-after-jump", app)
  XCTAssertEqual(reply.frame.maxY, bottomY, accuracy: 12, "One tap inside a running reply should reach its last line")
  XCTAssertFalse(jump.exists)
  let original = reply.label
  for _ in 0..<3 { try await advance() }
  try await Task.sleep(for: .seconds(2.5))
  XCTAssertNotEqual(reply.label, original)
  XCTAssertEqual(reply.frame.maxY, bottomY, accuracy: 12, "Keep the next update in view")
  capture("working-following", app)
 }

 @MainActor func testJumpDuringToolWork() async throws {
  try await control("reset")
  try await control("long")
  try await control("working")
  let app = openChat()
  let progress = text(app, "Checking the report pages")
  XCTAssertTrue(progress.waitForExistence(timeout: 8))
  try await Task.sleep(for: .seconds(1.5))
  let endY = progress.frame.maxY
  revealJump(app)
  let jump = app.buttons["scroll-to-bottom"]
  XCTAssertTrue(jump.waitForExistence(timeout: 3))
  XCTAssertEqual(jump.label, "Scroll to bottom")
  jump.tap()
  try await Task.sleep(for: .seconds(1.2))
  XCTAssertTrue(progress.isHittable)
  XCTAssertEqual(progress.frame.maxY, endY, accuracy: 12)
  XCTAssertFalse(jump.exists)
  capture("jump-to-progress", app)
 }

 @MainActor func testJumpToStreamingReply() async throws {
  try await control("reset")
  try await control("long")
  let app=openChat()
  readOlder(app)
  readOlder(app)
  try await advance()
  let reply=text(app,"Streaming reply")
  XCTAssertTrue(reply.waitForExistence(timeout:8))
  XCTAssertFalse(reply.isHittable, "A new reply must not pull the reader down before the tap")
  dragTowardEnd(app)
  let jump=app.buttons["scroll-to-bottom"]
  XCTAssertTrue(jump.waitForExistence(timeout:3))
  XCTAssertEqual(jump.label, "Scroll to bottom")
  jump.tap()
  XCTAssertTrue(jump.waitForNonExistence(timeout:3))
  try await Task.sleep(for:.seconds(1.3))
  XCTAssertTrue(reply.isHittable)
  let endY=reply.frame.maxY
  let originalText=reply.label
  try await advance()
  try await Task.sleep(for:.seconds(2.5))
  XCTAssertNotEqual(reply.label,originalText)
  XCTAssertEqual(reply.frame.maxY,endY,accuracy:12,"The growing reply stays pinned to the bottom")
 }

 @MainActor func testOpenAtBottomIncludesTrailingFiles() async throws {
  try await control("reset")
  try await control("finished")
  let app=openChat()
  let notice=text(app,"Saved to the project")
  XCTAssertTrue(notice.waitForExistence(timeout:8))
  try await Task.sleep(for:.seconds(1.6))
  capture("open-finished-reply",app)
  XCTAssertTrue(notice.isHittable)
  XCTAssertTrue(text(app,"Report preview").isHittable)
  XCTAssertTrue(text(app,"Finish the report").isHittable)
  XCTAssertTrue(app.buttons["Queued draft"].exists)
  XCTAssertFalse(app.staticTexts["latest-response"].exists)
 }
 @MainActor func testTwoTurnsAndEarlier() async throws {
  try await control("reset")
  let app=openChat()
  try await Task.sleep(for:.seconds(1.7))
  capture("open-short-answer",app)
  assertAtBottom(app,text(app,"Answer 30"))
  XCTAssertTrue(text(app,"Question 29").exists)
  XCTAssertFalse(text(app,"Answer 28").exists)
  XCTAssertFalse(app.buttons["load-earlier-messages"].exists, "no manual Load earlier messages button")
  for _ in 0..<5 where !text(app,"Question 28").exists { readOlder(app) }
  XCTAssertTrue(text(app,"Question 28").waitForExistence(timeout:6), "scrolling to the top automatically loads the previous turn")
  XCTAssertFalse(text(app,"Question 27").exists, "loads one previous turn at a time without cascading")
  for _ in 0..<5 where !text(app,"Question 27").exists { readOlder(app) }
  XCTAssertTrue(text(app,"Question 27").waitForExistence(timeout:6), "scrolling up again loads the next previous turn")
  XCTAssertFalse(text(app,"Question 26").exists)
  capture("two-more-turns",app)
  app.terminate()
  let reopened=openChat()
  try await Task.sleep(for:.seconds(1.5))
  XCTAssertFalse(text(reopened,"Answer 28").exists)
  assertAtBottom(reopened,text(reopened,"Answer 30"))
 }
 /// Opening a chat and scrolling up straight away, while it still pins the newest message, once
 /// froze the app in a LazyVStack layout loop (3 in 3 runs of this test). Several times over.
 @MainActor func testFreezeOnEarlyScroll() async throws {
  for _ in 0..<4 {
   try await control("reset")
   let app = openChat()
   // Straight away, while opening still pins the newest message (as the failing tests do).
   for _ in 0..<3 { app.scrollViews["chatTranscript"].swipeDown(velocity: .slow) }
   readOlder(app)
   XCTAssertTrue(app.scrollViews["chatTranscript"].exists)
   app.terminate()
  }
 }
 @MainActor func readOlder(_ app: XCUIApplication) {
  let transcript = app.scrollViews["chatTranscript"]
  let top = max(transcript.frame.minY, app.navigationBars.firstMatch.frame.maxY) + 40
  let origin = app.coordinate(withNormalizedOffset: .zero)
  let start = origin.withOffset(CGVector(dx: transcript.frame.midX, dy: top))
  let end = origin.withOffset(CGVector(dx: transcript.frame.midX, dy: top + 200))
  start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
 }
 @MainActor func testReadingPositionSurvivesImagePreview() async throws {
  try await control("reset")
  try await control("image")
  let app = openChat()
  let image = app.images["chat-image-22222222-2222-2222-2222-222222222222"]
  // Move deliberately toward older replies, including when the image starts in view on iPad.
  readOlder(app)
  for _ in 0..<8 {
   if image.exists && image.isHittable && image.frame.minY > app.navigationBars.firstMatch.frame.maxY { break }
   readOlder(app)
  }
  XCTAssertTrue(image.isHittable)
  let before = image.frame
  capture("reading-before-image-preview", app)
  image.tap()
  // Pictures open in comment mode (Shelby, 2026-11-20), closed with Cancel; Done before that.
  let close = app.buttons["Cancel"].waitForExistence(timeout: 5) ? app.buttons["Cancel"] : app.buttons["Done"]
  XCTAssertTrue(close.exists, "the picture opens with a way to close it")
  close.tap()
  try await Task.sleep(for: .seconds(2))
  XCTAssertTrue(image.isHittable, "Closing an image preview pulled the reader away")
  XCTAssertEqual(image.frame.minY, before.minY, accuracy: 1, "Closing an image preview moved the reading position")
  capture("reading-after-image-preview", app)
 }
 @MainActor func testReadingPositionHoldsWhileTallImageLoads() async throws {
  try await control("reset")
  try await control("hold-image")
  let app = openChat()
  let anchor = text(app, "Answer 29")
  readOlder(app)
  for _ in 0..<8 {
   if anchor.exists && anchor.isHittable && anchor.frame.minY > app.navigationBars.firstMatch.frame.maxY { break }
   readOlder(app)
  }
  XCTAssertTrue(anchor.isHittable)
  let before = anchor.frame
  let (data, _) = try await URLSession.shared.data(from: URL(string: base + "/test/image-requests")!)
  let requests = try JSONDecoder().decode([String: Int].self, from: data)
  XCTAssertGreaterThan(requests["count"] ?? 0, 0, "The held image must be in the viewport and loading")
  capture("reading-before-tall-image-load", app)
  try await control("release-image")
  XCTAssertTrue(app.images["chat-image-22222222-2222-2222-2222-222222222222"].waitForExistence(timeout: 8))
  try await Task.sleep(for: .seconds(2))
  XCTAssertTrue(anchor.isHittable, "Image expansion pulled the reader away")
  XCTAssertEqual(anchor.frame.minY, before.minY, accuracy: 1, "Loading a tall image moved the reading position")
  capture("reading-after-tall-image-load", app)
 }
 @MainActor func testReadingPositionSurvivesReactivation() async throws {
  try await control("reset")
  let app = openChat()
  for _ in 0..<3 { app.scrollViews["chatTranscript"].swipeDown(velocity: .slow) }
  let anchor = try readingAnchor(app)
  let label = String(anchor.label.prefix(10)), before = anchor.frame
  capture("reading-before-app-return", app)
  XCUIDevice.shared.press(.home)
  try await Task.sleep(for: .seconds(1))
  app.activate()
  try await Task.sleep(for: .seconds(2))
  let same = text(app, label)
  XCTAssertTrue(same.isHittable, "Returning to the app pulled the reader to the bottom")
  XCTAssertEqual(same.frame.minY, before.minY, accuracy: 1, "Returning to the app moved the reading position")
  capture("reading-after-app-return", app)
  // New content and explicit refresh still must not take over.
  try await advance()
  try await Task.sleep(for: .seconds(2))
  app.buttons["Session Menu"].tap(); app.buttons["Refresh Session"].tap()
  try await Task.sleep(for: .seconds(1))
  XCTAssertTrue(same.isHittable)
  XCTAssertEqual(same.frame.minY, before.minY, accuracy: 1)
  capture("reading-after-return-and-refresh", app)
  // Scrolling back to the end resumes following, including after another app return.
  scrollBackToEnd(app)
  XCTAssertTrue(text(app, "Streaming reply").waitForExistence(timeout: 5))
  XCUIDevice.shared.press(.home); app.activate()
  try await advance(); try await Task.sleep(for: .seconds(2))
  XCTAssertTrue(atEnd(app))
 }
 /// The reader is looking at the end when the newest streaming text is on screen.
 func atEnd(_ app: XCUIApplication) -> Bool {
  let e = text(app, "Streaming reply")
  return e.exists && e.isHittable
 }
 @MainActor func testReadingPositionHoldsWhileStreaming() async throws {
  try await control("reset")
  let app = openChat()
  // Opens at the newest message.
  XCTAssertTrue(text(app, "Answer 30").waitForExistence(timeout: 10))
  XCTAssertTrue(text(app, "Answer 30").isHittable, "opens at the end")
  capture("1-opened-at-end", app)
  // Following: new streamed text stays in view while at the end.
  try await advance()
  XCTAssertTrue(text(app, "Streaming reply").waitForExistence(timeout: 8))
  try await Task.sleep(for: .seconds(2))
  XCTAssertTrue(atEnd(app), "follows while at the end")
  // Two short turns may fit entirely on screen. Scroll up to auto-load earlier turns above the live turn.
  for _ in 0..<6 where !text(app,"Answer 27").exists { readOlder(app) }
  XCTAssertTrue(text(app,"Answer 27").waitForExistence(timeout:6))
  let anchor = try readingAnchor(app)
  XCTAssertFalse(atEnd(app))
  let label = String(anchor.label.prefix(10)), frame = anchor.frame   // "Answer NN."
  capture("2-reading-above", app)
  let jumpButton = app.buttons["scroll-to-bottom"]
  if jumpButton.exists {
   XCTAssertEqual(jumpButton.label, "Jump to previous message", "scrolling up shows only the up arrow, never scroll-to-bottom")
  }
  XCTAssertFalse(app.buttons["scroll-reply-start"].exists, "old separate up scroll arrow stays removed")
  // Several streamed revisions (the app polls about every 1.2s): the position must not move.
  for _ in 0..<5 {
   try await advance()
   try await Task.sleep(for: .seconds(1.6))
   let same = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
   XCTAssertTrue(same.exists, "anchor still visible")
   XCTAssertEqual(same.frame.minY, frame.minY, accuracy: 1, "position held through a streamed revision")
  }
  capture("3-still-reading", app)
  // Scroll back to the end: following resumes.
  scrollBackToEnd(app)
  try await Task.sleep(for: .seconds(1))
  XCTAssertTrue(atEnd(app), "scrolling back reaches the end")
  capture("4-after-scroll-back", app)
  // At the end again: following resumes.
  try await advance(); try await Task.sleep(for: .seconds(2.5))
  XCTAssertTrue(atEnd(app), "follows again after the jump")
  // Read up again, then send: your own message goes to the end.
  for _ in 0..<4 { app.swipeDown(velocity: .slow) }
  XCTAssertFalse(atEnd(app))
  let composer = app.textFields["messageComposer"].exists ? app.textFields["messageComposer"] : app.textViews["messageComposer"]
  composer.tap(); composer.typeText("hello")
  let submit = app.buttons["Send"].exists ? app.buttons["Send"] : app.buttons["queueComposerMessage"]
  submit.tap()
  XCTAssertTrue(text(app, "Sent from the test").waitForExistence(timeout: 8))
  try await Task.sleep(for: .seconds(2))
  XCTAssertTrue(text(app, "Sent from the test").isHittable, "send returns to the end")
  capture("5-after-send", app)
 }

 /// Sending from older messages should jump before the Mac responds, then track
 /// the last line as the same assistant message grows beyond the viewport.
 @MainActor func testSubmitFollowsStreamingReply() async throws {
  try await control("reset")
  try await control("hold")
  let app = openChat()
  let previous = text(app, "Answer 30")
  for _ in 0..<6 where !text(app, "Answer 27").exists || previous.isHittable { readOlder(app) }
  XCTAssertTrue(text(app, "Answer 27").waitForExistence(timeout: 6))
  let field = composer(app)
  field.tap()
  field.typeText("Follow this response")
  XCTAssertFalse(previous.isHittable)
  app.buttons["Send"].tap()
  try await Task.sleep(for: .milliseconds(500))
  XCTAssertFalse(text(app, "Sent from the test").exists)
  assertAtBottom(app, previous)
  try await control("release")
  let sent = text(app, "Sent from the test")
  XCTAssertTrue(sent.waitForExistence(timeout: 8))
  try await Task.sleep(for: .seconds(2))
  XCTAssertTrue(sent.isHittable)
  for step in 1...2 {
   try await control("respond", body: ["step": step])
   let tail = text(app, "Latest line \(step)")
   XCTAssertTrue(tail.waitForExistence(timeout: 8))
   try await Task.sleep(for: .seconds(1.6))
   XCTAssertTrue(tail.isHittable)
   XCTAssertLessThan(tail.frame.maxY, field.frame.minY)
   XCTAssertFalse(sent.isHittable)
  }
  capture("following-submitted-reply", app)
 }

 /// A tall draft collapses before the Mac replies. The text must stay in the
 /// visible transcript throughout that resize, rather than scrolling into blank space.
 @MainActor func testMultilineSendKeepsTranscriptVisible() async throws {
  try await control("reset")
  try await control("delay", body: ["seconds": 3])
  let app = openChat()
  let field = composer(app)
  field.tap()
  field.typeText((1...6).map { "Line \($0) of my longer message." }.joined(separator: "\n"))
  capture("6-multiline-before-send", app)
  XCTAssertTrue(text(app, "Answer 30").isHittable, "growing the draft hid the newest reply before sending")
  app.buttons["Send"].tap()
  // Keep sampling through the resize and queued scroll operations, before acknowledgment.
  for _ in 0..<3 {
   let latest = text(app, "Answer 30")
   XCTAssertTrue(latest.isHittable, "latest transcript text left the viewport while clearing the composer")
  }
  let sent = text(app, "Sent from the test")
  XCTAssertTrue(sent.waitForExistence(timeout: 10))
  for _ in 0..<4 {
   XCTAssertTrue(sent.isHittable, "acknowledgment or queued scroll displaced the sent message")
   XCTAssertLessThan(sent.frame.maxY, field.frame.minY + 1, "sent message is covered by the composer")
   try await Task.sleep(for: .milliseconds(400))
  }
  capture("7-multiline-after-send", app)
 }

 /// A user reading elsewhere during a slow send takes over from the send's follow request.
 @MainActor func testReadingDuringSendWinsOverAcknowledgment() async throws {
  try await verifyReadingDuringSend(delayed: false)
 }
 @MainActor func testReadingAfterDelayedSendNow() async throws {
  try await verifyReadingDuringSend(delayed: true)
 }
 @MainActor func verifyReadingDuringSend(delayed: Bool) async throws {
  try await control("reset")
  try await control("hold")
  let app = openChat(delayedSend: delayed)
  let field = composer(app)
  field.tap(); field.typeText("Send while I read")
  app.buttons["Send"].tap()
  if delayed {
   let sendNow = app.buttons["delayed-send-now"]
   XCTAssertTrue(sendNow.waitForExistence(timeout: 4))
   XCTAssertTrue(sendNow.isHittable)
   sendNow.tap()
  }
  // Drag inside the transcript and hold before releasing, so the acknowledgment is tested
  // against a settled reading position rather than a fling still decelerating.
  let transcript = app.scrollViews["chatTranscript"]
  XCTAssertTrue(transcript.exists)
  let origin = app.coordinate(withNormalizedOffset: .zero)
  let top = max(transcript.frame.minY, app.navigationBars.firstMatch.frame.maxY) + 30
  let start = origin.withOffset(CGVector(dx: field.frame.midX, dy: top))
  let end = origin.withOffset(CGVector(dx: field.frame.midX, dy: min(top + 300, field.frame.minY - 30)))
  start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
  let anchor = try readingAnchor(app)
  let label = String(anchor.label.prefix(10)), before = anchor.frame
  try await control("release")
  try await Task.sleep(for: .seconds(3))
  let same = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
  XCTAssertTrue(same.isHittable, "send response pulled the reader away")
  XCTAssertEqual(same.frame.minY, before.minY, accuracy: 1, "send response moved the reading position")
  XCTAssertFalse(text(app, "The Mac may have applied").exists, "fixture exceeded the client's request timeout")
  capture("8-reading-during-send", app)
 }
 @MainActor func testKeyboardButtonLeft() async throws {
  try await control("reset")
  let app = openChat(keyboardButton: "left")
  let box = composer(app)
  box.tap()
  let button = app.buttons["dismiss-keyboard"]
  XCTAssertTrue(button.waitForExistence(timeout: 5))
  XCTAssertLessThan(button.frame.midX, box.frame.midX)
  XCTAssertTrue(button.isHittable)
  capture("keyboard-button-left", app)
  button.tap()
  XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4))
 }
 @MainActor func testKeyboardButtonNone() async throws {
  try await control("reset")
  let app = openChat(keyboardButton: "none")
  let box = composer(app)
  box.tap()
  XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
  box.typeText("Still typing")
  XCTAssertFalse(app.buttons["dismiss-keyboard"].exists)
  capture("keyboard-button-none", app)
  let transcript = app.scrollViews["chatTranscript"]
  let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx:box.frame.midX, dy:box.frame.minY - 180))
  start.press(forDuration:0.05, thenDragTo:start.withOffset(CGVector(dx:0,dy:110)),withVelocity:.slow,thenHoldForDuration:0.05)
  XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4))
  XCTAssertTrue(transcript.exists)
  XCTAssertEqual(box.value as? String, "Still typing")
 }
 @MainActor func testHideKeyboardButtonAndNoScrollArrows() async throws {
  try await control("reset")
  let app = openChat()
  let box = composer(app)
  XCTAssertTrue(box.waitForExistence(timeout: 5))
  let hideKeyboard = app.buttons["dismiss-keyboard"]
  XCTAssertFalse(hideKeyboard.exists, "hide-keyboard button should be hidden when keyboard is closed")
  // 1. Open keyboard at bottom: hide-keyboard button appears and tapping it closes the keyboard.
  box.tap()
  XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "keyboard should open when tapping composer")
  XCTAssertTrue(hideKeyboard.waitForExistence(timeout: 5), "hide-keyboard button should appear above the open keyboard")
  XCTAssertGreaterThan(hideKeyboard.frame.midX, box.frame.midX, "Right is the default")
  capture("9-keyboard-open-at-bottom", app)
  hideKeyboard.tap()
  try await Task.sleep(for: .milliseconds(600))
  XCTAssertEqual(app.keyboards.count, 0, "tapping hide-keyboard should dismiss the keyboard")
  XCTAssertFalse(hideKeyboard.exists, "hide-keyboard button should disappear once keyboard closes")
  // 1b. Open keyboard again and scroll the thread: scrolling immediately hides the keyboard.
  box.tap()
  XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "keyboard should reopen when tapping composer")
  let transcript = app.scrollViews["chatTranscript"]
  let origin = app.coordinate(withNormalizedOffset: .zero)
  let midX = box.frame.midX
  let scrollTop = max(transcript.frame.minY, app.navigationBars.firstMatch.frame.maxY) + 30
  let scrollUpStart = origin.withOffset(CGVector(dx: midX, dy: scrollTop))
  let scrollUpEnd = origin.withOffset(CGVector(dx: midX, dy: min(scrollTop + 160, box.frame.minY - 30)))
  scrollUpStart.press(forDuration: 0.05, thenDragTo: scrollUpEnd, withVelocity: .slow, thenHoldForDuration: 0.05)
  XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4), "scrolling a thread should dismiss the keyboard")
  XCTAssertFalse(hideKeyboard.exists, "hide-keyboard button should disappear when scroll hides keyboard")
  // 2. Scroll away from the bottom (upward toward older messages): earlier turns auto-load and the floating arrow becomes an up arrow.
  for _ in 0..<6 where !text(app, "Answer 27").exists { transcript.swipeDown(velocity: .fast) }
  XCTAssertTrue(text(app, "Answer 27").waitForExistence(timeout: 6))
  for _ in 0..<4 { transcript.swipeDown(velocity: .fast) }
  XCTAssertFalse(app.buttons["scroll-reply-start"].exists, "old separate up scroll arrow stays removed")
  let scrollBottom = app.buttons["scroll-to-bottom"]
  XCTAssertTrue(scrollBottom.waitForExistence(timeout: 3), "up arrow appears when scrolling up")
  XCTAssertEqual(scrollBottom.label, "Jump to previous message", "scrolling up switches the floating arrow to an up arrow")
  capture("10-scrolled-up-up-arrow", app)
  // 3. Scroll down toward the bottom (short drag up inside the visible transcript above the composer):
  // The floating arrow flips back to scroll down, stays visible after releasing for ~3 seconds, then auto-hides.
  let dragStart = origin.withOffset(CGVector(dx: midX, dy: box.frame.minY - 60))
  let dragEnd = origin.withOffset(CGVector(dx: midX, dy: box.frame.minY - 220))
  dragStart.press(forDuration: 0.05, thenDragTo: dragEnd, withVelocity: .slow, thenHoldForDuration: 0.1)
  XCTAssertTrue(scrollBottom.waitForExistence(timeout: 3), "scroll-to-bottom appears when scrolling down toward the bottom")
  XCTAssertNotEqual(scrollBottom.label, "Jump to previous message", "scrolling down switches the up arrow back to a down arrow")
  try await Task.sleep(for: .seconds(1.5))
  XCTAssertTrue(scrollBottom.exists, "scroll-to-bottom stays visible after letting go during the 3s delay")
  capture("11-scroll-to-bottom-visible", app)
  XCTAssertTrue(scrollBottom.waitForNonExistence(timeout: 4), "scroll-to-bottom hides automatically after the 3s delay")
  // 4. A short answer must align to the same top edge as a long one.
  dragStart.press(forDuration: 0.05, thenDragTo: dragEnd, withVelocity: .slow, thenHoldForDuration: 0.1)
  XCTAssertTrue(scrollBottom.waitForExistence(timeout: 3), "scroll-to-bottom reappears on next downward scroll")
  scrollBottom.tap()
  XCTAssertEqual(scrollBottom.label, "Scroll to bottom")
  try await Task.sleep(for: .milliseconds(400))
  capture("12-scroll-to-bottom-tapped", app)
  let answer = text(app,"Answer 30")
  assertJumpAtTop(app,answer)
  let firstY = answer.frame.minY
  scrollBottom.tap()
  XCTAssertTrue(scrollBottom.waitForNonExistence(timeout: 3))
  try await Task.sleep(for: .milliseconds(900))
  XCTAssertGreaterThan(answer.frame.minY, firstY + 20, "Second tap removes the padding below short replies")
 }

 /// Scrolling up switches the floating arrow to an up arrow, and each tap jumps to the
 /// previous response or prompt (auto-loading earlier turns as needed). Scrolling down
 /// flips it right back to the down arrow.
 @MainActor func testScrollUpArrowStepsThroughTurns() async throws {
  try await control("reset")
  try await control("long")
  let app = openChat()
  let end = text(app, "End of the long reply.")
  XCTAssertTrue(end.waitForExistence(timeout: 10))
  let box = composer(app)
  let transcript = app.scrollViews["chatTranscript"]
  let origin = app.coordinate(withNormalizedOffset: .zero)
  let midX = box.frame.midX
  let topY = max(transcript.frame.minY, app.navigationBars.firstMatch.frame.maxY) + 40
  // Scroll up slightly from the bottom of the long reply: up arrow appears.
  let upStart = origin.withOffset(CGVector(dx: midX, dy: topY))
  let upEnd = origin.withOffset(CGVector(dx: midX, dy: min(topY + 180, box.frame.minY - 40)))
  upStart.press(forDuration: 0.05, thenDragTo: upEnd, withVelocity: .slow, thenHoldForDuration: 0.1)
  let jump = app.buttons["scroll-to-bottom"]
  XCTAssertTrue(jump.waitForExistence(timeout: 3), "up arrow appears when scrolling up")
  XCTAssertEqual(jump.label, "Jump to previous message")
  capture("up-arrow-visible", app)
  // Tap 1: jumps to the start of the latest response ("Answer 30. Start of the long reply.").
  jump.tap()
  let answer30 = text(app, "Answer 30. Start of the long reply.")
  XCTAssertTrue(answer30.waitForExistence(timeout: 4))
  try await Task.sleep(for: .milliseconds(500))
  assertJumpAtTop(app, answer30)
  // Tap 2: jumps to its prompt ("Question 30").
  XCTAssertTrue(jump.exists && jump.label == "Jump to previous message")
  jump.tap()
  let q30 = text(app, "Question 30")
  XCTAssertTrue(q30.waitForExistence(timeout: 4))
  try await Task.sleep(for: .milliseconds(500))
  assertJumpAtTop(app, q30)
  // Tap 3: jumps to the previous response ("Answer 29.").
  XCTAssertTrue(jump.exists && jump.label == "Jump to previous message")
  jump.tap()
  let a29 = text(app, "Answer 29.")
  XCTAssertTrue(a29.waitForExistence(timeout: 4))
  try await Task.sleep(for: .milliseconds(500))
  assertJumpAtTop(app, a29)
  // Tap 4: jumps to the previous prompt ("Question 29").
  XCTAssertTrue(jump.exists && jump.label == "Jump to previous message")
  jump.tap()
  let q29 = text(app, "Question 29")
  XCTAssertTrue(q29.waitForExistence(timeout: 4))
  try await Task.sleep(for: .milliseconds(500))
  XCTAssertTrue(q29.isHittable)
  // Tap 5: auto-loads earlier turns and jumps to "Answer 28.".
  XCTAssertTrue(jump.exists && jump.label == "Jump to previous message")
  jump.tap()
  let a28 = text(app, "Answer 28.")
  XCTAssertTrue(a28.waitForExistence(timeout: 6), "tapping up at the top of loaded turns auto-loads and jumps to Answer 28")
  try await Task.sleep(for: .milliseconds(500))
  XCTAssertTrue(a28.isHittable)
  capture("up-arrow-loaded-turn-28", app)
  // Scrolling down immediately flips the button back to a down arrow.
  dragTowardEnd(app)
  XCTAssertTrue(jump.waitForExistence(timeout: 3))
  XCTAssertEqual(jump.label, "Jump to latest reply", "scrolling down flips the up arrow back to Jump to latest reply")
 }
 @MainActor func capture(_ name: String, _ app: XCUIApplication) {
  let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
 }
}
