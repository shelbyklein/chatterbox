import XCTest
/// The fixture server's port: each run has its own (start_test_server, scripts/lib/test-hygiene.sh,
/// through TEST_RUNNER_CHATTERBOX_TEST_PORT); 19647 when run by hand against a server on it.
let fixturePort = ProcessInfo.processInfo.environment["CHATTERBOX_TEST_PORT"] ?? "19647"
final class PDFTests: XCTestCase {
 // Reinstalling the test host leaves its prior exports in the simulator's Files app.
 // On Duo, SpringBoard owns the duplicate-name prompt.
 @MainActor private func finishExport(_ app:XCUIApplication) {
  let saveButton = app.buttons["Save"].firstMatch
  let systemAlert=XCUIApplication(bundleIdentifier:"com.apple.springboard").alerts["Replace Existing Item"]
  if systemAlert.waitForExistence(timeout:3) {
   if systemAlert.buttons["Keep Both"].exists { systemAlert.buttons["Keep Both"].tap() }
   else { systemAlert.buttons["Replace"].tap() }
  } else if app.alerts.buttons["Replace"].firstMatch.exists {
   app.alerts.buttons["Replace"].firstMatch.tap()
  } else if saveButton.exists && saveButton.isHittable {
   // On iOS 27.2 the Files sheet's Save button can still be mid-presentation on the first tap.
   saveButton.tap()
   if systemAlert.waitForExistence(timeout:2) {
    if systemAlert.buttons["Keep Both"].exists { systemAlert.buttons["Keep Both"].tap() }
    else { systemAlert.buttons["Replace"].tap() }
   } else if app.alerts.buttons["Replace"].firstMatch.exists {
    app.alerts.buttons["Replace"].firstMatch.tap()
   }
  }
  XCTAssertTrue(saveButton.waitForNonExistence(timeout:8), "the Files picker closes")
 }

