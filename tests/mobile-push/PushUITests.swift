import XCTest
/// The fixture server's port: each run has its own (start_test_server, scripts/lib/test-hygiene.sh,
/// through TEST_RUNNER_CHATTERBOX_TEST_PORT); 19646 when run by hand against a server on it.
let fixturePort = ProcessInfo.processInfo.environment["CHATTERBOX_TEST_PORT"] ?? "19646"
final class PushUITests: XCTestCase {
 @MainActor func testPushChatNavigationAndSettings() throws {
  let app=XCUIApplication()
  app.launchEnvironment=["CHATTERBOX_TEST_HOST":"127.0.0.1","CHATTERBOX_TEST_CODE":"123456","CHATTERBOX_TEST_PORT":fixturePort,"CHATTERBOX_TEST_PUSH_CHAT":"33333333-3333-3333-3333-333333333333"]
  app.launch()
  XCTAssertTrue(app.staticTexts.containing(NSPredicate(format:"label CONTAINS %@","I reviewed the layout")).firstMatch.waitForExistence(timeout:20))
  capture("push-opens-target-chat",app)
  // Back to the list: the back button is named after the tab now, not the Mac.
  // On the Duo it's beside the page, not in the bar.
  func goBack() {
   let beside=app.buttons["BackButton"].firstMatch
   let back=beside.exists ? beside : app.navigationBars.buttons.element(boundBy:0)
   if back.exists { back.tap() }
  }
  goBack()
  // Notifications live in Settings, from the ⋯ menu.
  XCTAssertTrue(app.buttons["Connection"].waitForExistence(timeout:5));app.buttons["Connection"].tap()
  XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout:5));app.buttons["Settings"].tap()
  let settings=app.buttons["Notifications"]
  XCTAssertTrue(settings.waitForExistence(timeout:5));settings.tap()
  XCTAssertTrue(app.switches["Notifications"].waitForExistence(timeout:5))
  XCTAssertTrue(app.buttons["Reconnect Notifications"].exists)
  capture("mobile-notification-settings",app)
  // Notifications is pushed inside Settings: back to Settings, whose Done closes it.
  goBack()
  XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout:5));app.buttons["Done"].tap()
  XCTAssertTrue(app.buttons["chat-33333333-3333-3333-3333-333333333333"].exists)
 }
 @MainActor func capture(_ name:String,_ app:XCUIApplication) {
  let a=XCTAttachment(screenshot:app.screenshot());a.name=name;a.lifetime = .keepAlways;add(a)
 }
}