 @MainActor func testFileLinks() async throws {
  _ = try await URLSession.shared.data(from: URL(string:"http://127.0.0.1:\(fixturePort)/test/mode/links")!)
  let app = XCUIApplication()
  app.launchArguments = ["-mobileChatListPage","chats"]
  app.launchEnvironment = ["CHATTERBOX_TEST_HOST":"127.0.0.1","CHATTERBOX_TEST_CODE":"123456","CHATTERBOX_TEST_PORT":fixturePort]
  app.launch()
  let chat=app.buttons["chat-11111111-1111-1111-1111-111111111111"]
  XCTAssertTrue(chat.waitForExistence(timeout:15));chat.tap()
  let save=app.buttons["linked-file-save"], share=app.buttons["linked-file-share"]
  func open(_ title:String) {
   let link=app.links[title]
   XCTAssertTrue(link.waitForExistence(timeout:8), title)
   link.tap()
  }
  func close() {
   let done=app.navigationBars.buttons["Done"].firstMatch
   XCTAssertTrue(done.waitForExistence(timeout:4))
   done.tap()
   XCTAssertTrue(done.waitForNonExistence(timeout:4))
  }
  open("Compare all six sizes")
  let page=app.webViews.firstMatch
  XCTAssertTrue(page.buttons["Compare sizes"].waitForExistence(timeout:10))
  page.buttons["Compare sizes"].tap()
  XCTAssertTrue(page.buttons["Selected 48 pixels"].waitForExistence(timeout:4))
  XCTAssertTrue(save.isHittable && share.isHittable)
  capture("linked-html",app)
  close()
  open("48x48 sprite sheet")
  XCTAssertTrue(save.waitForExistence(timeout:8) && share.isHittable)
  try await Task.sleep(for:.seconds(2.5))
  capture("linked-image",app)
  close()
  open("Download all assets")
  XCTAssertTrue(save.waitForExistence(timeout:8) && share.isHittable)
  XCTAssertTrue(app.staticTexts["art assets.zip"].firstMatch.exists)
  capture("linked-zip",app)
  save.tap()
  XCTAssertTrue(app.buttons["Save"].waitForExistence(timeout:15))
  try await Task.sleep(for:.seconds(1))
  capture("linked-save",app)
  app.buttons["Save"].tap()
  finishExport(app)
  try await Task.sleep(for:.milliseconds(500))
  func shareSheetVisible() -> Bool {
   app.buttons["Copy"].firstMatch.isHittable || app.otherElements["ActivityListView"].exists || app.buttons["Close"].firstMatch.isHittable
  }
  share.tap()
  let shareDeadline = Date().addingTimeInterval(4)
  while Date() < shareDeadline && !shareSheetVisible() {
   try await Task.sleep(for:.milliseconds(250))
  }
  if !shareSheetVisible(), share.isHittable {
   share.tap()
   let retryDeadline = Date().addingTimeInterval(5)
   while Date() < retryDeadline && !shareSheetVisible() {
    try await Task.sleep(for:.milliseconds(250))
   }
  }
  XCTAssertTrue(shareSheetVisible())
  capture("linked-share",app)
  app.terminate()
  app.launch()
  if chat.waitForExistence(timeout:4) { chat.tap() }
  open("Removed file")
  XCTAssertTrue(app.buttons["Try Again"].waitForExistence(timeout:7))
  XCTAssertFalse(save.exists)
  close()
 }
 /// A PDF and a zip saved in the Files app can be picked, sent, and opened from the message.
 @MainActor func testAnyFileTypeCanBeSent() async throws {
  _ = try await URLSession.shared.data(from: URL(string:"http://127.0.0.1:\(fixturePort)/test/mode/files")!)
  let app = XCUIApplication()
  app.launchArguments = ["-mobileChatListPage","chats"]
  app.launchEnvironment = ["CHATTERBOX_TEST_HOST":"127.0.0.1","CHATTERBOX_TEST_CODE":"123456","CHATTERBOX_TEST_PORT":fixturePort]
  app.launch()
  let chat=app.buttons["chat-11111111-1111-1111-1111-111111111111"]
  XCTAssertTrue(chat.waitForExistence(timeout:15));chat.tap()
  // Put both in the phone's Files.
  for name in ["Send assets.zip","Send proof.pdf"] {
   let link=app.links[name]
   XCTAssertTrue(link.waitForExistence(timeout:8),name);link.tap()
   let save=app.buttons["Save to Files"].firstMatch
   XCTAssertTrue(save.waitForExistence(timeout:10));save.tap()
   XCTAssertTrue(app.buttons["Save"].waitForExistence(timeout:15))
   try await Task.sleep(for:.seconds(1))
   app.buttons["Save"].tap()
   finishExport(app)
   let done=app.navigationBars.buttons["Done"].firstMatch
   XCTAssertTrue(done.waitForExistence(timeout:4));done.tap()
   XCTAssertTrue(done.waitForNonExistence(timeout:4))
  }
  // Tick both, then Open: a type the picker doesn't allow is greyed out and can't be ticked.
  app.buttons["Add a photo, video, file, or sketch"].tap()
  XCTAssertTrue(app.buttons["Files"].waitForExistence(timeout:4));app.buttons["Files"].tap()
  func cell(_ name:String) -> XCUIElement { app.cells.containing(NSPredicate(format:"label CONTAINS %@",name)).firstMatch }
  if !cell("Send assets").waitForExistence(timeout:8) {
   // The picker opened somewhere else: go to the phone's own files.
   if app.buttons["Browse"].firstMatch.exists { app.buttons["Browse"].firstMatch.tap() }
   let local=app.cells.containing(NSPredicate(format:"label CONTAINS 'On My iPhone'")).firstMatch
   if local.waitForExistence(timeout:4) { local.tap() }
  }
  for name in ["Send assets","Send proof"] {
   XCTAssertTrue(cell(name).waitForExistence(timeout:8),name)
   try await Task.sleep(for:.milliseconds(700))
   cell(name).tap()
  }
  capture("files-picker",app)
  let open=app.buttons["Open"].firstMatch
  XCTAssertTrue(open.waitForExistence(timeout:4) && open.isEnabled,"both can be chosen");open.tap()
  for name in ["Send assets","Send proof"] {
   XCTAssertTrue(app.buttons.matching(NSPredicate(format:"label BEGINSWITH %@","Remove "+name)).firstMatch.waitForExistence(timeout:8),"\(name) waits in the message box")
  }
  capture("files-waiting",app)
  app.buttons["Send"].firstMatch.tap()
  let zip=app.buttons.matching(NSPredicate(format:"label BEGINSWITH 'Open file: Send assets'")).firstMatch
  XCTAssertTrue(zip.waitForExistence(timeout:10),"the zip shows under the message")
  XCTAssertTrue(app.buttons.matching(NSPredicate(format:"label BEGINSWITH 'Review PDF: Send proof'")).firstMatch.exists)
  capture("files-sent",app)
  let (data,_) = try await URLSession.shared.data(from: URL(string:"http://127.0.0.1:\(fixturePort)/test/received")!)
  let got=try JSONSerialization.jsonObject(with:data) as! [[Any]]
  XCTAssertEqual(Set(got.map { $0[2] as! String }),["PK\u{3}\u{4}","%PDF"],"the Mac got the files' own bytes")
  zip.tap()
  XCTAssertTrue(app.buttons["linked-file-save"].waitForExistence(timeout:8),"a sent file opens")
  capture("files-opened",app)
 }

 @MainActor func testReviewExportAndOfflineReopen() async throws {
  _ = try await URLSession.shared.data(from: URL(string:"http://127.0.0.1:\(fixturePort)/test/mode/normal")!)
  let app = XCUIApplication()
  // A fresh install opens on the Desk; this session is a plain chat, on Chats.
  app.launchArguments = ["-mobileChatListPage", "chats"]
  app.launchEnvironment = ["CHATTERBOX_TEST_HOST":"127.0.0.1", "CHATTERBOX_TEST_CODE":"123456", "CHATTERBOX_TEST_PORT":fixturePort]
  app.launch()
  let chat = app.buttons["chat-11111111-1111-1111-1111-111111111111"]
  XCTAssertTrue(chat.waitForExistence(timeout:15));chat.tap()
  let tile = app.buttons["Review PDF: Review proof.pdf"]
  XCTAssertTrue(tile.waitForExistence(timeout:10));app.links["Review PDF"].tap()
  XCTAssertTrue(app.staticTexts["1 of 3"].waitForExistence(timeout:10));try await Task.sleep(for:.seconds(3));capture("pdf-review",app)
  // The Duo may replace the accessibility node for Done while zooming the PDF.
  let closePDF = app.navigationBars.buttons["Done"].firstMatch
  XCTAssertTrue(closePDF.waitForExistence(timeout:4))
  let doneFrame=closePDF.frame
  func dismissPDF() {
   // Pinching can collapse the navigation bar. Restore it before tapping Done.
   if !closePDF.exists {
    app.coordinate(withNormalizedOffset:.zero).withOffset(CGVector(dx:doneFrame.midX,dy:doneFrame.midY)).tap()
   }
   if closePDF.waitForExistence(timeout:3) { closePDF.tap() }
   XCTAssertTrue(app.buttons["Refresh PDF"].waitForNonExistence(timeout:5))
  }
  app.swipeUp()
  XCTAssertTrue(app.staticTexts["2 of 3"].waitForExistence(timeout:5))
  app.pinch(withScale:1.3,velocity:1)
  dismissPDF()
  XCTAssertTrue(tile.waitForExistence(timeout:5));tile.tap()
  XCTAssertTrue(app.staticTexts["1 of 3"].waitForExistence(timeout:5))
  app.buttons["Save to Files"].tap()
  XCTAssertTrue(app.buttons["Save"].waitForExistence(timeout:15));try await Task.sleep(for:.seconds(1));capture("pdf-export",app);app.buttons["Save"].tap()
  finishExport(app)
  XCTAssertTrue(app.buttons["Refresh PDF"].waitForExistence(timeout:5))
  XCTAssertTrue(app.buttons["Share"].exists)
  app.buttons["Share"].tap()
  XCTAssertTrue(app.buttons["Copy"].waitForExistence(timeout:5));capture("pdf-share",app)
  if app.buttons["Close"].exists { app.buttons["Close"].tap() } else { app.swipeDown() }
  app.buttons["Refresh PDF"].tap()
  XCTAssertTrue(app.staticTexts["1 of 3"].waitForExistence(timeout:5))
  try await Task.sleep(for:.seconds(1))
  XCTAssertFalse(app.staticTexts.containing(NSPredicate(format:"label CONTAINS %@", "saved copy")).firstMatch.exists)
  _ = try await URLSession.shared.data(from: URL(string:"http://127.0.0.1:\(fixturePort)/test/mode/slow")!)
  app.buttons["Refresh PDF"].tap()
  XCTAssertTrue(app.buttons["Cancel Download"].waitForExistence(timeout:5));capture("pdf-download",app)
  app.buttons["Cancel Download"].tap()
  XCTAssertTrue(app.staticTexts["Download cancelled. Showing the saved copy."].waitForExistence(timeout:5))
  _ = try await URLSession.shared.data(from: URL(string:"http://127.0.0.1:\(fixturePort)/test/mode/bad")!)
  app.buttons["Try Again"].tap()
  XCTAssertTrue(app.staticTexts.containing(NSPredicate(format:"label CONTAINS %@", "readable PDF")).firstMatch.waitForExistence(timeout:5))
  XCTAssertTrue(app.staticTexts["1 of 3"].exists)
  _ = try await URLSession.shared.data(from: URL(string:"http://127.0.0.1:\(fixturePort)/test/mode/normal")!)
  app.buttons["Try Again"].tap()
  try await Task.sleep(for:.seconds(2))
  XCTAssertFalse(app.buttons["Try Again"].exists)
  dismissPDF()
  // Saved PDFs left the ⋯ menu (Shelby, 2026-11-09), so the offline reopen from that list is gone.
 }
 @MainActor func capture(_ name:String,_ app:XCUIApplication){let a=XCTAttachment(screenshot:app.screenshot());a.name=name;a.lifetime = .keepAlways;add(a)}
}
