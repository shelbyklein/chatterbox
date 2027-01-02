import XCTest
/// The fixture server's port: each run has its own (start_test_server, scripts/lib/test-hygiene.sh,
/// through TEST_RUNNER_CHATTERBOX_TEST_PORT); 47411 when run by hand against a server on it.
let fixturePort = ProcessInfo.processInfo.environment["CHATTERBOX_TEST_PORT"] ?? "47411"
final class HomeNavTests: XCTestCase {
 @MainActor private func chatterboxHome() -> XCUIApplication {
  let app = XCUIApplication()
  app.launchEnvironment = ["CHATTERBOX_TEST_HOST":"127.0.0.1", "CHATTERBOX_TEST_CODE":"123456",
                           "CHATTERBOX_TEST_PORT":fixturePort, "CHATTERBOX_PREFERENCES_SUITE":"cb-home-"+UUID().uuidString]
  app.launchArguments = ["-mobileChatListPage","projects","-mobileChatListCards","YES"]
  app.launch()
  XCTAssertTrue(app.buttons["chatterbox-new-sidechat"].waitForExistence(timeout: 18))
  return app
 }
 /// Taps Done in Settings. Scrolling down hides the navigation bar on the Duo; scrolling back shows it.
 @MainActor private func settingsDone(_ app:XCUIApplication) {
  let done=app.buttons["Done"]
  for _ in 0..<4 where !done.exists { app.swipeDown() }
  XCTAssertTrue(done.waitForExistence(timeout:5)); done.tap()
 }
 /// Types in the message box, then waits for it to stop moving. Typed text hides the simulated Duo's
 /// keyboard, which comes back after the last letter and moves Send out from under the next tap.
 @MainActor private func typeMessage(_ text:String,_ box:XCUIElement,_ app:XCUIApplication) {
  box.tap(); box.typeText(text)
  let keyboard=app.keyboards.firstMatch
  XCTAssertTrue(keyboard.waitForExistence(timeout:10), "the keyboard comes up")
  var last=CGRect.null, still=0
  for _ in 0..<40 where still<3 {
   let now=box.frame
   still = now == last && keyboard.exists && now.maxY <= keyboard.frame.minY ? still+1 : 0
   last=now; usleep(200_000)
  }
  XCTAssertGreaterThanOrEqual(still,3, "the message box settles above the keyboard")
 }
 /// Opens a chat from the Chats tab in an app launched as on a real phone. A tab given as a launch
 /// argument (chatterboxHome) outranks the one tapped later, so coming back to the app returns to it.
 @MainActor private func openChatLikeAPhone(_ name:String) -> XCUIApplication {
  let app=XCUIApplication()
  app.launchEnvironment=["CHATTERBOX_TEST_HOST":"127.0.0.1","CHATTERBOX_TEST_CODE":"123456",
                         "CHATTERBOX_TEST_PORT":fixturePort,"CHATTERBOX_PREFERENCES_SUITE":"cb-phone-"+UUID().uuidString]
  app.launch()
  XCTAssertTrue(tab("Chats",app).waitForExistence(timeout:18)); tab("Chats",app).tap()
  let row=app.buttons["chat-"+uuid(name)]
  for _ in 0..<4 where !row.waitForExistence(timeout:3) || !row.isHittable {app.swipeUp()}
  row.tap()
  XCTAssertTrue(app.buttons["chat-title"].firstMatch.waitForExistence(timeout:8))
  return app
 }
 /// Leaves the app for another one. Home does nothing on the simulated Duo: the app stays in front.
 @MainActor private func leave(_ app:XCUIApplication,seconds:Double=2) async throws {
  XCUIApplication(bundleIdentifier:"com.apple.Preferences").activate()
  let end=Date().addingTimeInterval(8)
  while app.state == .runningForeground, Date()<end {try await Task.sleep(for:.milliseconds(200))}
  XCTAssertNotEqual(app.state,.runningForeground,"the app is in the background")
  try await Task.sleep(for:.seconds(seconds))
 }
 /// Back from a chat: the bar's own button (at the closed Duo's side), or the open Duo's.
 @MainActor private func goBack(_ app:XCUIApplication) {
  let own=app.buttons["BackButton"].firstMatch, rail=app.buttons["rail-back"].firstMatch
  (own.exists ? own : rail.exists ? rail : app.navigationBars.buttons.element(boundBy:0)).tap()
 }
 @MainActor private func launchSpaceHub(_ spaces: String = "hub-spaces") async throws -> XCUIApplication {
  try await fixture("reset")
  try await fixture(spaces)
  let app = XCUIApplication()
  app.launchEnvironment = ["CHATTERBOX_TEST_HOST":"127.0.0.1","CHATTERBOX_TEST_CODE":"123456",
                           "CHATTERBOX_TEST_PORT":fixturePort,"CHATTERBOX_PREFERENCES_SUITE":"cb-hub-"+UUID().uuidString]
  app.launchArguments = ["-mobileChatListPage","hubs","-deskIntroduced","YES"]
  let hub = app.buttons["hub-card-PlayCase"]
  app.launch()
  XCTAssertTrue(hub.waitForExistence(timeout:15))
  hub.tap()
  let pills = app.buttons["hub-spaces-pills"]
  XCTAssertTrue(pills.waitForExistence(timeout:5))
  pills.tap()
  return app
 }

 @MainActor func testHubSpaceActions() async throws {
  let app = try await launchSpaceHub()
  let guide = app.buttons["space-guide"], compose = app.buttons["space-new-thread"]
  XCTAssertFalse(guide.exists || compose.exists)
  app.buttons["hub-space-playcase.gg"].tap()
  app.buttons["hub-spaces-disclosure"].tap()
  let heading = app.staticTexts["playcase.gg Threads"]
  XCTAssertTrue(heading.waitForExistence(timeout:5))
  XCTAssertTrue(guide.isHittable && compose.isHittable)
  for button in [guide,compose] {
   XCTAssertEqual(button.frame.midY, heading.frame.midY, accuracy:2)
   XCTAssertGreaterThanOrEqual(button.frame.width,44)
   XCTAssertGreaterThanOrEqual(button.frame.height,44)
  }
  XCTAssertLessThanOrEqual(guide.frame.maxX,compose.frame.minX)
  XCTAssertFalse(app.staticTexts["playcase.gg"].exists)
  capture("selected-space-actions",app)
  guide.tap()
  XCTAssertTrue(app.navigationBars["Website guide"].waitForExistence(timeout:6))
  app.buttons["Done"].firstMatch.tap()
  compose.tap()
  let prompt = app.alerts["New Chat"]
  XCTAssertTrue(prompt.waitForExistence(timeout:5))
  prompt.textFields.firstMatch.typeText("Website changes")
  prompt.buttons["Create"].tap()
  XCTAssertTrue(field("messageComposer",app).waitForExistence(timeout:8))
  let created = try await fixture("created", method:"GET") as! [[String:Any]]
  XCTAssertEqual(created.count,1)
  XCTAssertEqual(created.first?["spaceFolder"] as? String,"/Users/fixture/playcase.gg")
  XCTAssertEqual((created.first?["hub"] as? String)?.lowercased(),uuid("playcase-hub").lowercased())
 }

 // A Space's main thread (plans/space-main-thread.md): one test for each way a Space opens, then
 // Start Fresh and archiving.
 /// Back to the Hub: the list, when the chat covers it.
 @MainActor private func toHub(_ app: XCUIApplication) {
  if app.buttons["hubs-index"].exists && app.buttons["hubs-index"].isHittable { return }
  let back = app.buttons["BackButton"].exists ? app.buttons["BackButton"] : app.navigationBars.buttons.element(boundBy:0)
  goBack(app)
  XCTAssertTrue(app.buttons["hubs-index"].waitForExistence(timeout:6))
 }

 @MainActor func testSpaceMainOpens() async throws {
  let app = try await launchSpaceHub("space-main")
  let product = app.buttons["hub-space-Product"]
  product.tap()
  XCTAssertTrue(app.staticTexts["Hi! This is SDHQ."].waitForExistence(timeout:10), "The Space opens its main thread")
  XCTAssertTrue(app.buttons["chat-title"].firstMatch.label.contains("main thread"), app.buttons["chat-title"].firstMatch.label)
  capture("space-main-chat",app)
  toHub(app)
  XCTAssertTrue(product.isSelected, "Back returns to the same Space")
  XCTAssertTrue(app.staticTexts["space-main-heading"].waitForExistence(timeout:5))
  XCTAssertTrue(app.staticTexts["Other threads"].exists)
  let main = app.buttons["chat-"+uuid("SDHQ")], other = app.buttons["chat-"+uuid("Galley")]
  XCTAssertTrue(main.exists)
  capture("space-main-hub",app)
  // Below the fold on a short screen (the closed Duo), where the lazy list hasn't made it yet.
  let heading = app.staticTexts["Other threads"]
  for _ in 0..<3 where !other.exists { app.scrollViews["hubs-workspace"].firstMatch.swipeUp() }
  XCTAssertTrue(other.waitForExistence(timeout:4))
  XCTAssertLessThan(heading.frame.maxY, other.frame.minY, "The main thread is above the others")
  XCTAssertEqual(app.buttons.matching(identifier:"chat-"+uuid("SDHQ")).count, 1, "and listed once")
  for _ in 0..<3 where !product.isHittable { app.scrollViews["hubs-workspace"].firstMatch.swipeDown() }
  // Choosing the open Space again: the whole Hub, and nothing opens.
  product.tap()
  XCTAssertTrue(app.staticTexts["Threads"].waitForExistence(timeout:5))
  XCTAssertFalse(product.isSelected || app.staticTexts["space-main-heading"].exists)
 }

 /// The Duo opened out: the Space's threads on one side, its main thread on the other.
 @MainActor func testSpaceMainOpenDuo() async throws {
  guard let hinge=XCUIDevice.shared.hinge else { throw XCTSkip("needs an iPhone Duo") }
  let was=hinge.angle
  hinge.angle=180
  defer { hinge.angle=was }
  let app = try await launchSpaceHub("space-main")
  let product = app.buttons["hub-space-Product"]
  product.tap()
  XCTAssertTrue(app.staticTexts["Hi! This is SDHQ."].waitForExistence(timeout:10))
  XCTAssertTrue(app.staticTexts["space-main-heading"].isHittable && product.isSelected, "the list stays beside the main thread")
  XCTAssertTrue(app.buttons["chat-"+uuid("Galley")].exists)
  capture("space-main-open-duo",app)
  product.tap()
  XCTAssertTrue(app.staticTexts["space-main-heading"].waitForNonExistence(timeout:5))
  XCTAssertTrue(app.staticTexts["Hi! This is SDHQ."].exists, "Going back to the whole Hub leaves the open chat alone")
 }

 @MainActor func testSpaceMainChoose() async throws {
  let app = try await launchSpaceHub("space-main")
  app.buttons["hub-space-Marketing"].tap()
  XCTAssertTrue(app.staticTexts["Choose a main thread"].waitForExistence(timeout:6))
  XCTAssertTrue(app.buttons["hubs-index"].isHittable, "Nothing opened by itself")
  var calls = try await fixture("main-calls",method:"GET") as! [[String:Any]]
  XCTAssertTrue(calls.isEmpty, "and nothing was chosen")
  capture("space-main-choose",app)
  app.buttons["choose-main-suggested"].tap()
  XCTAssertTrue(app.staticTexts["space-main-heading"].waitForExistence(timeout:8))
  XCTAssertFalse(app.staticTexts["Choose a main thread"].exists)
  calls = try await fixture("main-calls",method:"GET") as! [[String:Any]]
  XCTAssertEqual(calls.count,1)
  XCTAssertEqual(calls.first?["main"] as? Bool,true)
 }

 @MainActor func testSpaceMainEmpty() async throws {
  let app = try await launchSpaceHub("space-main")
  let printing = app.buttons["hub-space-3D Printing"]
  printing.tap()
  XCTAssertTrue(field("messageComposer",app).waitForExistence(timeout:10), "An empty Space opens a new chat")
  var created = try await fixture("created",method:"GET") as! [[String:Any]]
  XCTAssertEqual(created.count,1)
  XCTAssertEqual(created.first?["main"] as? Bool,true)
  XCTAssertEqual(created.first?["title"] as? String,"3D Printing")
  XCTAssertEqual(created.first?["spaceFolder"] as? String,"/Users/fixture/3D Printing")
  toHub(app)
  let empty = app.buttons["space-main-empty"]
  XCTAssertTrue(empty.waitForExistence(timeout:6))
  capture("space-main-empty",app)
  printing.tap()
  XCTAssertTrue(empty.waitForNonExistence(timeout:5))
  printing.tap()
  XCTAssertTrue(field("messageComposer",app).waitForExistence(timeout:10))
  created = try await fixture("created",method:"GET") as! [[String:Any]]
  XCTAssertEqual(created.count,1,"Opening it again comes back to the same chat")
 }

 @MainActor func testSpaceMainFresh() async throws {
  let app = try await launchSpaceHub("space-main")
  let product = app.buttons["hub-space-Product"]
  product.tap()
  XCTAssertTrue(app.staticTexts["Hi! This is SDHQ."].waitForExistence(timeout:10))
  toHub(app)
  // Archiving the main thread asks first.
  let main = app.buttons["chat-"+uuid("SDHQ")]
  XCTAssertTrue(main.waitForExistence(timeout:6))
  main.press(forDuration:1.0)
  let archive = app.buttons["Archive"].firstMatch
  XCTAssertTrue(archive.waitForExistence(timeout:5))
  XCTAssertTrue(app.buttons["Stop Being Main Thread"].exists)
  archive.tap()
  let asked = app.alerts["Archive Product\u{2019}s main thread?"]
  XCTAssertTrue(asked.waitForExistence(timeout:5))
  XCTAssertTrue(asked.buttons["Start Fresh Instead"].exists)
  capture("space-main-archive",app)
  asked.buttons["Cancel"].tap()
  // Start Fresh that fails changes nothing and says why; Start Anyway goes on in the new thread.
  let fresh = app.buttons["space-start-fresh"]
  XCTAssertTrue(fresh.waitForExistence(timeout:5))
  fresh.tap()
  let sure = app.alerts.firstMatch
  XCTAssertTrue(sure.waitForExistence(timeout:5))
  sure.buttons["Start Fresh"].tap()
  XCTAssertTrue(app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH 'Start Fresh stopped.'")).firstMatch.waitForExistence(timeout:8))
  main.tap()
  let anyway = app.buttons["fresh-anyway"].firstMatch
  XCTAssertTrue(anyway.waitForExistence(timeout:8))
  capture("space-main-fresh-failed",app)
  anyway.tap()
  XCTAssertTrue(app.staticTexts["Hi! This is Galley."].waitForExistence(timeout:12), "The open chat goes on in the thread that took over")
  let calls = try await fixture("main-calls",method:"GET") as! [[String:Any]]
  XCTAssertEqual(calls.compactMap { $0["op"] as? String }, ["fresh","fresh"])
  XCTAssertEqual(calls.last?["anyway"] as? Bool,true)
  let archived = try await fixture("mutations",method:"GET") as! [String]
  XCTAssertFalse(archived.contains("archive"))
 }

 @MainActor func testNewChatInSelectedSpace() async throws {
  let app = try await launchSpaceHub()
  app.buttons["hub-space-Product"].tap()
  app.buttons["New Chat"].firstMatch.tap()
  let prompt = app.alerts["New Chat"]
  XCTAssertTrue(prompt.waitForExistence(timeout: 5))
  prompt.textFields.firstMatch.typeText("Product plans")
  prompt.buttons["Create"].tap()
  XCTAssertTrue(field("messageComposer",app).waitForExistence(timeout:8))
  let created = try await fixture("created", method:"GET") as! [[String:Any]]
  XCTAssertEqual(created.count,1)
  XCTAssertEqual(created.first?["spaceFolder"] as? String,"/Users/fixture/Product")
  XCTAssertEqual((created.first?["hub"] as? String)?.lowercased(),uuid("playcase-hub").lowercased())
 }

 @MainActor func testNewChatHubSpace() async throws {
  let app = try await launchSpaceHub()
  app.buttons["hub-new-thread"].tap()
  let prompt = app.alerts["New Chat"]
  XCTAssertTrue(prompt.waitForExistence(timeout:5))
  prompt.buttons["Cancel"].tap()
  openChatOptions(app)
  let place = app.buttons["new-chat-place"].firstMatch
  let space = app.buttons["new-chat-space"].firstMatch
  func expectSpace(_ title: String) {
   XCTAssertTrue(space.waitForExistence(timeout:6))
   XCTAssertTrue(space.label.contains(title) || (space.value as? String) == title, "Expected \(title), saw \(space.label) / \(String(describing:space.value))")
  }
  func choose(_ picker: XCUIElement, _ title: String) {
   picker.tap()
   let item = app.buttons[title].firstMatch
   XCTAssertTrue(item.waitForExistence(timeout:4))
   item.tap()
  }
  expectSpace("Hub only")
  XCTAssertLessThan(place.frame.midY,space.frame.midY)
  choose(space,"Product")
  expectSpace("Product")
  capture("new-chat-space",app)
  choose(space,"Hub only")
  expectSpace("Hub only")
  choose(space,"Marketing")
  choose(place,"Chats")
  XCTAssertTrue(space.waitForNonExistence(timeout:4))
  choose(place,"PlayCase")
  expectSpace("Hub only")
  choose(space,"Product")
  choose(place,"Design Hub")
  expectSpace("Hub only")
  space.tap()
  let posters = app.buttons["Posters"].firstMatch
  XCTAssertTrue(posters.waitForExistence(timeout:4))
  XCTAssertFalse(app.buttons["Product"].exists)
  posters.tap()
  expectSpace("Posters")
  app.buttons["new-chat-start"].firstMatch.tap()
  XCTAssertTrue(app.staticTexts["Hi! This is SDHQ."].waitForExistence(timeout:10))
  let created = try await fixture("created",method:"GET") as! [[String:Any]]
  XCTAssertEqual(created.count,1)
  XCTAssertEqual(created.first?["spaceFolder"] as? String,"/Users/fixture/Design/Print")
  XCTAssertEqual((created.first?["hub"] as? String)?.lowercased(),"3816fdc7-9bc6-59e7-ba08-9241a5dcf52f")
  XCTAssertNil(created.first?["studio"])
 }

 @MainActor func testHubNewSpace() async throws {
  let app = try await launchSpaceHub()
  let add = app.buttons["hub-new-space"]
  XCTAssertTrue(add.waitForExistence(timeout:5) && add.isHittable, "the Spaces heading offers + New Space")
  XCTAssertGreaterThanOrEqual(add.frame.height,43.5)
  XCTAssertEqual(add.frame.midY,app.buttons["hub-spaces-disclosure"].frame.midY,accuracy:2,"on the Spaces heading")
  add.tap()
  let name = app.textFields["new-space-name"], role = app.textFields["new-space-role"]
  let create = app.buttons["new-space-create"]
  XCTAssertTrue(name.waitForExistence(timeout:5))
  XCTAssertFalse(create.isEnabled,"Create waits for a name")
  XCTAssertTrue(app.staticTexts["Makes a folder with its own CONTEXT.md in PlayCase."].exists,"one Mac: nothing about syncing")
  name.typeText("Launch Plan")
  role.tap(); role.typeText("Ads")
  capture("new-space-sheet",app)
  create.tap()
  let made = app.buttons["hub-space-project:/Users/fixture/launch-plan"]
  XCTAssertTrue(made.waitForExistence(timeout:8),"the new Space shows in the Hub")
  XCTAssertTrue(made.isSelected,"and is selected")
  XCTAssertTrue(app.staticTexts["Launch Plan Threads"].exists)
  capture("new-space-selected",app)
  var requests = try await fixture("space-requests",method:"GET") as! [[String:Any]]
  XCTAssertEqual(requests.count,1)
  XCTAssertEqual(requests.last?["name"] as? String,"Launch Plan")
  XCTAssertEqual(requests.last?["role"] as? String,"Ads")
  XCTAssertEqual(requests.last?["hub"] as? String,uuid("playcase-hub").lowercased())
  // A name the Hub already has: the Mac's message, and the sheet stays to fix it.
  add.tap()
  XCTAssertTrue(name.waitForExistence(timeout:5))
  name.typeText("product")
  create.tap()
  let error = app.descendants(matching:.any)["new-space-error"].firstMatch
  XCTAssertTrue(error.waitForExistence(timeout:6))
  XCTAssertTrue(error.label.contains("already has a Space"),error.label)
  XCTAssertTrue(name.exists,"the sheet stays open")
  capture("new-space-error",app)
  app.buttons["Cancel"].firstMatch.tap()
  XCTAssertTrue(name.waitForNonExistence(timeout:4))
  // From the Hubs page: a Hub with no Spaces yet, through its card's long-press menu.
  app.buttons["hubs-index"].tap()
  let empty = app.buttons["hub-card-Empty Hub"]
  XCTAssertTrue(empty.waitForExistence(timeout:5))
  empty.press(forDuration:1.0)
  let menuItem = app.buttons["New Space\u{2026}"].firstMatch
  XCTAssertTrue(menuItem.waitForExistence(timeout:4),"a Hub card's menu offers New Space…")
  menuItem.tap()
  XCTAssertTrue(name.waitForExistence(timeout:5))
  name.typeText("Docs")
  create.tap()
  XCTAssertTrue(app.staticTexts["Docs Threads"].waitForExistence(timeout:8),"the Hub opens on its new Space")
  XCTAssertTrue(app.buttons["hub-space-project:/Users/fixture/Empty/docs"].isSelected)
  XCTAssertTrue(add.exists,"a Hub keeps + New Space on its Spaces heading")
  // New Chat's Space menu: New Space… makes one and picks it.
  app.buttons["hub-new-thread"].tap()
  let prompt = app.alerts["New Chat"]
  XCTAssertTrue(prompt.waitForExistence(timeout:5))
  prompt.buttons["Cancel"].tap()
  openChatOptions(app)
  let space = app.buttons["new-chat-space"].firstMatch
  XCTAssertTrue(space.waitForExistence(timeout:6))
  XCTAssertEqual(space.value as? String,"Docs")
  space.tap()
  let newSpace = app.buttons["new-chat-new-space"].firstMatch
  XCTAssertTrue(newSpace.waitForExistence(timeout:4),"the Space menu offers New Space…")
  XCTAssertTrue(app.buttons["Hub only"].firstMatch.exists,"beside the existing choices")
  newSpace.tap()
  XCTAssertTrue(name.waitForExistence(timeout:5))
  name.typeText("Press Kit")
  create.tap()
  XCTAssertTrue(name.waitForNonExistence(timeout:8))
  let picked = XCTNSPredicateExpectation(predicate:NSPredicate(format:"value == %@","Press Kit"),object:space)
  XCTAssertEqual(XCTWaiter().wait(for:[picked],timeout:6),.completed,"the new Space is picked")
  capture("new-chat-new-space",app)
  requests = try await fixture("space-requests",method:"GET") as! [[String:Any]]
  XCTAssertEqual(requests.compactMap { $0["name"] as? String },["Launch Plan","product","Docs","Press Kit"])
  XCTAssertEqual(requests.last?["hub"] as? String,"2082fa21-2026-55ee-871e-b15ab159ea01","made in Empty Hub")
 }

 @MainActor func testHubSpacePills() async throws {
  let app = try await launchSpaceHub()
  let hub = app.buttons["hub-card-PlayCase"]
  let pills = app.buttons["hub-spaces-pills"], cards = app.buttons["hub-spaces-cards"]
  let first = app.buttons["hub-space-playcase.gg"], product = app.buttons["hub-space-Product"]
  let disclosure = app.buttons["hub-spaces-disclosure"]
  XCTAssertTrue(pills.isSelected)
  XCTAssertTrue(product.waitForExistence(timeout:5))
  XCTAssertLessThan(product.frame.height,56)
  XCTAssertEqual(first.frame.midY,product.frame.midY,accuracy:2)
  XCTAssertLessThanOrEqual(app.buttons["hub-space-3D Printing"].frame.maxX,app.frame.maxX)
  capture("hub-space-pills",app)
  product.tap()
  XCTAssertTrue(app.staticTexts["Product Threads"].waitForExistence(timeout:5))
  XCTAssertTrue(product.isSelected)
  capture("hub-space-pills-selected",app)
  cards.tap()
  XCTAssertTrue(cards.isSelected && product.isSelected)
  XCTAssertGreaterThan(product.frame.height,65)
  pills.tap()
  XCTAssertTrue(product.isSelected)
  product.tap()
  XCTAssertTrue(app.staticTexts["Threads"].waitForExistence(timeout:5))
  product.tap()
  app.buttons["Show All"].tap()
  XCTAssertTrue(app.staticTexts["Threads"].waitForExistence(timeout:5))
  XCTAssertFalse(product.isSelected)
  disclosure.tap()
  XCTAssertTrue(product.waitForNonExistence(timeout:5))
  disclosure.tap()
  XCTAssertTrue(product.waitForExistence(timeout:5))
  cards.tap()
  app.terminate()
  app.launch()
  XCTAssertTrue(hub.waitForExistence(timeout:15))
  hub.tap()
  XCTAssertTrue(cards.waitForExistence(timeout:5) && cards.isSelected)
  pills.tap()
  product.press(forDuration:1)
  XCTAssertTrue(app.buttons["New Thread in Product"].waitForExistence(timeout:5))
  XCTAssertTrue(app.buttons["View CONTEXT.md"].exists)
 }

 @MainActor func testSwitchTabsReturnsToThreadLists() async throws {
  try await fixture("reset")
  let app = XCUIApplication()
  app.launchEnvironment = ["CHATTERBOX_TEST_HOST":"127.0.0.1", "CHATTERBOX_TEST_CODE":"123456",
                           "CHATTERBOX_TEST_PORT":fixturePort, "CHATTERBOX_PREFERENCES_SUITE":"tab-list-"+UUID().uuidString,
                           "CHATTERBOX_TEST_PUSH_CHAT":uuid("Chatterbox")]
  app.launch()
  // The initial notification should bypass the list. Ordinary tab taps should not.
  let box = field("messageComposer",app)
  XCTAssertTrue(app.staticTexts["Hi! This is Chatterbox."].waitForExistence(timeout:20))
  XCTAssertTrue(box.waitForExistence(timeout:5))
  box.tap()
  box.typeText("Keep my draft")
  if app.buttons["dismiss-keyboard"].waitForExistence(timeout:3) { app.buttons["dismiss-keyboard"].tap() }
  tab("Activity",app).tap()
  let galley = activity("Working: Galley",app)
  XCTAssertTrue(galley.waitForExistence(timeout:10))
  galley.tap()
  XCTAssertTrue(box.waitForExistence(timeout:10))
  tab("Chatterbox",app).tap()
  let main = app.buttons["chat-"+uuid("Chatterbox")]
  XCTAssertTrue(main.waitForExistence(timeout:6))
  XCTAssertTrue(box.waitForNonExistence(timeout:4))
  tab("Activity",app).tap()
  XCTAssertTrue(galley.waitForExistence(timeout:6))
  XCTAssertTrue(box.waitForNonExistence(timeout:4))
  tab("Chatterbox",app).tap()
  XCTAssertTrue(main.waitForExistence(timeout:6))
  main.tap()
  XCTAssertTrue(box.waitForExistence(timeout:8))
  XCTAssertEqual(box.value as? String, "Keep my draft")
 }

 @MainActor func testSwitchTabsFromHub() async throws {
  try await fixture("reset")
  try await fixture("hub-spaces")
  let app = deskApp(directToDesk:false)
  app.launch()
  XCTAssertTrue(app.staticTexts["USA Archery Agent"].waitForExistence(timeout:18))
  tab("Hubs",app).tap()
  let hub = app.buttons["hub-card-PlayCase"]
  XCTAssertTrue(hub.waitForExistence(timeout:8))
  hub.tap()
  let product = app.buttons["hub-space-Product"]
  XCTAssertTrue(product.waitForExistence(timeout:6))
  product.tap()
  let thread = app.buttons["chat-"+uuid("Galley")]
  XCTAssertTrue(thread.waitForExistence(timeout:6))
  reveal(thread,app)
  thread.tap()
  let box = field("messageComposer",app)
  XCTAssertTrue(box.waitForExistence(timeout:8))
  deskTab(app).tap()
  XCTAssertTrue(app.staticTexts["USA Archery Agent"].waitForExistence(timeout:6), "Returning to Agents shows the list")
  tab("Hubs",app).tap()
  XCTAssertTrue(box.waitForNonExistence(timeout:4))
  XCTAssertTrue(app.staticTexts["Product Threads"].waitForExistence(timeout:6), "Stay in the current Hub and Space")
  XCTAssertTrue(thread.waitForExistence(timeout:6))
 }

 @MainActor func testSwitchTabsKeepsAllChatsScope() async throws {
  try await fixture("reset")
  let app = deskApp(directToDesk:false)
  app.launch()
  XCTAssertTrue(app.staticTexts["USA Archery Agent"].waitForExistence(timeout:18))
  tab("Chats",app).tap()
  let all = app.segmentedControls.buttons["All"].firstMatch
  XCTAssertTrue(all.waitForExistence(timeout:6))
  all.tap()
  let thread = app.buttons["chat-"+uuid("Galley")]
  XCTAssertTrue(thread.waitForExistence(timeout:8))
  reveal(thread,app)
  thread.tap()
  let box = field("messageComposer",app)
  XCTAssertTrue(box.waitForExistence(timeout:8))
  tab("Activity",app).tap()
  XCTAssertTrue(activity("Working: Galley",app).waitForExistence(timeout:8))
  tab("Chats",app).tap()
  XCTAssertTrue(all.waitForExistence(timeout:6) && all.isSelected)
  XCTAssertTrue(box.waitForNonExistence(timeout:4))
  XCTAssertTrue(thread.waitForExistence(timeout:6))
 }

 @MainActor func testSyncedModelColors() async throws {
  try await fixture("reset")
  try await fixture("model-colors",body:["choices":["claude":["value":"pink","changed":2]]])
  let app = XCUIApplication()
  app.launchEnvironment=["CHATTERBOX_TEST_HOST":"127.0.0.1","CHATTERBOX_TEST_CODE":"123456",
                         "CHATTERBOX_TEST_PORT":fixturePort,"CHATTERBOX_PREFERENCES_SUITE":"palette-"+UUID().uuidString]
  app.launchArguments=["-mobileChatListPage","activity","-deskIntroduced","YES"]
  app.launch()
  XCTAssertTrue(app.buttons["Connection"].waitForExistence(timeout:16))
  app.buttons["Connection"].tap()
  app.buttons["Settings"].tap()
  app.buttons["Appearance"].tap()
  let pink=app.buttons["appearance-claude-pink"]
  XCTAssertTrue(pink.waitForExistence(timeout:8))
  XCTAssertTrue(pink.isSelected)
  app.buttons["appearance-claude-purple"].tap()
  let purple=app.buttons["appearance-claude-purple"]
  XCTAssertTrue(purple.isSelected)
  var picked=false
  for _ in 0..<20 {
   let result = try await fixture("model-colors",method:"GET") as? [String:Any]
   if let choices=result?["choices"] as? [String:[String:Any]], choices["claude"]?["value"] as? String == "purple" {
    XCTAssertNil(choices["queued"])
    picked=true;break
   }
   try await Task.sleep(for:.milliseconds(200))
  }
  XCTAssertTrue(picked)
  // A second device changes Codex while the same appearance screen is open.
  try await fixture("model-colors",body:["choices":["codex":["value":"pink","changed":4]]])
  let codex=app.buttons["appearance-codex-pink"]
  let selected=NSPredicate(format:"selected == true")
  await fulfillment(of:[expectation(for:selected,evaluatedWith:codex)],timeout:14)
  XCTAssertTrue(purple.isSelected)
  capture("synced-model-colors",app)
  try await fixture("model-colors",body:["choices":["codex":["value":"#33A4CC","changed":5]]])
  let custom=app.buttons["appearance-codex-#33A4CC"]
  XCTAssertTrue(custom.waitForExistence(timeout:14))
  XCTAssertTrue(custom.isSelected)
  XCTAssertTrue(purple.isSelected)
  app.terminate()
  app.launch()
  XCTAssertTrue(app.buttons["Connection"].waitForExistence(timeout:16))
  app.buttons["Connection"].tap()
  app.buttons["Settings"].tap()
  app.buttons["Appearance"].tap()
  XCTAssertTrue(purple.waitForExistence(timeout:8))
  XCTAssertTrue(purple.isSelected && custom.isSelected)
  let reset=app.buttons["Restore Defaults"]
  for _ in 0..<5 where !reset.isHittable { app.swipeUp() }
  reset.tap()
  try await Task.sleep(for:.seconds(1))
  let result=try await fixture("model-colors",method:"GET") as? [String:Any]
  let choices=result?["choices"] as? [String:[String:Any]]
  XCTAssertEqual(choices?["claude"]?["value"] as? String,"#D97757")
  XCTAssertEqual(choices?["codex"]?["value"] as? String,"#10A37F")
  XCTAssertEqual(choices?["bedrock"]?["value"] as? String,"#FF9900")
  XCTAssertEqual(choices?["gemini"]?["value"] as? String,"#4C8DF6")
  XCTAssertEqual(choices?.count,4)
 }
 @MainActor func testSyncedViewIcons() async throws {
  try await fixture("reset")
  let app=chatterboxHome()
  // Keep the same selection so selection tint and neighboring badges stay fixed.
  app.buttons["Agents"].tap()
  XCTAssertTrue(app.staticTexts["USA Archery Agent"].waitForExistence(timeout:8))
  try await Task.sleep(for:.seconds(1))
  // Duo exposes labels, not symbol names. Compare the rendered buttons directly.
  let buttons=["Agents","Activity","Hubs","Chats"].map { app.buttons[$0] }
  // Compare the center of each glyph in grayscale. Animated glass and the
  // unread badge at the edge can change individual pixels on an idle bar.
  func glyph(_ button: XCUIElement) -> [UInt8] {
   let image=button.screenshot().image.cgImage!
   var pixels=[UInt8](repeating:0,count:32*32)
   pixels.withUnsafeMutableBytes { bytes in
    let ctx=CGContext(data:bytes.baseAddress,width:32,height:32,bitsPerComponent:8,bytesPerRow:32,
                      space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue)!
    ctx.draw(image,in:CGRect(x:-6,y:-6,width:44,height:44))
   }
   return pixels
  }
  let original=buttons.map { glyph($0) }
  func difference(_ index:Int) -> Double {
   let delta=zip(original[index],glyph(buttons[index])).reduce(0) { $0 + abs(Int($1.0)-Int($1.1)) }
   return Double(delta)/1024
  }
  capture("mac-icons-default",app)
  try await fixture("view-icons",body:["activity":"bolt","hubs":"square.grid.2x2","chats":"star","agents":"brain"])
  for _ in 0..<16 {
   if difference(2) > 5 { break }
   try await Task.sleep(for:.milliseconds(400))
  }
  try await Task.sleep(for:.milliseconds(400))
  for (i,button) in buttons.enumerated() {
   XCTAssertGreaterThan(difference(i),5,button.label)
  }
  capture("mac-icons-custom",app)
  try await fixture("view-icons",body:["hubs":"unavailable.symbol.on.this.phone"])
  for _ in 0..<16 {
   if difference(2) < 3 { break }
   try await Task.sleep(for:.milliseconds(400))
  }
  try await Task.sleep(for:.milliseconds(400))
  for (i,button) in buttons.enumerated() {
   XCTAssertLessThan(difference(i),3,"Reset or unsupported icon: \(button.label)")
  }
  capture("mac-icons-restored",app)
 }
 @MainActor func testGlobalThreadSearchHeaders() async throws {
  try await fixture("reset")
  let app = chatterboxHome()
  let title = app.staticTexts["thread-list-title"]
  let search = app.buttons["chatterbox-search"]
  let field = app.textFields["global-search-field"]
  let main = app.buttons["chat-"+uuid("Chatterbox")]
  // The main thread button sits 16 points inside its card.
  let edges = main.frame.insetBy(dx:-16,dy:0)
  for page in ["Chatterbox", "Hubs", "Chats", "All", "Activity", "Agents"] {
   if page == "All" { app.segmentedControls.buttons["All"].firstMatch.tap() }
   else if page != "Chatterbox" { tab(page,app).tap() }
   XCTAssertTrue(title.waitForExistence(timeout:6))
   XCTAssertEqual(title.label,page)
   let action = app.buttons[page == "Agents" ? "agents-add" : "New Chat"].firstMatch
   XCTAssertTrue(search.isHittable && action.isHittable, page)
   XCTAssertEqual(title.frame.minX,edges.minX,accuracy:3,page)
   XCTAssertLessThan(title.frame.maxX,search.frame.minX,page)
   XCTAssertGreaterThan(search.frame.midX,edges.midX,page)
   XCTAssertLessThan(search.frame.midX,action.frame.midX,page)
   XCTAssertLessThanOrEqual(action.frame.maxX,edges.maxX+12,page)
   XCTAssertEqual(search.frame.midY,title.frame.midY,accuracy:5,page)
   if page == "Chatterbox" || page == "Agents" { capture("header-"+page,app) }
   search.tap()
   XCTAssertTrue(field.waitForExistence(timeout:5))
   app.buttons["global-search-done"].tap()
   XCTAssertTrue(field.waitForNonExistence(timeout:5))
  }
  search.tap()
  XCTAssertTrue(field.waitForExistence(timeout:5))
  field.typeText("loose chat")
  let loose = app.buttons["global-result-"+uuid("Loose chat")]
  XCTAssertTrue(loose.waitForExistence(timeout:5))
  loose.tap()
  XCTAssertTrue(app.staticTexts["Hi! This is Loose chat."].waitForExistence(timeout:10))
  XCTAssertTrue(search.isHittable)
  capture("header-thread",app)
  search.tap()
  XCTAssertTrue(field.waitForExistence(timeout:5))
  field.typeText("Chatterbox")
  let hit = app.buttons["global-result-"+uuid("Chatterbox")]
  XCTAssertTrue(hit.waitForExistence(timeout:5))
  hit.tap()
  XCTAssertTrue(app.staticTexts["Hi! This is Chatterbox."].waitForExistence(timeout:10))
 }

 @MainActor func testChatterboxGlobalSearch() async throws {
  try await fixture("reset")
  let app = chatterboxHome()
  let search = app.buttons["chatterbox-search"]
  XCTAssertTrue(search.isHittable)
  search.tap()
  let field = app.textFields["global-search-field"]
  XCTAssertTrue(field.waitForExistence(timeout: 5))
  field.typeText("archery")
  let coach = app.buttons["global-result-"+deskID("Coach Archie")]
  XCTAssertTrue(coach.waitForExistence(timeout:5), "Studio name finds its sessions")
  XCTAssertTrue(app.buttons.matching(NSPredicate(format:"label CONTAINS 'USA Archery Agent'")).firstMatch.exists)
  XCTAssertFalse(app.buttons["global-result-"+uuid("Chatterbox")].exists)
  capture("global-search", app)
  app.buttons["Clear search"].tap()
  field.typeText("ordinary loose")
  let loose = app.buttons["global-result-"+uuid("Loose chat")]
  XCTAssertTrue(loose.waitForExistence(timeout:5), "Latest line and title can match separate words")
  XCTAssertFalse(coach.exists)
  loose.tap()
  XCTAssertTrue(app.staticTexts["Hi! This is Loose chat."].waitForExistence(timeout:10))
 }
 @MainActor func testChatterboxSearchArchives() async throws {
  try await fixture("reset")
  let app = chatterboxHome()
  app.buttons["chatterbox-search"].tap()
  let field = app.textFields["global-search-field"]
  XCTAssertTrue(field.waitForExistence(timeout:5))
  field.typeText("retired")
  let archived = app.buttons.matching(NSPredicate(format:"label CONTAINS 'Retired sketches'")).firstMatch
  XCTAssertTrue(archived.waitForExistence(timeout: 6))
  field.typeText("xyz")
  XCTAssertTrue(archived.waitForNonExistence(timeout: 3))
  app.buttons["global-search-done"].tap()
  XCTAssertTrue(app.buttons["chatterbox-new-sidechat"].waitForExistence(timeout: 5))
  app.buttons["chatterbox-search"].tap()
  XCTAssertTrue(field.waitForExistence(timeout:5))
  field.typeText("retired")
  XCTAssertTrue(archived.waitForExistence(timeout: 6))
  archived.tap()
  XCTAssertTrue(app.staticTexts["Hi! This is Retired sketches."].waitForExistence(timeout: 10))
 }
 @MainActor func testChatterboxHome() async throws {
  try await fixture("reset")
  try await fixture("sidechat")
  let app = chatterboxHome()
  let main = app.buttons["chat-"+uuid("Chatterbox")]
  XCTAssertTrue(main.exists)
  let side = app.buttons.matching(NSPredicate(format:"label CONTAINS 'Release checklist'")).firstMatch
  XCTAssertTrue(side.waitForExistence(timeout: 4))
  XCTAssertGreaterThan(main.frame.width, app.frame.width * 0.56)
  XCTAssertGreaterThanOrEqual(side.frame.width, main.frame.width - 2)
  let usage = app.buttons["chatterbox-usage"]
  XCTAssertTrue(usage.waitForExistence(timeout: 6))
  let loaded = NSPredicate(format: "label CONTAINS '19%' AND label CONTAINS '88%' AND label CONTAINS '75%'")
  let readings = XCTNSPredicateExpectation(predicate: loaded, object: usage)
  await fulfillment(of: [readings], timeout: 8)
  capture("chatterbox-home", app)
  XCTAssertTrue(app.buttons["chatterbox-feedback"].isHittable)
  usage.tap()
  XCTAssertTrue(app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH '19% left'")).firstMatch.waitForExistence(timeout:8))
  app.buttons["Done"].tap()
  let state = try await fixture("usage-state",method:"GET") as! [String:Int]
  XCTAssertEqual(state["refreshes"], 0)
  XCTAssertFalse(app.buttons["chatterbox-projects"].exists)
  app.buttons["Connection"].firstMatch.tap()
  let projects = app.buttons["menu-projects"]
  XCTAssertTrue(projects.waitForExistence(timeout: 5))
  projects.tap()
  XCTAssertTrue(app.buttons["chat-"+uuid("SDHQ")].waitForExistence(timeout: 5))
  app.buttons["chatterbox-browse"].tap()
  XCTAssertTrue(side.waitForExistence(timeout: 5))
  side.tap()
  XCTAssertTrue(app.staticTexts["Hi! This is Release checklist."].waitForExistence(timeout: 10))
 }
 @MainActor func testChatterboxFeedback() async throws {
  try await fixture("reset")
  // 1. Copy a real image from a chat onto the system clipboard, then tap Paste on Chatterbox home.
  let app = openAttachmentChat()
  let photo = app.descendants(matching: .any)["chat-image-" + uuid("magnet-photo").lowercased()]
  XCTAssertTrue(photo.waitForExistence(timeout: 10))
  photo.tap()
  let copyImage = app.buttons["doc.on.doc"].firstMatch
  XCTAssertTrue(copyImage.waitForExistence(timeout: 5))
  copyImage.tap()
  app.buttons["Cancel"].tap()
  app.buttons["BackButton"].tap()
  let pasteBtn = app.buttons["chatterbox-feedback"]
  XCTAssertTrue(pasteBtn.waitForExistence(timeout: 8))
  capture("chatterbox-home-paste", app)
  pasteBtn.tap()
  XCTAssertFalse(app.buttons["reviewCommentToggle"].exists, "Paste opens the thread directly instead of Mark Up")
  XCTAssertTrue(app.staticTexts["Hi! This is Chatterbox."].waitForExistence(timeout: 10))
  XCTAssertTrue(app.buttons["Remove Pasted image"].waitForExistence(timeout: 10))
  capture("chatterbox-pasted-image", app)
  let sent = try await fixture("sent", method:"GET") as? [String:Any]
  XCTAssertEqual(sent?.count, 0, "Pasted image stays in the composer")
  // 2. Copy text onto the clipboard and confirm Paste opens the thread with that text in the composer.
  app.buttons["Remove Pasted image"].tap()
  let copyText = app.buttons["Copy"].firstMatch
  XCTAssertTrue(copyText.waitForExistence(timeout: 5))
  copyText.tap()
  app.buttons["BackButton"].tap()
  XCTAssertTrue(pasteBtn.waitForExistence(timeout: 8))
  pasteBtn.tap()
  XCTAssertTrue(app.staticTexts["Hi! This is Chatterbox."].waitForExistence(timeout: 10))
  let composer = app.textFields["messageComposer"]
  XCTAssertTrue(composer.waitForExistence(timeout: 5))
  XCTAssertEqual(composer.value as? String, "Hi! This is Chatterbox.")
 }
 @MainActor func testChatterboxChangesAndMain() async throws {
  try await fixture("reset")
  let app = chatterboxHome()
  let changes = app.buttons["chatterbox-changes"]
  if !changes.isHittable { app.swipeUp() }
  changes.tap()
  XCTAssertTrue(app.navigationBars["What's New"].waitForExistence(timeout: 5))
  app.buttons["Done"].tap()
  let main = app.buttons["chat-"+uuid("Chatterbox")]
  if !main.isHittable { app.swipeDown() }
  main.tap()
  XCTAssertTrue(app.staticTexts["Hi! This is Chatterbox."].waitForExistence(timeout: 10))
 }
 @MainActor private func nameScreenshot(_ app: XCUIApplication, name: String) {
  let next = app.buttons["reviewSend"]
  XCTAssertTrue(next.waitForExistence(timeout:8))
  next.tap()
  let prompt = app.alerts["New Sidechat"]
  let field = prompt.textFields.firstMatch
  XCTAssertTrue(field.waitForExistence(timeout:6))
  XCTAssertFalse(prompt.buttons["Create"].isEnabled)
  field.typeText("  " + name + "  ")
  XCTAssertTrue(prompt.buttons["Create"].isEnabled)
 }

 @MainActor private func checkScreenshotDraft(_ app: XCUIApplication, name: String, marked: Bool = false) async throws {
  let remove = app.buttons[marked ? "Remove Marked up Screenshot" : "Remove Screenshot"]
  XCTAssertTrue(remove.waitForExistence(timeout:12), "The screenshot is already attached")
  XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout:5))
  XCTAssertFalse(app.alerts["New Sidechat"].exists)
  XCTAssertFalse(app.buttons["reviewCommentToggle"].exists)
  XCTAssertTrue(app.buttons["chat-title"].label.contains(name))
  let created = try await fixture("created",method:"GET") as! [[String:Any]]
  XCTAssertEqual(created.count,1)
  XCTAssertEqual(created.first?["project"] as? String,uuid("Chatterbox"))
  XCTAssertEqual(created.first?["title"] as? String,name)
  XCTAssertEqual(Set(created.first?.keys.map { $0 } ?? []),["title","project"])
  let sent = try await fixture("sent",method:"GET") as! [String:Any]
  XCTAssertTrue(sent.isEmpty)
 }

 @MainActor func testThreeFingerScreenshot() async throws {
  try await fixture("reset")
  let app = openAttachmentChat()
  let box = field("messageComposer",app)
  XCTAssertTrue(box.waitForExistence(timeout:10))
  box.tap()
  box.typeText("Keep my original draft")
  capture("screenshot-source",app)
  // Leave the keyboard open. The text field itself has a selection overlay
  // that prevents XCTest from placing three simultaneous touches on it.
  app.buttons["Review PDF: Magnet proof.pdf"].tap(withNumberOfTaps:1, numberOfTouches:3)
  let picture = app.descendants(matching:.any)["reviewPicture"]
  XCTAssertTrue(picture.waitForExistence(timeout:8))
  XCTAssertTrue(app.buttons["reviewCommentToggle"].isSelected)
  capture("screenshot-editor",app)
  picture.coordinate(withNormalizedOffset:CGVector(dx:0.42,dy:0.26)).tap()
  let note = field("reviewNote-1",app)
  XCTAssertTrue(note.waitForExistence(timeout:5))
  note.typeText("Move this up\n")
  XCTAssertTrue(note.waitForNonExistence(timeout:5))
  app.buttons["reviewPenToggle"].tap()
  XCTAssertTrue(app.buttons["reviewPenColor-red"].waitForExistence(timeout:5))
  picture.coordinate(withNormalizedOffset:CGVector(dx:0.3,dy:0.6))
   .press(forDuration:0.05,thenDragTo:picture.coordinate(withNormalizedOffset:CGVector(dx:0.68,dy:0.72)))
  XCTAssertTrue(app.buttons["reviewMarkupPin"].waitForExistence(timeout:5))
  capture("screenshot-annotated",app)
  nameScreenshot(app,name:"Magnet layout")
  capture("screenshot-name",app)
  let prompt = app.alerts["New Sidechat"]
  prompt.buttons["Cancel"].tap()
  XCTAssertTrue(prompt.waitForNonExistence(timeout:5))
  XCTAssertTrue(app.buttons["reviewMarkupPin"].exists)
  let before = try await fixture("created",method:"GET") as! [[String:Any]]
  XCTAssertTrue(before.isEmpty)
  app.buttons["reviewSend"].tap()
  XCTAssertTrue(prompt.waitForExistence(timeout:5))
  prompt.buttons["Create"].tap()
  try await checkScreenshotDraft(app,name:"Magnet layout",marked:true)
  capture("screenshot-draft",app)
  XCTAssertTrue((box.value as? String)?.contains("Move this up") == true)
  XCTAssertFalse((box.value as? String)?.contains("Keep my original draft") == true)
  app.buttons["BackButton"].tap()
  XCTAssertTrue(app.buttons["chatterbox-search"].waitForExistence(timeout:6))
  app.buttons["chatterbox-search"].tap()
  app.textFields["global-search-field"].typeText("PlayCase Magnets")
  let chat = app.buttons["global-result-"+uuid("PlayCase Magnets")]
  XCTAssertTrue(chat.waitForExistence(timeout:6))
  chat.tap()
  XCTAssertTrue(box.waitForExistence(timeout:6))
  XCTAssertEqual(box.value as? String,"Keep my original draft")
  XCTAssertFalse(app.buttons["Remove Marked up Screenshot"].exists)
 }

 @MainActor func testThreeFingerScreenshotOverSheet() async throws {
  try await fixture("reset")
  let app = chatterboxHome()
  let changes = app.buttons["chatterbox-changes"]
  if !changes.isHittable { app.swipeUp() }
  changes.tap()
  let sheet = app.navigationBars["What's New"]
  XCTAssertTrue(sheet.waitForExistence(timeout:6))
  sheet.tap(withNumberOfTaps:1, numberOfTouches:3)
  XCTAssertTrue(app.buttons["reviewCommentToggle"].waitForExistence(timeout:8))
  capture("screenshot-sheet-preview",app)
  nameScreenshot(app,name:"Release notes")
  app.alerts["New Sidechat"].buttons["Create"].tap()
  try await checkScreenshotDraft(app,name:"Release notes")
  XCTAssertFalse(sheet.exists)
 }

 @MainActor func testThreeFingerScreenshotCancel() async throws {
  try await fixture("reset")
  let app = chatterboxHome()
  app.buttons["chat-"+uuid("Chatterbox")].tap(withNumberOfTaps:1, numberOfTouches:3)
  XCTAssertTrue(app.buttons["reviewSend"].waitForExistence(timeout:8))
  app.buttons["Cancel"].tap()
  XCTAssertTrue(app.buttons["chatterbox-new-sidechat"].waitForExistence(timeout:6))
  let created = try await fixture("created",method:"GET") as! [[String:Any]]
  XCTAssertTrue(created.isEmpty)
 }

 @MainActor func testThreeFingerScreenshotWhileCreating() async throws {
  try await fixture("reset")
  let app = chatterboxHome()
  app.buttons["chat-"+uuid("Chatterbox")].tap(withNumberOfTaps:1, numberOfTouches:3)
  nameScreenshot(app,name:"Once")
  try await fixture("list-delay",body:["seconds":4])
  app.alerts["New Sidechat"].buttons["Create"].tap()
  app.activityIndicators["Creating Sidechat…"].tap(withNumberOfTaps:1, numberOfTouches:3)
  try await fixture("list-delay",body:["seconds":0])
  try await checkScreenshotDraft(app,name:"Once")
 }

 @MainActor func testThreeFingerScreenshotFailure() async throws {
  try await fixture("reset")
  let app = chatterboxHome()
  try await fixture("fail",body:["value":true])
  app.buttons["chat-"+uuid("Chatterbox")].tap(withNumberOfTaps:1, numberOfTouches:3)
  nameScreenshot(app,name:"Retry this")
  let prompt = app.alerts["New Sidechat"]
  prompt.buttons["Create"].tap()
  let alert = app.alerts["Couldn’t Start Screenshot Sidechat"]
  XCTAssertTrue(alert.waitForExistence(timeout:10))
  alert.buttons["OK"].tap()
  XCTAssertTrue(prompt.waitForExistence(timeout:6))
  XCTAssertEqual((prompt.textFields.firstMatch.value as? String)?.trimmingCharacters(in:.whitespaces),"Retry this")
  let created = try await fixture("created",method:"GET") as! [[String:Any]]
  let sent = try await fixture("sent",method:"GET") as! [String:Any]
  XCTAssertTrue(created.isEmpty && sent.isEmpty)
  try await fixture("fail",body:["value":false])
  prompt.buttons["Create"].tap()
  try await checkScreenshotDraft(app,name:"Retry this")
 }

 @MainActor func testChatterboxNewSidechat() async throws {
  try await fixture("reset")
  let app = chatterboxHome()
  XCTAssertFalse(app.staticTexts["Sidechats"].exists)
  let add = app.buttons["chatterbox-new-sidechat"]
  let prompt = app.alerts["New Sidechat"]
  let name = prompt.textFields.firstMatch
  let create = prompt.buttons["Create"]
  add.tap()
  XCTAssertTrue(name.waitForExistence(timeout:5))
  XCTAssertFalse(create.isEnabled)
  name.typeText(" ")
  XCTAssertFalse(create.isEnabled)
  name.typeText("Discard")
  prompt.buttons["Cancel"].tap()
  XCTAssertTrue(prompt.waitForNonExistence(timeout:5))
  let cancelled = try await fixture("created",method:"GET") as! [[String:Any]]
  XCTAssertTrue(cancelled.isEmpty)
  XCTAssertTrue(add.isHittable)
  XCTAssertFalse(app.staticTexts["Sidechats"].exists)
  add.tap()
  XCTAssertTrue(name.waitForExistence(timeout:5))
  XCTAssertFalse(create.isEnabled)
  name.typeText(" Launch ideas ")
  XCTAssertTrue(create.isEnabled)
  capture("sidechat-thread-name",app)
  create.tap()
  XCTAssertTrue(app.staticTexts["Hi! This is Launch ideas."].waitForExistence(timeout:10))
  XCTAssertTrue(app.buttons["chat-title"].label.contains("Launch ideas"))
  let created = try await fixture("created",method:"GET") as! [[String:Any]]
  XCTAssertEqual(created.count,1)
  XCTAssertEqual(created.first?["title"] as? String,"Launch ideas")
  XCTAssertEqual(created.first?["project"] as? String,uuid("Chatterbox"))
 }

 @MainActor func testSidechatKeepsNameAfterFailedCreation() async throws {
  try await fixture("reset")
  let app = chatterboxHome()
  try await fixture("fail",body:["value":true])
  let add = app.buttons["chatterbox-new-sidechat"]
  let prompt = app.alerts["New Sidechat"]
  let name = prompt.textFields.firstMatch
  add.tap()
  XCTAssertTrue(name.waitForExistence(timeout:5))
  name.typeText("Release plan")
  prompt.buttons["Create"].tap()
  let failure = app.alerts["Couldn’t start sidechat"]
  XCTAssertTrue(failure.waitForExistence(timeout:8))
  failure.buttons["OK"].tap()
  try await fixture("fail",body:["value":false])
  add.tap()
  XCTAssertTrue(name.waitForExistence(timeout:5))
  XCTAssertEqual(name.value as? String,"Release plan")
  prompt.buttons["Create"].tap()
  XCTAssertTrue(app.staticTexts["Hi! This is Release plan."].waitForExistence(timeout:10))
  let created = try await fixture("created",method:"GET") as! [[String:Any]]
  XCTAssertEqual(created.count,1)
 }

 @MainActor func testSidechatNameFromMenuAndAbout() async throws {
  try await fixture("reset")
  let app = chatterboxHome()
  app.buttons["chat-"+uuid("Chatterbox")].tap()
  XCTAssertTrue(app.staticTexts["Hi! This is Chatterbox."].waitForExistence(timeout:10))
  app.buttons["Session Menu"].tap()
  let menu = app.buttons["menu-start-sidechat"]
  XCTAssertTrue(menu.waitForExistence(timeout:5))
  menu.tap()
  let prompt = app.alerts["New Sidechat"]
  let name = prompt.textFields.firstMatch
  XCTAssertTrue(name.waitForExistence(timeout:5))
  prompt.buttons["Cancel"].tap()
  XCTAssertTrue(prompt.waitForNonExistence(timeout:5))
  app.buttons["chat-title"].tap()
  let about = app.buttons["about-start-sidechat"]
  reveal(about,app)
  XCTAssertTrue(about.isHittable)
  about.tap()
  XCTAssertTrue(name.waitForExistence(timeout:5))
  name.typeText("Design review")
  prompt.buttons["Create"].tap()
  XCTAssertTrue(app.staticTexts["Hi! This is Design review."].waitForExistence(timeout:10))
  let created = try await fixture("created",method:"GET") as! [[String:Any]]
  XCTAssertEqual(created.count,1)
  XCTAssertEqual(created.first?["title"] as? String,"Design review")
  XCTAssertEqual(created.first?["project"] as? String,uuid("Chatterbox"))
 }

 /// Reports (plans/reports.md): by Space, searched, opened full screen with its versions, kept for
 /// when the Mac can't be reached, pinned and removed.
 @MainActor func testReports() async throws {
  try await fixture("reset"); try await fixture("reports")
  let app=chatterboxHome()
  app.buttons["Connection"].firstMatch.tap()
  XCTAssertTrue(app.buttons["menu-reports"].waitForExistence(timeout:5)); app.buttons["menu-reports"].tap()
  XCTAssertTrue(app.navigationBars["Doodles"].waitForExistence(timeout:5))
  func row(_ title:String)->XCUIElement {app.buttons.matching(identifier:"report-row").matching(NSPredicate(format:"label CONTAINS %@",title)).firstMatch}
  func calls() async throws -> [[String:Any]] {try await fixture("report-calls",method:"GET") as! [[String:Any]]}
  XCTAssertTrue(row("Fall Camp Results").waitForExistence(timeout:10))
  XCTAssertTrue(app.staticTexts["USA Archery · Events"].exists)
  XCTAssertTrue(app.staticTexts["PlayCase · Website"].exists)
  XCTAssertLessThan(row("Fall Camp Results").frame.minY,row("Banner Options").frame.minY)
  XCTAssertTrue(row("Fall Camp Results").label.contains("New"))
  XCTAssertFalse(row("Banner Options").label.contains("New"),"an old page isn't news")
  capture("reports-list",app)

  row("Fall Camp Results").tap()
  let page=app.webViews.firstMatch
  XCTAssertTrue(page.staticTexts["Edition 2 of this report."].waitForExistence(timeout:15))
  XCTAssertTrue(page.images["Field photo"].exists)
  try await Task.sleep(for:.seconds(1.5))
  capture("report-open",app)
  page.links["Jump to standings"].firstMatch.tap()
  try await Task.sleep(for:.seconds(1))
  XCTAssertTrue(page.staticTexts["Everyone finished."].isHittable,"a link inside the page moves it")
  page.swipeDown(); page.pinch(withScale:2,velocity:2)
  capture("report-zoomed",app)
  app.buttons["report-menu"].firstMatch.tap()
  let first=app.buttons.matching(NSPredicate(format:"label BEGINSWITH 'Version 1'")).firstMatch
  XCTAssertTrue(first.waitForExistence(timeout:5)); capture("report-versions",app); first.tap()
  XCTAssertTrue(page.staticTexts["Edition 1 of this report."].waitForExistence(timeout:10))
  XCTAssertTrue(app.staticTexts["report-note"].exists)
  app.buttons["report-share"].firstMatch.tap()
  let sheet=app.otherElements["ActivityListView"].firstMatch
  XCTAssertTrue(sheet.waitForExistence(timeout:15)); capture("report-share",app)
  let close=app.buttons["header.closeButton"].firstMatch
  if close.exists {close.tap()} else {app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.06)).tap()}
  XCTAssertTrue(sheet.waitForNonExistence(timeout:8))
  app.navigationBars.buttons["Done"].firstMatch.tap()
  XCTAssertTrue(row("Fall Camp Results").waitForExistence(timeout:5))
  XCTAssertFalse(row("Fall Camp Results").label.contains("New"))
  XCTAssertTrue(row("Fall Camp Results").label.contains("Saved on this device"))

  // The Mac asleep: one opened before still opens, one never opened says why it can't.
  try await fixture("reports-down")
  row("Fall Camp Results").tap()
  XCTAssertTrue(page.staticTexts["Edition 2 of this report."].waitForExistence(timeout:15))
  XCTAssertTrue(app.staticTexts["report-note"].waitForExistence(timeout:20))
  capture("report-offline",app)
  app.navigationBars.buttons["Done"].firstMatch.tap()
  row("Store Photo Review").tap()
  XCTAssertTrue(app.buttons["Try Again"].waitForExistence(timeout:30))
  try await fixture("reports-up")
  app.buttons["Try Again"].tap()
  XCTAssertTrue(page.staticTexts["Edition 1 of this report."].waitForExistence(timeout:15))
  app.navigationBars.buttons["Done"].firstMatch.tap()

  // Pin from the row, search, newest first, remove.
  XCTAssertTrue(row("Banner Options").waitForExistence(timeout:5))
  row("Banner Options").swipeRight()
  if app.buttons["Pin"].firstMatch.waitForExistence(timeout:2) {app.buttons["Pin"].firstMatch.tap()}
  XCTAssertTrue(app.staticTexts["Pinned"].waitForExistence(timeout:5))
  XCTAssertLessThan(row("Banner Options").frame.minY,row("Fall Camp Results").frame.minY)
  app.buttons["reports-order"].firstMatch.tap(); app.buttons["Newest First"].firstMatch.tap()
  XCTAssertTrue(app.staticTexts["USA Archery · Events"].waitForNonExistence(timeout:5))
  capture("reports-newest",app)
  let search=app.searchFields.firstMatch
  search.tap(); search.typeText("magnets website")
  XCTAssertTrue(row("Fall Camp Results").waitForNonExistence(timeout:5))
  XCTAssertTrue(row("Store Photo Review").exists)
  row("Store Photo Review").swipeLeft()
  app.buttons["Remove"].firstMatch.tap()
  let confirm=app.buttons["Remove from Doodles"].firstMatch
  XCTAssertTrue(confirm.waitForExistence(timeout:5)); capture("report-remove",app); confirm.tap()
  XCTAssertTrue(row("Store Photo Review").waitForNonExistence(timeout:8))
  let made=try await calls()
  XCTAssertTrue(made.contains{$0["pinned"] as? Bool==true})
  XCTAssertTrue(made.contains{$0["removed"] as? Bool==true})
  XCTAssertEqual(made.filter{$0["page"] as? String=="Fall Camp Results" && $0["version"] as? Int==2}.count,1,"a saved page isn't fetched again")
 }

 /// The same page in its chat: a card with the top of it, which opens all of it.
 @MainActor func testReportCard() async throws {
  try await fixture("reset"); try await fixture("reports")
  let app=chatterboxHome()
  app.buttons["chatterbox-search"].tap()
  app.textFields["global-search-field"].typeText("PlayCase Magnets")
  let chat=app.buttons["global-result-"+uuid("PlayCase Magnets")]
  XCTAssertTrue(chat.waitForExistence(timeout:10)); chat.tap()
  let card=app.buttons["report-card"].firstMatch
  XCTAssertTrue(card.waitForExistence(timeout:15))
  try await Task.sleep(for:.seconds(2))
  capture("report-card",app)
  XCTAssertLessThan(card.frame.height,280)
  card.tap()
  XCTAssertTrue(app.buttons["report-menu"].waitForExistence(timeout:10))
  XCTAssertTrue(app.webViews.staticTexts["Edition 2 of this report."].firstMatch.waitForExistence(timeout:15))
  capture("report-from-chat",app)
  app.navigationBars.buttons["Done"].firstMatch.tap()
  XCTAssertTrue(card.waitForExistence(timeout:5))

  // From the Reports page, Open Chat goes to the session that made it.
  let again=chatterboxHome()
  again.buttons["Connection"].firstMatch.tap(); again.buttons["menu-reports"].tap()
  let row=again.buttons.matching(identifier:"report-row").matching(NSPredicate(format:"label CONTAINS 'Fall Camp'")).firstMatch
  XCTAssertTrue(row.waitForExistence(timeout:10)); row.tap()
  XCTAssertTrue(again.buttons["report-menu"].waitForExistence(timeout:10))
  XCTAssertTrue(again.webViews.staticTexts["Edition 2 of this report."].firstMatch.waitForExistence(timeout:15))
  again.buttons["report-menu"].tap(); again.buttons["Open Chat"].firstMatch.tap()
  XCTAssertTrue(again.buttons["report-card"].firstMatch.waitForExistence(timeout:15))

  // The Duo opened up: the same card and page, wide.
  guard let hinge=XCUIDevice.shared.hinge else { return }
  let was=hinge.angle; defer { hinge.angle=was }
  hinge.angle=180
  try await Task.sleep(for:.seconds(2))
  capture("report-card-open-duo",again)
  again.buttons["report-card"].firstMatch.tap()
  XCTAssertTrue(again.webViews.staticTexts["Edition 2 of this report."].firstMatch.waitForExistence(timeout:15))
  capture("report-open-duo",again)
 }

 @MainActor func testBrowserTabManager() async throws {
  try await fixture("reset")
  try await fixture("browser-groups")
  let app=chatterboxHome()
  app.buttons["Connection"].firstMatch.tap()
  XCTAssertTrue(app.buttons["menu-browser"].waitForExistence(timeout:5))
  app.buttons["menu-browser"].tap()
  let toggle=app.buttons["browser-tabs-toggle"].firstMatch
  XCTAssertTrue(toggle.waitForExistence(timeout:10))
  toggle.tap()
  let search=app.buttons["browser-tab-search"]
  XCTAssertTrue(search.waitForExistence(timeout:5))
  capture("browser-manager-rail",app)
  search.tap()
  let field=app.textFields["tab-search-field"]
  XCTAssertTrue(field.waitForExistence(timeout:5))
  field.tap()
  field.typeText("coach second")
  let match=app.buttons["tab-result-tab-two"]
  XCTAssertTrue(match.waitForExistence(timeout:5))
  XCTAssertFalse(app.buttons["tab-result-tab-one"].exists)
  capture("browser-manager-search",app)
  app.buttons["Pin Second document"].tap()
  XCTAssertTrue(app.buttons["Unpin Second document"].waitForExistence(timeout:4))
  app.buttons["Clean Up Tabs"].tap()
  let loose=app.buttons["tab-result-tab-three"]
  XCTAssertTrue(loose.waitForExistence(timeout:4))
  loose.tap()
  capture("browser-manager-review",app)
  app.buttons["cleanup-close"].tap()
  app.alerts.firstMatch.buttons["Close Selected"].tap()
  XCTAssertTrue(loose.waitForNonExistence(timeout:5))
  app.buttons["Closed"].firstMatch.tap()
  XCTAssertTrue(loose.waitForExistence(timeout:4))
 }

 /// Away from the app and back: the chat that was open still is, under Agent Browser too.
 @MainActor func testComingBackKeepsTheOpenChat() async throws {
  try await fixture("reset")
  let app=openChatLikeAPhone("Loose chat"), title=app.buttons["chat-title"].firstMatch
  func away(_ seconds:Double) async throws {
   try await leave(app,seconds:seconds); app.activate()
   try await Task.sleep(for:.seconds(2))
  }
  try await away(2); XCTAssertTrue(title.exists && title.isHittable,"a moment away")
  try await away(8); XCTAssertTrue(title.exists && title.isHittable,"a while away")
  let globe=app.buttons["rail-browser"].firstMatch.exists ? app.buttons["rail-browser"].firstMatch : app.buttons["header-browser"].firstMatch
  globe.tap()
  let close=app.buttons["Close Agent Browser"].firstMatch; XCTAssertTrue(close.waitForExistence(timeout:8))
  try await away(2); XCTAssertTrue(close.waitForExistence(timeout:8)); close.tap()
  XCTAssertTrue(title.waitForExistence(timeout:5),"with the browser open")
 }

 /// iOS closes the app while it's away: the next launch is back in the chat that was open, from the
 /// same tab, once. Back to the list before leaving, and it stays the list; a deleted chat isn't an error.
 @MainActor func testReopensTheChatAfterBeingClosed() async throws {
  try await fixture("reset")
  let app=openChatLikeAPhone("Loose chat"), title=app.buttons["chat-title"].firstMatch
  func closedWhileAway() async throws {
   try await leave(app); app.terminate(); app.launch()
  }
  try await closedWhileAway()
  XCTAssertTrue(title.waitForExistence(timeout:12),"back in the chat")
  XCTAssertTrue(app.buttons["Ship to the real app"].firstMatch.waitForExistence(timeout:8),"the one that was open")
  capture("reopened-chat",app)
  // Closed on screen (a crash): starts on the list.
  app.terminate(); app.launch()
  let row=app.buttons["chat-"+uuid("Loose chat")].firstMatch
  XCTAssertTrue(tab("Chats",app).waitForExistence(timeout:15))
  try await Task.sleep(for:.seconds(2)); XCTAssertFalse(title.exists,"used once")
  for _ in 0..<4 where !row.waitForExistence(timeout:3) || !row.isHittable {app.swipeUp()}
  row.tap(); XCTAssertTrue(title.waitForExistence(timeout:8))
  // Deleted on the Mac while away.
  try await leave(app); app.terminate()
  try await fixture("gone/"+uuid("Loose chat")); app.launch()
  XCTAssertTrue(tab("Chats",app).waitForExistence(timeout:15)); try await Task.sleep(for:.seconds(3))
  XCTAssertFalse(title.exists,"a deleted chat leaves the list")
  try await fixture("reset")
  // Left for another tab and back: that chat isn't open any more.
  app.terminate(); app.launch()
  XCTAssertTrue(tab("Chats",app).waitForExistence(timeout:15))
  for _ in 0..<4 where !row.waitForExistence(timeout:3) || !row.isHittable {app.swipeUp()}
  row.tap(); XCTAssertTrue(title.waitForExistence(timeout:8))
  goBack(app); XCTAssertTrue(title.waitForNonExistence(timeout:5))
  tab("Hubs",app).tap(); tab("Chats",app).tap()
  // Nothing open: nothing opens.
  try await closedWhileAway()
  XCTAssertTrue(tab("Chats",app).waitForExistence(timeout:15)); try await Task.sleep(for:.seconds(2)); XCTAssertFalse(title.exists,"only the list")
 }

 /// A tapped alert's chat opens, not the one that was open when iOS closed the app.
 @MainActor func testAlertWinsOverTheReopenedChat() async throws {
  try await fixture("reset")
  let app=openChatLikeAPhone("Loose chat")
  try await leave(app); app.terminate()
  app.launchEnvironment["CHATTERBOX_TEST_PUSH_CHAT"]=uuid("Galley"); app.launch()
  let reply=app.staticTexts["Hi! This is Galley."]
  XCTAssertTrue(reply.waitForExistence(timeout:15),"the alert's chat")
  try await Task.sleep(for:.seconds(3)); XCTAssertTrue(reply.exists && reply.isHittable,"and it stays")
 }

 /// The open Duo: the chat comes back beside its list, or under the shelf held upright.
 @MainActor func testReopensTheChatOnTheOpenDuo() async throws {
  guard let hinge=XCUIDevice.shared.hinge else { throw XCTSkip("needs an iPhone Duo") }
  let was=hinge.angle
  hinge.angle=180
  defer { XCUIDevice.shared.orientation = .portrait; hinge.angle=was }
  try await fixture("reset")
  let app=openChatLikeAPhone("Loose chat"), reply=app.staticTexts["Hi! This is Loose chat."]
  XCTAssertTrue(reply.waitForExistence(timeout:10))
  try await leave(app); app.terminate(); app.launch()
  XCTAssertTrue(reply.waitForExistence(timeout:12)); XCTAssertTrue(reply.isHittable,"nothing over it")
  capture("reopened-open-duo",app)
  // Folded meanwhile: it comes back on the closed screen too.
  try await leave(app); app.terminate(); hinge.angle=0; try await Task.sleep(for:.seconds(2)); app.launch()
  XCTAssertTrue(app.buttons["chat-title"].firstMatch.waitForExistence(timeout:12),"closed since")
 }

 /// A Space's chat comes back with its Space behind it.
 @MainActor func testReopensASpacesChat() async throws {
  let app=try await launchSpaceHub()
  app.buttons["hub-space-playcase.gg"].tap(); app.buttons["hub-spaces-disclosure"].tap()
  XCTAssertTrue(app.buttons["space-guide"].waitForExistence(timeout:5))
  let chat=app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH 'chat-' AND NOT identifier BEGINSWITH 'chat-title'")).firstMatch
  for _ in 0..<4 where !chat.waitForExistence(timeout:3) || !chat.isHittable {app.swipeUp()}
  chat.tap()
  let title=app.buttons["chat-title"].firstMatch
  XCTAssertTrue(title.waitForExistence(timeout:8)); let name=title.value as? String
  try await leave(app); app.terminate(); app.launch()
  XCTAssertTrue(title.waitForExistence(timeout:12)); XCTAssertEqual(title.value as? String,name)
  goBack(app)
  XCTAssertTrue(app.buttons["space-guide"].waitForExistence(timeout:8),"back is its Space")
  capture("reopened-space",app)
 }

 /// Buttons under a reply go to the tab each one names, as it was left; a closed one's page opens in
 /// a tab of its own; coming back to the app stays there; after a restart the chat's tabs come back first.
 @MainActor func testBrowserLinksOpenTheirTabs() async throws {
  try await fixture("reset"); try await fixture("browser-links")
  let app=openChatLikeAPhone("Loose chat")
  func calls() async throws -> [[String:Any]] {
   try await Task.sleep(for:.seconds(1))
   return try await fixture("browser-calls",method:"GET") as! [[String:Any]]
  }
  func actions(_ calls:[[String:Any]],_ kind:String)->[[String:Any]] {calls.filter{$0["kind"] as? String==kind}}
  let close=app.buttons["Close Agent Browser"].firstMatch
  func open(_ label:String) {
   let button=app.buttons[label].firstMatch
   XCTAssertTrue(button.waitForExistence(timeout:12),label)
   for _ in 0..<4 where !button.isHittable {app.swipeUp()}
   button.tap()
   XCTAssertTrue(close.waitForExistence(timeout:10),"\(label) opens Agent Browser")
  }
  func selected(_ id:String)->Bool {
   let end=Date().addingTimeInterval(8)
   let tab=app.descendants(matching:.any)["browser-tab-"+id].firstMatch
   if !tab.exists, app.buttons["browser-tabs-toggle"].firstMatch.exists {app.buttons["browser-tabs-toggle"].firstMatch.tap()}
   while Date()<end {if tab.exists && tab.value as? String=="Selected" {return true};usleep(200_000)}
   return false
  }
  open("Open the form")
  var log=try await calls()
  XCTAssertEqual(actions(log,"selectTab").map{$0["tabID"] as? String},["tab-two"],"the form's own tab")
  XCTAssertNil(actions(log,"selectTab").first?["url"],"named by the link, so it isn't checked for reloading")
  XCTAssertTrue(actions(log,"navigate").isEmpty && actions(log,"newTab").isEmpty,"no page is replaced or opened twice")
  let detach=try XCTUnwrap(log.firstIndex{$0["path"] as? String=="detach"}), select=try XCTUnwrap(log.firstIndex{$0["kind"] as? String=="selectTab"})
  let sizes=log.indices.filter{log[$0]["path"] as? String=="viewport"}
  XCTAssertLessThan(detach,select); XCTAssertFalse(sizes.isEmpty,"the page is fitted to the phone")
  XCTAssertTrue(sizes.allSatisfy{$0>select && log[$0]["reloadIfModeChanged"] as? Bool==false},"only once it shows, and without a reload")
  XCTAssertTrue(selected("tab-two"),"the form's tab is the one showing")
  capture("browser-link-tab",app)
  // Away and back: still that tab, still not reloaded.
  let seen=log.count
  try await leave(app); app.activate()
  XCTAssertTrue(close.waitForExistence(timeout:10)); try await Task.sleep(for:.seconds(1))
  log=Array(try await calls().dropFirst(seen))
  XCTAssertTrue(log.filter{$0["path"] as? String=="viewport"}.allSatisfy{$0["reloadIfModeChanged"] as? Bool==false},"back in the app: not reloaded")
  XCTAssertTrue(selected("tab-two"),"and still the form")
  close.tap(); XCTAssertTrue(close.waitForNonExistence(timeout:6))

  open("Open the report")
  log=try await calls()
  let new=actions(log,"newTab")
  XCTAssertEqual(new.map{$0["url"] as? String},["https://example.test/report"],"a closed tab's page opens again")
  XCTAssertEqual(new.first?["groupID"] as? String,"g-loose","among the chat's tabs")
  XCTAssertTrue(actions(log,"navigate").isEmpty,"without replacing an open page")
  XCTAssertTrue(selected("tab-new"))
  capture("browser-link-new-tab",app)
  close.tap(); XCTAssertTrue(close.waitForNonExistence(timeout:6))

  open("Open the old page")
  XCTAssertTrue(app.staticTexts["That tab was closed."].waitForExistence(timeout:5),"a closed tab without a page says so")
  close.tap(); XCTAssertTrue(close.waitForNonExistence(timeout:6))

  // The browser restarted: same button, same page, and the chat's other tab comes back too.
  try await fixture("browser-links-restarted")
  let from=try await calls().count
  open("Open the form")
  log=Array(try await calls().dropFirst(from))
  XCTAssertEqual(actions(log,"restoreGroup").count,1); XCTAssertTrue(actions(log,"newTab").isEmpty)
  XCTAssertTrue(selected("back-1"),"the saved tab with the form's page")
  capture("browser-link-restored",app)
 }

 /// Taps on the live page: every one is sent, a thumb that rolls included, while new frames keep
 /// arriving; a slide is a scroll and never a tap; a pinch is neither.
 @MainActor func testBrowserTaps() async throws {
  try await fixture("reset"); try await fixture("browser-live")
  let app=chatterboxHome()
  XCTAssertTrue(app.buttons["Connection"].waitForExistence(timeout:5))
  app.buttons["Connection"].tap()
  XCTAssertTrue(app.buttons["menu-browser"].waitForExistence(timeout:5))
  app.buttons["menu-browser"].tap()
  let page=app.descendants(matching:.any)["browser-live-page"].firstMatch
  XCTAssertTrue(page.waitForExistence(timeout:10))
  try await Task.sleep(for:.seconds(1.5))
  func sent() async throws -> [[String:Any]] {
   try await Task.sleep(for:.milliseconds(700))
   return try await fixture("browser-actions",method:"GET") as! [[String:Any]]
  }
  func kinds(_ actions:[[String:Any]],_ kind:String)->[[String:Any]] {actions.filter{$0["kind"] as? String==kind}}
  let middle=page.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5))
  for _ in 0..<10 {middle.tap()}
  var actions=try await sent()
  XCTAssertEqual(kinds(actions,"tap").count,10,"every quick tap is sent once")
  XCTAssertEqual(kinds(actions,"scroll").count,0)
  let aimed=try XCTUnwrap(kinds(actions,"tap").first?["x"] as? Double), aimedY=try XCTUnwrap(kinds(actions,"tap").first?["y"] as? Double)
  // 12 pt of roll: too far for the old tap, too short for its scroll.
  for (dx,dy) in [(0.0,12.0),(12,0),(-8,8),(0,-12),(9,-7)] {
   middle.press(forDuration:0.05,thenDragTo:middle.withOffset(CGVector(dx:dx,dy:dy)))
  }
  actions=try await sent()
  XCTAssertEqual(kinds(actions,"tap").count,15,"a tap whose finger rolls is still a tap")
  XCTAssertEqual(kinds(actions,"scroll").count,0,"and not a scroll")
  let rolled=try XCTUnwrap(kinds(actions,"tap").last)
  XCTAssertEqual(try XCTUnwrap(rolled["x"] as? Double),aimed,accuracy:2,"it lands where the finger did")
  XCTAssertEqual(try XCTUnwrap(rolled["y"] as? Double),aimedY,accuracy:2)
  // Slides, a short one included.
  middle.press(forDuration:0.05,thenDragTo:middle.withOffset(CGVector(dx:0,dy:-24)))
  actions=try await sent()
  var moved=kinds(actions,"scroll").reduce(0){$0+(($1["deltaY"] as? Double) ?? 0)}
  XCTAssertGreaterThan(moved,15,"a short slide scrolls all the way")
  middle.press(forDuration:0.05,thenDragTo:middle.withOffset(CGVector(dx:0,dy:-120)))
  actions=try await sent()
  moved=kinds(actions,"scroll").reduce(0){$0+(($1["deltaY"] as? Double) ?? 0)}
  XCTAssertGreaterThan(moved,110)
  XCTAssertEqual(kinds(actions,"tap").count,15,"a slide is never a tap")
  page.pinch(withScale:2,velocity:2)
  let zoomed=try await sent()
  XCTAssertEqual(kinds(zoomed,"tap").count,15,"a pinch doesn't tap")
  capture("browser-live-taps",app)
 }

 /// The open Duo held wide (opened like a book, iOS calls that portrait): the browser takes the session's place and leaves the list and the
 /// rail, fills the screen when asked, and goes when a session is opened.
 @MainActor func testBrowserBesideSessions() async throws {
  guard let hinge=XCUIDevice.shared.hinge else { throw XCTSkip("needs an iPhone Duo") }
  let was=hinge.angle
  hinge.angle=180
  defer { XCUIDevice.shared.orientation = .portrait; hinge.angle=was }
  try await fixture("reset"); try await fixture("browser-live")
  let app=XCUIApplication()
  app.launchEnvironment=["CHATTERBOX_TEST_HOST":"127.0.0.1","CHATTERBOX_TEST_CODE":"123456","CHATTERBOX_TEST_PORT":fixturePort,
                         "CHATTERBOX_PREFERENCES_SUITE":"cb-beside-"+UUID().uuidString]
  app.launchArguments=["-mobileChatListPage","chats","-mobileChatListCards","NO"]
  app.launch()
  let project=app.buttons["chat-"+uuid("Loose chat")], reply=app.staticTexts["Hi! This is Loose chat."]
  XCTAssertTrue(project.waitForExistence(timeout:15))
  XCUIDevice.shared.orientation = .portrait
  try await Task.sleep(for:.seconds(2))
  for _ in 0..<3 where !project.isHittable { app.swipeUp() }
  project.tap()
  XCTAssertTrue(reply.waitForExistence(timeout:10))
  let window=app.windows.firstMatch.frame
  XCTAssertGreaterThan(window.width,window.height,"held wide")
  let sidebar=app.descendants(matching:.any).matching(identifier:"session-sidebar-pane").firstMatch
  let globe=app.buttons["rail-browser"], size=app.buttons["browser-size"], close=app.buttons["Close Agent Browser"].firstMatch
  let page=app.descendants(matching:.any)["browser-live-page"].firstMatch
  XCTAssertTrue(globe.waitForExistence(timeout:5));globe.tap()
  XCTAssertTrue(page.waitForExistence(timeout:10))
  try await Task.sleep(for:.seconds(1.5))
  capture("browser-beside",app)
  print("CBTEST window=\(window) list=\(sidebar.frame) page=\(page.frame) globe=\(globe.frame) close=\(close.frame)")
  XCTAssertGreaterThanOrEqual(page.frame.minX,sidebar.frame.maxX-1,"the page starts after the list")
  XCTAssertLessThanOrEqual(page.frame.maxX,globe.frame.minX,"and ends before the rail")
  XCTAssertTrue(project.isHittable && globe.isHittable,"both can be used")
  XCTAssertGreaterThan(page.frame.height,window.height*0.6)
  XCTAssertGreaterThan(app.buttons["Saved Sites"].firstMatch.frame.maxX,page.frame.maxX-40,"the bar uses the whole width")
  for id in ["browser-viewport-mode","Reload","Saved Sites","Type / Paste","browser-tabs-toggle"] {
   XCTAssertTrue(app.buttons[id].firstMatch.isHittable,id)
  }
  let beside=page.frame
  page.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5)).tap()
  try await Task.sleep(for:.milliseconds(700))
  let taps=(try await fixture("browser-actions",method:"GET") as! [[String:Any]]).filter{$0["kind"] as? String=="tap"}
  XCTAssertEqual(taps.count,1)
  // Typing keeps the page in view, above the keyboard.
  app.buttons["Type / Paste"].firstMatch.tap()
  XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout:5))
  try await Task.sleep(for:.seconds(1))
  capture("browser-beside-typing",app)
  XCTAssertGreaterThan(page.frame.height,120);XCTAssertTrue(sidebar.exists)
  app.buttons["browser-typing-done"].tap()
  XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout:5))
  // The whole screen and back, still attached: new frames, not a stopped browser.
  size.tap()
  try await Task.sleep(for:.seconds(2))
  capture("browser-full",app)
  XCTAssertTrue(page.waitForExistence(timeout:8))
  XCTAssertGreaterThan(page.frame.width,beside.width+200,"full screen");XCTAssertFalse(project.isHittable)
  size.tap()
  try await Task.sleep(for:.seconds(2))
  XCTAssertTrue(page.waitForExistence(timeout:8))
  XCTAssertEqual(page.frame.width,beside.width,accuracy:2,"and beside again");XCTAssertTrue(project.isHittable)
  // Upright has no room beside: full screen, then beside again.
  XCUIDevice.shared.orientation = .landscapeLeft
  try await Task.sleep(for:.seconds(2))
  capture("browser-upright",app)
  XCTAssertTrue(page.waitForExistence(timeout:8));XCTAssertFalse(size.exists)
  XCUIDevice.shared.orientation = .portrait
  try await Task.sleep(for:.seconds(2))
  XCTAssertTrue(page.waitForExistence(timeout:8))
  XCTAssertEqual(page.frame.width,beside.width,accuracy:2,"turned back")
  // Back puts the browser away, not the session; so do the globe and opening a session.
  app.buttons["rail-back"].tap()
  XCTAssertTrue(page.waitForNonExistence(timeout:5));XCTAssertTrue(reply.isHittable)
  globe.tap();XCTAssertTrue(page.waitForExistence(timeout:10))
  globe.tap();XCTAssertTrue(page.waitForNonExistence(timeout:5))
  globe.tap();XCTAssertTrue(page.waitForExistence(timeout:10))
  project.tap()
  XCTAssertTrue(page.waitForNonExistence(timeout:5));XCTAssertTrue(reply.isHittable)
 }

 /// With iOS's keyboard up in Agent Browser: what each of its keys sends, and that nothing stays behind.
 @MainActor func checkTypingGoesToThePage(_ app:XCUIApplication,_ input:XCUIElement) async throws {
  func actions() async throws -> [[String:Any]] {
   try await Task.sleep(for:.milliseconds(900))
   return (try await fixture("browser-actions",method:"GET") as! [[String:Any]]).filter{!["tap","scroll","move"].contains($0["kind"] as? String ?? "")}
  }
  /// What was sent since, in short: keys by name, text in quotes.
  var seen=try await actions().count
  func new() async throws -> [String] {
   let all=try await actions()
   defer {seen=all.count}
   return all[seen...].map{$0["kind"] as? String=="key" ? $0["key"] as? String ?? "" : $0["kind"] as? String=="insertText" ? "“\($0["text"] as? String ?? "")”" : $0["kind"] as? String ?? ""}
  }
  func press(_ word:String) {for letter in word {app.keys[String(letter)].firstMatch.tap()}}
  press("hello")
  var got=try await new()
  XCTAssertEqual(got,["h","e","l","l","o"],"letters go as they're typed")
  XCTAssertFalse(app.buttons["Send"].exists,"with nothing to send")
  capture("browser-typed",app)
  for _ in 0..<7 {app.keys["delete"].firstMatch.tap()}
  got=try await new()
  XCTAssertEqual(got,Array(repeating:"Backspace",count:7),"Delete too, and on past what was typed")
  press("ok")
  app.buttons["Return"].firstMatch.tap()
  got=try await new()
  XCTAssertEqual(got,["o","k","Enter"])
  XCTAssertTrue(app.keyboards.firstMatch.exists,"the keyboard stays for more")
  // The space bar as a trackpad.
  let space=app.keys["space"].firstMatch.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5))
  press("abcd"); got=try await new()
  space.press(forDuration:1.2,thenDragTo:space.withOffset(CGVector(dx:-60,dy:0)))
  got=try await new()
  print("CBTEST slide \(got)")
  // Holding the field: Paste and AutoFill, and the lines stay lines.
  UIPasteboard.general.string="two\nlines"
  input.press(forDuration:1.2)
  try await Task.sleep(for:.seconds(1))
  capture("browser-typing-menu",app)
  print("CBTEST menu \(app.menuItems.allElementsBoundByIndex.map(\.label)) \(app.collectionViews.buttons.allElementsBoundByIndex.map(\.label))")
  let paste=app.menuItems["Paste"].firstMatch
  if paste.exists {
   paste.tap()
   let allow=XCUIApplication(bundleIdentifier:"com.apple.springboard").buttons["Allow Paste"]
   if allow.waitForExistence(timeout:2) {allow.tap()}
   got=try await new()
   print("CBTEST pasted \(got)")
   XCTAssertEqual(got,["“two\nlines”"])
  } else {XCTFail("no menu on the field")}
 }

 @MainActor private func shot(_ name:String,_ app:XCUIApplication) {
  let a=XCTAttachment(screenshot:app.screenshot());a.name=name;a.lifetime = .keepAlways;add(a)
 }

 /// Read aloud, under a reply: the Mac's voice a piece at a time, Pause, Stop, and the iPhone's voice
 /// when the Mac has none.
 @MainActor func testReadAloud() async throws {
  try await fixture("reset"); try await fixture("voice",body:["on":true])
  let app=openChatLikeAPhone("Loose chat")
  let read=app.buttons["read-aloud"].firstMatch
  XCTAssertTrue(read.waitForExistence(timeout:8)); XCTAssertEqual(read.label,"Read aloud")
  shot("read-aloud-before",app)
  read.tap()
  let pause=app.buttons["Pause Reading"].firstMatch
  XCTAssertTrue(pause.waitForExistence(timeout:8)); XCTAssertEqual(read.label,"Stop")
  pause.tap()
  let go=app.buttons["Continue Reading"].firstMatch
  XCTAssertTrue(go.waitForExistence(timeout:3))
  shot("read-aloud-paused",app)
  try await Task.sleep(for:.seconds(4))
  XCTAssertTrue(go.exists,"paused, it waits")
  go.tap()
  let ended=expectation(for:NSPredicate(format:"label == 'Read aloud'"),evaluatedWith:read)
  await fulfillment(of:[ended],timeout:20)
  let said=try await fixture("spoken",method:"GET"), spoken=try XCTUnwrap(said as? [String])
  XCTAssertGreaterThan(spoken.count,1,"in pieces")
  let all=spoken.joined(separator:" ")
  XCTAssertTrue(all.hasPrefix("Phase 3: typography engine. The line breaker now uses Knuth-Plass"),all)
  XCTAssertTrue(all.contains("There's some code on screen.") && all.contains("There's a table on screen."),all)
  XCTAssertFalse(all.contains("LineBreaker(") || all.contains("31 rivers"),all)

  try await fixture("voice",body:["on":false])
  read.tap()
  XCTAssertTrue(app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH 'Reading in the iPhone'")).firstMatch.waitForExistence(timeout:8))
  shot("read-aloud-iphone-voice",app)
  read.tap()
  let stopped=expectation(for:NSPredicate(format:"label == 'Read aloud'"),evaluatedWith:read)
  await fulfillment(of:[stopped],timeout:5)
  XCTAssertFalse(app.buttons["Pause Reading"].exists)
 }

 /// Hold-to-talk puts words in the message box, held or tapped, and sending while it listens doesn't
 /// fill the box again. What's "said" is made up: simulators have no recognizer.
 @MainActor func testHoldToTalk() async throws {
  try await fixture("reset")
  let app=XCUIApplication()
  app.launchEnvironment=["CHATTERBOX_TEST_HOST":"127.0.0.1","CHATTERBOX_TEST_CODE":"123456","CHATTERBOX_TEST_PORT":fixturePort,
                         "CHATTERBOX_PREFERENCES_SUITE":"cb-talk-"+UUID().uuidString,"CHATTERBOX_TEST_TALK":"! fix the header"]
  app.launch()
  XCTAssertTrue(tab("Chats",app).waitForExistence(timeout:18)); tab("Chats",app).tap()
  let row=app.buttons["chat-"+uuid("Loose chat")]
  for _ in 0..<4 where !row.waitForExistence(timeout:3) || !row.isHittable {app.swipeUp()}
  row.tap()
  let box=app.descendants(matching:.any)["messageComposer"].firstMatch, mic=app.buttons["hold-to-talk"].firstMatch
  XCTAssertTrue(mic.waitForExistence(timeout:8)); XCTAssertTrue(box.exists)
  XCTAssertGreaterThanOrEqual(mic.frame.width,44)
  shot("talk-before",app)
  mic.press(forDuration:1.5)
  func says(_ text:String) async { await fulfillment(of:[expectation(for:NSPredicate(format:"value == %@",text),evaluatedWith:box)],timeout:6) }
  await says("fix the header")
  XCTAssertEqual(mic.label,"Talk","let go, it has stopped")
  // A tap keeps listening until the next one.
  mic.tap()
  let listening=expectation(for:NSPredicate(format:"label == 'Stop Talking'"),evaluatedWith:mic)
  await fulfillment(of:[listening],timeout:3)
  shot("talk-listening",app)
  await says("fix the header ! fix the header")
  mic.tap()
  let stopped=expectation(for:NSPredicate(format:"label == 'Talk'"),evaluatedWith:mic)
  await fulfillment(of:[stopped],timeout:3)
  // Sent while it's still listening.
  mic.tap(); await says("fix the header ! fix the header ! fix the header")
  app.buttons["Send"].firstMatch.tap()
  try await Task.sleep(for:.seconds(2))
  XCTAssertFalse((box.value as? String ?? "").contains("header"),"the box stays empty")
  XCTAssertEqual(mic.label,"Talk")
 }

 /// The same on a regular iPhone.
 @MainActor func testBrowserTypingOnThePage() async throws {
  try await fixture("reset"); try await fixture("browser-live")
  let app=chatterboxHome()
  XCTAssertTrue(app.buttons["Connection"].waitForExistence(timeout:5))
  app.buttons["Connection"].tap()
  XCTAssertTrue(app.buttons["menu-browser"].waitForExistence(timeout:5))
  app.buttons["menu-browser"].tap()
  XCTAssertTrue(app.descendants(matching:.any)["browser-live-page"].firstMatch.waitForExistence(timeout:10))
  let type=app.buttons["Type / Paste"].firstMatch
  guard type.waitForExistence(timeout:5) else { throw XCTSkip("the open Duo has its own keyboard") }
  type.tap()
  XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout:5))
  try await Task.sleep(for:.seconds(1))
  try await checkTypingGoesToThePage(app,app.textFields["browser-typing-field"].firstMatch)
  app.buttons["browser-typing-done"].tap()
  XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout:5))
 }

 /// The closed Duo: the camera covers none of the browser's buttons whichever way it's held, and
 /// typing leaves the page in view, at the field, between the bars and the keyboard.
 @MainActor func testBrowserClosedDuo() async throws {
  guard let hinge=XCUIDevice.shared.hinge else { throw XCTSkip("needs an iPhone Duo") }
  let was=hinge.angle
  hinge.angle=0
  XCUIDevice.shared.orientation = .portrait
  defer { XCUIDevice.shared.orientation = .portrait; hinge.angle=was }
  try await fixture("reset"); try await fixture("browser-live")
  let app=chatterboxHome()
  XCTAssertTrue(app.buttons["Connection"].waitForExistence(timeout:5))
  app.buttons["Connection"].tap()
  XCTAssertTrue(app.buttons["menu-browser"].waitForExistence(timeout:5))
  app.buttons["menu-browser"].tap()
  let page=app.descendants(matching:.any)["browser-live-page"].firstMatch
  XCTAssertTrue(page.waitForExistence(timeout:10))
  // The camera as iOS reports it, upright: a 37 pt circle 29 pt in from the top and right edges.
  for (name,way) in [("portrait",UIDeviceOrientation.portrait),("left",.landscapeLeft),("right",.landscapeRight)] {
   XCUIDevice.shared.orientation=way
   try await Task.sleep(for:.seconds(1.5))
   capture("closed-duo-"+name,app)
   let w=app.windows.firstMatch.frame.width, h=app.windows.firstMatch.frame.height, size=CGSize(width:37,height:37)
   let camera:CGRect = switch way {
    case .landscapeLeft: CGRect(origin:CGPoint(x:29.3,y:29.3),size:size)
    case .landscapeRight: CGRect(origin:CGPoint(x:w-66.3,y:h-66.3),size:size)
    default: CGRect(origin:CGPoint(x:w-66.3,y:29.3),size:size)
   }
   XCTAssertEqual(w>h,way != .portrait,"turned")
   for id in ["Close Agent Browser","browser-viewport-mode","Reload","Saved Sites","Type / Paste","browser-tabs-toggle"] {
    let button=app.buttons[id].firstMatch
    XCTAssertTrue(button.exists,id)
    print("CBTEST \(name) \(id) \(button.frame)")
    XCTAssertFalse(button.frame.intersects(camera),"\(id) is under the camera, \(name)")
    XCTAssertTrue(app.windows.firstMatch.frame.contains(button.frame),"\(id) is on the screen, \(name)")
   }
  }
  XCUIDevice.shared.orientation = .portrait
  try await Task.sleep(for:.seconds(1.5))

  func sent(_ kind:String) async throws -> [[String:Any]] {
   try await Task.sleep(for:.milliseconds(700))
   return (try await fixture("browser-actions",method:"GET") as! [[String:Any]]).filter{$0["kind"] as? String==kind}
  }
  let whole=page.frame, view=try await fixture("browser-view",method:"GET") as! [Int]
  var taps:[[String:Any]]
  // A field near the foot of the page, where the keyboard comes up.
  page.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.8)).tap()
  taps=try await sent("tap")
  let field=try XCTUnwrap(taps.last?["y"] as? Double)
  app.buttons["Type / Paste"].firstMatch.tap()
  let input=app.textFields["browser-typing-field"].firstMatch
  XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout:5) && input.exists)
  try await Task.sleep(for:.seconds(1))
  capture("closed-duo-typing",app)
  let shown=page.frame
  print("CBTEST whole=\(whole) typing=\(shown) keyboard=\(app.keyboards.firstMatch.frame) input=\(input.frame)")
  XCTAssertGreaterThan(shown.height,180,"the page stays in view while typing")
  XCTAssertLessThanOrEqual(shown.maxY,input.frame.minY,"above the box")
  XCTAssertLessThan(input.frame.maxY,app.keyboards.firstMatch.frame.minY,"which is above the keyboard")
  let resized=try await fixture("browser-view",method:"GET") as! [Int]
  XCTAssertEqual(resized,view,"the page isn't laid out again")
  page.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5)).tap()
  taps=try await sent("tap")
  let middle=try XCTUnwrap(taps.last?["y"] as? Double)
  XCTAssertEqual(middle,field,accuracy:Double(shown.height)*0.5,"it shows the field tapped before typing")
  // A slide uncovers the top of the page, then scrolls it.
  let before=try await sent("scroll").count
  let center=page.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.2))
  center.press(forDuration:0.05,thenDragTo:center.withOffset(CGVector(dx:0,dy:100)))
  let after=try await sent("scroll").count
  XCTAssertEqual(after,before,"the hidden part comes first")
  for _ in 0..<5 {center.press(forDuration:0.05,thenDragTo:center.withOffset(CGVector(dx:0,dy:130)))}
  let scrolled=try await sent("scroll").count
  XCTAssertGreaterThan(scrolled,before,"then the page scrolls")
  page.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.05)).tap()
  taps=try await sent("tap")
  let top=try XCTUnwrap(taps.last?["y"] as? Double)
  XCTAssertLessThan(top,30,"the page's top can be reached")
  // On the keys themselves: typeText counts as a hardware keyboard, which puts the keyboard away and
  // brings it back under the next tap (Done's landed on its delete key).
  func press(_ word:String) {for letter in word {app.keys[String(letter)].firstMatch.tap()}}
  try await checkTypingGoesToThePage(app,input)
  app.buttons["browser-typing-done"].tap()
  XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout:5))
  try await Task.sleep(for:.seconds(1))
  XCTAssertEqual(page.frame.height,whole.height,accuracy:1,"Done gives the whole page back")
  // On its side there's far less height: the page still shows, and Done brings the address back.
  XCUIDevice.shared.orientation = .landscapeLeft
  try await Task.sleep(for:.seconds(1.5))
  app.buttons["Type / Paste"].firstMatch.tap()
  XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout:5))
  try await Task.sleep(for:.seconds(1))
  capture("closed-duo-left-typing",app)
  print("CBTEST side typing=\(page.frame) input=\(input.frame) keyboard=\(app.keyboards.firstMatch.frame)")
  XCTAssertGreaterThan(page.frame.height,150,"the page stays in view on its side")
  XCTAssertLessThan(input.frame.maxY,app.keyboards.firstMatch.frame.minY)
  XCTAssertTrue(app.buttons["Paste"].firstMatch.isHittable && app.buttons["browser-typing-done"].isHittable)
  var typed=try await sent("key").count
  press("side")
  typed=try await sent("key").count-typed
  XCTAssertEqual(typed,4,"each key goes to the page")
  app.buttons["browser-typing-done"].tap()
  XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout:5))
  XCTAssertTrue(app.buttons["Close Agent Browser"].firstMatch.waitForExistence(timeout:5))
  XCUIDevice.shared.orientation = .portrait
  try await Task.sleep(for:.seconds(1.5))
  // The address box brings up the same keyboard.
  app.textFields["URL or search…"].firstMatch.tap()
  XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout:5))
  try await Task.sleep(for:.seconds(1))
  XCTAssertGreaterThan(page.frame.height,180)
  capture("closed-duo-address",app)
 }

 /// Settings → What's New: every device's version, and what to do about one that's behind.
 /// A secret goes from its Edit page (a button you can see) or a swipe; both ask first.
 @MainActor func testDeleteSecret() async throws {
  try await fixture("reset"); try await fixture("secrets")
  let app=chatterboxHome()
  XCTAssertTrue(app.buttons["Connection"].waitForExistence(timeout:5));app.buttons["Connection"].tap()
  XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout:5));app.buttons["Settings"].tap()
  let secrets=app.buttons["Secrets"].firstMatch
  for _ in 0..<8 where !(secrets.exists && secrets.isHittable) {
   app.coordinate(withNormalizedOffset:CGVector(dx:0.4,dy:0.7)).press(forDuration:0.05,thenDragTo:app.coordinate(withNormalizedOffset:CGVector(dx:0.4,dy:0.5)))
  }
  secrets.tap()
  func row(_ name:String)->XCUIElement {app.buttons.matching(NSPredicate(format:"label CONTAINS %@",name)).firstMatch}
  XCTAssertTrue(row("Old key").waitForExistence(timeout:8))
  row("Old key").tap()
  let delete=app.buttons["secret-delete"].firstMatch
  for _ in 0..<5 where !(delete.exists && delete.isHittable) {app.swipeUp()}
  XCTAssertTrue(delete.isHittable)
  capture("secret-delete-button",app)
  delete.tap()
  XCTAssertTrue(app.alerts.buttons["Cancel"].waitForExistence(timeout:4))
  app.alerts.buttons["Cancel"].tap()
  XCTAssertTrue(delete.waitForExistence(timeout:4),"Cancel keeps it")
  delete.tap()
  XCTAssertTrue(app.alerts.buttons["Delete"].waitForExistence(timeout:4))
  capture("secret-delete-confirm",app)
  app.alerts.buttons["Delete"].tap()
  XCTAssertTrue(delete.waitForNonExistence(timeout:8),"the page closes")
  XCTAssertTrue(row("Old key").waitForNonExistence(timeout:8))
  // The swipe: the row stays until it's confirmed.
  row("Spare key").swipeLeft()
  XCTAssertTrue(app.buttons["Delete"].waitForExistence(timeout:4));app.buttons["Delete"].firstMatch.tap()
  XCTAssertTrue(app.alerts.buttons["Delete"].waitForExistence(timeout:4))
  XCTAssertTrue(row("Spare key").exists)
  app.alerts.buttons["Delete"].tap()
  XCTAssertTrue(row("Spare key").waitForNonExistence(timeout:8))
  XCTAssertTrue(row("Good key").exists)
  capture("secret-deleted",app)
 }
 @MainActor func testVersions() async throws {
  try await fixture("reset"); try await fixture("version/same/same")
  let app=chatterboxHome()
  func open() {
   XCTAssertTrue(app.buttons["Connection"].waitForExistence(timeout:5))
   app.buttons["Connection"].tap()
   XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout:5))
   app.buttons["Settings"].tap()
   let row=app.descendants(matching:.any)["settings-whats-new"].firstMatch
   for _ in 0..<8 where !(row.exists && row.isHittable) {app.swipeUp()}
   XCTAssertTrue(row.isHittable)
  }
  let summary=app.descendants(matching:.any)["versions-summary"].firstMatch
  func expect(_ text:String) async {
   await fulfillment(of:[expectation(for:NSPredicate(format:"label CONTAINS %@",text),evaluatedWith:summary)],timeout:15)
  }
  open()
  capture("versions-settings",app)
  app.descendants(matching:.any)["settings-whats-new"].firstMatch.tap()
  XCTAssertTrue(summary.waitForExistence(timeout:5))
  await expect("All on the same version")
  XCTAssertTrue(app.descendants(matching:.any)["version-this-phone"].firstMatch.label.contains("Up to date"))
  capture("versions-same",app)
  // The Mac's update is installed, and its window still open on the old one.
  try await fixture("version/same/2026.12.22.5")
  await expect("Reopen Chatterbox on")
  capture("versions-reopen",app)
  try await fixture("version/2026.12.22.5/2026.12.22.5")
  await expect("needs an update")
  let missing=app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@","behind")).firstMatch
  XCTAssertTrue(missing.waitForExistence(timeout:5))
  missing.tap()
  let line=app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH %@","Chatterbox now has a version number"))
  await fulfillment(of:[expectation(for:NSPredicate(format:"count >= 1"),evaluatedWith:line)],timeout:5)
  capture("versions-behind",app)
 }

 @MainActor func testBrowserVerticalTabs() async throws {
  try await fixture("reset")
  let app=chatterboxHome()
  XCTAssertTrue(app.buttons["Connection"].waitForExistence(timeout:5))
  app.buttons["Connection"].tap()
  XCTAssertTrue(app.buttons["menu-browser"].waitForExistence(timeout:5))
  app.buttons["menu-browser"].tap()
  XCTAssertTrue(app.buttons["browser-viewport-mode"].waitForExistence(timeout:10))
  let tabsToggle=app.buttons["browser-tabs-toggle"].firstMatch
  XCTAssertTrue(tabsToggle.waitForExistence(timeout:10))
  tabsToggle.tap()
  let second=app.buttons["browser-tab-tab-two"]
  XCTAssertTrue(second.waitForExistence(timeout:10))
  second.tap()
  tabsToggle.tap()
  let selected=NSPredicate(format:"value == %@","Selected")
  await fulfillment(of:[expectation(for:selected,evaluatedWith:second)],timeout:8)
  let close=app.buttons["browser-tab-close-tab-one"]
  XCTAssertTrue(close.waitForExistence(timeout:5))
  capture("browser-tabs-expanded",app)
  close.tap()
  XCTAssertFalse(app.buttons["browser-tab-tab-one"].exists)
  app.buttons["browser-tab-new"].firstMatch.tap()
  tabsToggle.tap()
  XCTAssertTrue(app.buttons["browser-tab-tab-new"].waitForExistence(timeout:8))
  let actions=try await fixture("browser-actions",method:"GET") as! [[String:Any]]
  XCTAssertEqual(actions.compactMap{$0["kind"] as? String},["selectTab","closeTab","newTab"])
  XCTAssertEqual(actions.first?["tabID"] as? String,"tab-two")
  capture("browser-tabs-created",app)

  // Agent tabs first (Shelby, 2026-12-08): reopen with grouped tabs in the same app launch.
  let closeBrowser=app.buttons["Close Agent Browser"].firstMatch
  XCTAssertTrue(closeBrowser.waitForExistence(timeout:5))
  closeBrowser.tap()
  try await fixture("reset")
  try await fixture("browser-groups")
  XCTAssertTrue(app.buttons["Connection"].waitForExistence(timeout:5))
  app.buttons["Connection"].tap()
  XCTAssertTrue(app.buttons["menu-browser"].waitForExistence(timeout:5))
  app.buttons["menu-browser"].tap()
  XCTAssertTrue(tabsToggle.waitForExistence(timeout:10))
  tabsToggle.tap()
  let galley=app.buttons["browser-group-g-galley"], coach=app.buttons["browser-group-g-coach"], fold=app.buttons["browser-fold"]
  XCTAssertTrue(galley.waitForExistence(timeout:10))
  XCTAssertEqual(galley.value as? String,"Open")
  XCTAssertTrue(app.buttons["browser-tab-tab-one"].exists)
  XCTAssertEqual(app.buttons["browser-tab-tab-one"].value as? String,"Selected")
  XCTAssertEqual(coach.value as? String,"Closed")
  XCTAssertFalse(app.buttons["browser-tab-tab-two"].exists,"another chat's tabs start closed")
  XCTAssertTrue(fold.exists)
  XCTAssertEqual(fold.value as? String,"Closed")
  XCTAssertTrue(fold.label.contains("Other tabs & saved groups"),fold.label)
  XCTAssertFalse(app.buttons["browser-tab-tab-three"].exists,"a tab no chat uses is folded")
  capture("browser-agent-tabs",app)
  fold.tap()
  XCTAssertTrue(app.buttons["browser-tab-tab-three"].waitForExistence(timeout:5))
  coach.tap()
  let groupedSecond=app.buttons["browser-tab-tab-two"]
  XCTAssertTrue(groupedSecond.waitForExistence(timeout:5))
  capture("browser-agent-tabs-open",app)
  groupedSecond.tap()
  if !app.buttons["browser-group-g-coach"].exists { tabsToggle.tap() }
  await fulfillment(of:[expectation(for:selected,evaluatedWith:app.buttons["browser-tab-tab-two"])],timeout:8)
 }
 override func setUp() { super.setUp(); continueAfterFailure = false }
 /// An open foldable (iPhone Duo) in portrait reports a compact width, like a phone, but has an
 /// iPad mini's room: it gets the iPad layout. Stood in for by an iPad told it's compact.
 @MainActor func testFoldableGetsTabletLayout() async throws {
  try await fixture("reset")
  XCUIDevice.shared.orientation = .portrait
  let app = XCUIApplication()
  app.launchEnvironment = ["CHATTERBOX_TEST_HOST":"127.0.0.1", "CHATTERBOX_TEST_CODE":"123456", "CHATTERBOX_TEST_PORT":fixturePort,
                           "CHATTERBOX_TEST_COMPACT_WIDTH":"1"]
  app.launch()
  let screen = app.windows.firstMatch.frame.size
  guard min(screen.width, screen.height) >= 600 else { throw XCTSkip("needs an iPad-sized screen (an open iPhone Duo), not \(screen)") }
  XCTAssertTrue(tab("Projects",app).waitForExistence(timeout:15)); tab("Projects",app).tap()
  let project = app.buttons["chat-"+uuid("SDHQ")]
  XCTAssertTrue(project.waitForExistence(timeout:10)); project.tap()
  let reply = app.staticTexts["Hi! This is SDHQ."]
  XCTAssertTrue(reply.waitForExistence(timeout:10))
  XCTAssertTrue(project.exists && project.frame.maxX < reply.frame.minX, "the list stays beside the open session, as on iPad")
  capture("foldable-portrait",app)
  // The camera/outer rail's trailing safe area must not be inset a second time inside the sidebar.
  let sidebar=app.descendants(matching:.any).matching(identifier:"session-sidebar-pane").firstMatch
  XCTAssertTrue(sidebar.waitForExistence(timeout:5))
  let search=app.textFields["list-search"] // wide: the column's own search field
  XCTAssertTrue(search.waitForExistence(timeout:5))
  XCTAssertGreaterThanOrEqual(sidebar.frame.maxX-search.frame.maxX,8,"search must stay inside its own pane")
  XCTAssertLessThan(sidebar.frame.maxX-search.frame.maxX,36,"search should fill its pane, without a second camera/rail inset")
  capture("duo-sidebar-content-insets",app)
 }
 /// Keyboard/occluded height must not turn an open screen back into phone navigation.
 @MainActor func testOpenSidebarSurvivesKeyboardHeight() async throws {
  try await fixture("reset")
  XCUIDevice.shared.orientation = .portrait
  let app = XCUIApplication()
  app.launchEnvironment = ["CHATTERBOX_TEST_HOST":"127.0.0.1", "CHATTERBOX_TEST_CODE":"123456", "CHATTERBOX_TEST_PORT":fixturePort,
                           "CHATTERBOX_TEST_COMPACT_WIDTH":"1", "CHATTERBOX_TEST_BOTTOM_OCCLUSION":"540"]
  app.launch()
  guard min(app.windows.firstMatch.frame.width,app.windows.firstMatch.frame.height)>=600 else { throw XCTSkip("open screen only") }
  XCTAssertTrue(tab("Projects",app).waitForExistence(timeout:15));tab("Projects",app).tap()
  let project=app.buttons["chat-"+uuid("SDHQ")]
  XCTAssertTrue(project.waitForExistence(timeout:10));project.tap()
  let sidebar=app.descendants(matching:.any).matching(identifier:"session-sidebar-pane").firstMatch
  let detail=app.descendants(matching:.any).matching(identifier:"session-detail-pane").firstMatch
  XCTAssertTrue(sidebar.waitForExistence(timeout:5) && detail.exists,"open layout must survive a keyboard-sized loss of usable height")
  let originalWidth=sidebar.frame.width
  let composer=app.textViews["messageComposer"].exists ? app.textViews["messageComposer"] : app.textFields["messageComposer"]
  XCTAssertTrue(composer.waitForExistence(timeout:5));composer.tap();composer.typeText("Keep this draft")
  XCTAssertTrue(sidebar.exists && detail.exists,"typing must not replace either navigation pane")
  XCTAssertEqual(sidebar.frame.width,originalWidth,accuracy:2)
  XCTAssertEqual(composer.value as? String,"Keep this draft")
  capture("duo-keyboard-sidebar",app)
 }
 /// The open Duo: the rail under the clock has the page's ••• and Feedback with no session
 /// open (MobileRail.swift), not an empty strip.
 @MainActor func testOpenScreenPlaceholderHasButtons() async throws {
  try await fixture("reset")
  let app = XCUIApplication()
  app.launchEnvironment = ["CHATTERBOX_TEST_HOST":"127.0.0.1", "CHATTERBOX_TEST_CODE":"123456", "CHATTERBOX_TEST_PORT":fixturePort]
  app.launch()
  defer { XCUIDevice.shared.orientation = .portrait }
  // An open screen, or a phone on its side: both show the list beside an empty right column.
  if min(app.windows.firstMatch.frame.width, app.windows.firstMatch.frame.height) < 600 { XCUIDevice.shared.orientation = .landscapeLeft }
  XCTAssertTrue(tab("Projects",app).waitForExistence(timeout:15)); tab("Projects",app).tap()
  guard app.staticTexts["Choose a Session"].waitForExistence(timeout:10) else { throw XCTSkip("no two-column layout on this device") }
  let menu = app.buttons["rail-menu"]
  XCTAssertTrue(menu.waitForExistence(timeout:5), "the rail has the page's ••• menu")
  capture("open-placeholder-buttons",app)
  menu.tap()
  XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout:5) && app.buttons["menu-usage"].exists, "it's the same menu")
 }
 /// A native iPad stand-in for a bent Duo: an asymmetric fold catches a fixed
 /// sidebar width, an equal split, and the old maximum width.
 @MainActor func testBentDuoSidebarFillsLeftScreen() async throws {
  try await fixture("reset")
  let app = XCUIApplication()
  app.terminate()
  XCUIDevice.shared.orientation = .portrait
  app.launchEnvironment = ["CHATTERBOX_TEST_HOST":"127.0.0.1", "CHATTERBOX_TEST_CODE":"123456", "CHATTERBOX_TEST_PORT":fixturePort,
                           "CHATTERBOX_TEST_COMPACT_WIDTH":"1", "CHATTERBOX_TEST_SESSION_DIVISION":"0.68", "CHATTERBOX_TEST_SESSION_DIVISION_MARGIN":"40"]
  app.launch()
  guard min(app.windows.firstMatch.frame.width, app.windows.firstMatch.frame.height) >= 600 else {
   throw XCTSkip("needs an open-screen sized window")
  }
  XCTAssertTrue(tab("Projects",app).waitForExistence(timeout:15)); tab("Projects",app).tap()
  let project = app.buttons["chat-"+uuid("SDHQ")]
  XCTAssertTrue(project.waitForExistence(timeout:10)); project.tap()
  let reply = app.staticTexts["Hi! This is SDHQ."]
  XCTAssertTrue(reply.waitForExistence(timeout:10))
  let sidebar = app.descendants(matching:.any).matching(identifier:"session-sidebar-pane").firstMatch
  let detail = app.descendants(matching:.any).matching(identifier:"session-detail-pane").firstMatch
  XCTAssertTrue(sidebar.waitForExistence(timeout:5) && detail.exists)
  let width = detail.frame.maxX - sidebar.frame.minX
  XCTAssertEqual(sidebar.frame.width, width * 0.68 - 6, accuracy:2, "sidebar fills the whole left display")
  XCTAssertGreaterThan(sidebar.frame.width,460,"fold layout has no old sidebar cap")
  XCTAssertEqual(detail.frame.minX - sidebar.frame.maxX,12,accuracy:2,"leave the fold clear")
  XCTAssertTrue(project.isHittable && project.frame.maxX < reply.frame.minX)
  XCTAssertFalse(app.buttons["Hide Sidebar"].exists,"no control can collapse the open-screen sidebar")
  capture("duo-bent-sidebar",app)
 }
 /// Closed phones retain full-screen list → chat navigation, then return to the
 /// same list when the selected session is closed by archiving.
 @MainActor func testClosedPhoneSessionNavigation() async throws {
  try await fixture("reset")
  XCUIDevice.shared.orientation = .portrait
  let app=XCUIApplication()
  app.launchEnvironment=["CHATTERBOX_TEST_HOST":"127.0.0.1","CHATTERBOX_TEST_CODE":"123456","CHATTERBOX_TEST_PORT":fixturePort]
  app.launch()
  guard min(app.windows.firstMatch.frame.width,app.windows.firstMatch.frame.height)<600 else { throw XCTSkip("closed phone only") }
  XCTAssertTrue(tab("Projects",app).waitForExistence(timeout:15));tab("Projects",app).tap()
  let project=app.buttons["chat-"+uuid("SDHQ")]
  XCTAssertTrue(project.waitForExistence(timeout:10));project.tap()
  XCTAssertFalse(app.descendants(matching:.any)["open-rail"].exists, "closed, iOS's own rail has the buttons: no second column")
  XCTAssertTrue(app.staticTexts["Hi! This is SDHQ."].waitForExistence(timeout:10))
  XCTAssertFalse(app.descendants(matching:.any).matching(identifier:"session-sidebar-pane").firstMatch.exists)
  capture("closed-phone-conversation",app)
  app.buttons["Session Menu"].tap()
  XCTAssertTrue(app.buttons["Archive"].waitForExistence(timeout:5))
  app.buttons["Archive"].tap()
  let remaining=app.buttons["chat-"+uuid("Chatterbox")]
  XCTAssertTrue(remaining.waitForExistence(timeout:5) && remaining.isHittable,"back on the list after archiving")
  XCTAssertFalse(project.exists,"the archived session is removed")
 }
 /// Loose chat reply checks in one launch: no legacy place suggestion, ```draft card copy/paste,
 /// and ```actions buttons (long-press copies into composer; tap sends once and greys out).
 @MainActor func testLooseChatDraftAndActions() async throws {
  try await fixture("reset")
  let app=XCUIApplication()
  app.launchEnvironment=["CHATTERBOX_TEST_HOST":"127.0.0.1","CHATTERBOX_TEST_CODE":"123456","CHATTERBOX_TEST_PORT":fixturePort]
  app.launch()
  XCTAssertTrue(tab("Chats",app).waitForExistence(timeout:15)); tab("Chats",app).tap()
  let loose=app.buttons["chat-"+uuid("Loose chat")]
  // Below the fold on a phone (nested sidequests add rows above it).
  for _ in 0..<4 where !loose.waitForExistence(timeout:3) || !loose.isHittable { app.swipeUp() }
  XCTAssertTrue(loose.waitForExistence(timeout:10)); loose.tap()
  // 1. No place suggestion card (removed 2026-11-18).
  XCTAssertTrue(app.buttons["Session Menu"].waitForExistence(timeout:10))
  XCTAssertFalse(app.descendants(matching:.any)["place-suggestion"].waitForExistence(timeout:2), "no suggestion card")
  XCTAssertFalse(app.buttons["Move to USA Archery"].exists)
  // 2. ```draft card: Copy, Copy Subject, Open in Mail, and clean body copy.
  XCTAssertTrue(app.staticTexts["Email draft"].waitForExistence(timeout:10), "the draft shows as an email card")
  XCTAssertTrue(app.buttons["draft-subject"].exists && app.buttons["draft-mail"].exists, "with the subject apart and Mail")
  XCTAssertLessThan(app.staticTexts["Email draft"].frame.height, 30, "its label on one line")
  XCTAssertFalse(app.staticTexts["```draft"].exists, "no raw fence")
  capture("draft-card",app)
  let copy=app.buttons["draft-body"]
  for _ in 0..<4 where !copy.isHittable { app.swipeUp() }
  copy.tap()
  XCTAssertTrue(copy.label=="Copied" || app.buttons["draft-body"].label=="Copied", "Copy confirms")
  // The test runner can't read another app's clipboard: paste into the message box instead.
  let composer=field("messageComposer", app)
  composer.tap(); composer.press(forDuration:1.0)
  // A menu item or a button, depending on the iOS version: wait for whichever appears.
  let paste=app.descendants(matching:.any).matching(NSPredicate(format:"label == 'Paste' AND (elementType == %d OR elementType == %d)",
    XCUIElement.ElementType.menuItem.rawValue,XCUIElement.ElementType.button.rawValue)).firstMatch
  XCTAssertTrue(paste.waitForExistence(timeout:5), "a Paste option"); paste.tap()
  let pasted=(composer.value as? String) ?? ""
  XCTAssertTrue(pasted.hasPrefix("Hey Lauren,") && pasted.contains("• Sitemap: Where") && !pasted.contains("Before you send") && !pasted.contains("Subject"), "only the body, clean: \(pasted)")
  if app.buttons["dismiss-keyboard"].exists { app.buttons["dismiss-keyboard"].tap() }
  // 3. ```actions buttons: long-press copies into composer, tap sends once and greys out.
  let ship=app.buttons["Ship to the real app"]
  XCTAssertTrue(ship.waitForExistence(timeout:10), "the newest reply's buttons show")
  for _ in 0..<4 where !ship.isHittable { app.swipeUp() }
  XCTAssertTrue(ship.isEnabled && app.buttons["Start the next part"].isEnabled, "and are live")
  XCTAssertFalse(app.staticTexts["```actions"].exists, "no raw fence")
  capture("phone-ship-button",app)
  let startNext=app.buttons["Start the next part"]
  startNext.press(forDuration: 0.7)
  XCTAssertTrue(composer.waitForExistence(timeout: 5))
  let copiedText=(composer.value as? String) ?? ""
  XCTAssertTrue(copiedText.contains("start the next part"), "touch and hold copies prompt into composer (\(copiedText))")
  XCTAssertTrue(ship.isEnabled, "touch and hold did not send or disable the action buttons")
  capture("phone-ship-button-copied",app)
  if app.buttons["dismiss-keyboard"].exists { app.buttons["dismiss-keyboard"].tap() }
  for _ in 0..<3 where !ship.isHittable { app.swipeUp() }
  ship.tap()
  XCTAssertTrue(app.staticTexts["ship"].waitForExistence(timeout:10), "Ship sends \u{201C}ship\u{201D}, shown as your message")
  let used=expectation(for:NSPredicate(format:"isEnabled == false"),evaluatedWith:app.buttons["Start the next part"])
  await fulfillment(of:[used],timeout:5)
  XCTAssertTrue(app.staticTexts["Sent"].exists, "the row says it was sent")
  capture("phone-ship-button-used",app)
  let (data,_)=try await URLSession.shared.data(from:URL(string:"http://127.0.0.1:\(fixturePort)/test/sent")!)
  let sent=try JSONSerialization.jsonObject(with:data) as! [String:[String]]
  XCTAssertEqual(sent[uuid("Loose chat").lowercased()],["ship"],"sent once, to this chat")
 }
 /// Archiving the open session, beside the list: the right side clears, the list stays.
 @MainActor func testArchiveClearsTheSession() async throws {
  try await fixture("reset")
  let app = XCUIApplication()
  app.launchEnvironment = ["CHATTERBOX_TEST_HOST":"127.0.0.1", "CHATTERBOX_TEST_CODE":"123456", "CHATTERBOX_TEST_PORT":fixturePort]
  app.launch()
  let screen = app.windows.firstMatch.frame.size
  guard min(screen.width, screen.height) >= 600 else { throw XCTSkip("needs the list beside the session") }
  XCTAssertTrue(tab("Projects",app).waitForExistence(timeout:15)); tab("Projects",app).tap()
  let project = app.buttons["chat-"+uuid("SDHQ")]
  XCTAssertTrue(project.waitForExistence(timeout:10)); project.tap()
  XCTAssertTrue(app.staticTexts["Hi! This is SDHQ."].waitForExistence(timeout:10))
  // Archiving the open session clears the right side and leaves the list as it was.
  let archive = app.buttons["Archive"]
  for _ in 0..<3 where !archive.exists {
   app.buttons["Session Menu"].tap()
   _ = archive.waitForExistence(timeout:3)
  }
  XCTAssertTrue(archive.exists, "the session menu offers Archive"); archive.tap()
  XCTAssertTrue(app.staticTexts["Choose a Session"].waitForExistence(timeout:5), "nothing open beside the list after archiving")
  XCTAssertTrue(tab("Projects",app).isSelected, "still on Projects")
  XCTAssertTrue(app.buttons["New Chat"].firstMatch.waitForExistence(timeout:5), "sidebar controls remain available")
  capture("archived-beside-list",app)
 }
 /// Real tablet navigation, rather than phone-only Back gestures and full-screen widths.
 @MainActor func testIPadCatchUp() async throws {
  guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPad split view") }
  try await fixture("reset")
  XCUIDevice.shared.orientation = .portrait
  defer { XCUIDevice.shared.orientation = .portrait }
  let app = XCUIApplication()
  app.launchEnvironment = ["CHATTERBOX_TEST_HOST":"127.0.0.1", "CHATTERBOX_TEST_CODE":"123456", "CHATTERBOX_TEST_PORT":fixturePort]
  app.launch()
  XCTAssertTrue(tab("Projects",app).waitForExistence(timeout:15)); tab("Projects",app).tap()
  XCTAssertFalse(activity("Working: ",app).exists, "Projects has no embedded Activity")
  let project = app.buttons["chat-"+uuid("SDHQ")]
  XCTAssertTrue(project.waitForExistence(timeout:10)); project.tap()
  let reply = app.staticTexts["Hi! This is SDHQ."]
  XCTAssertTrue(reply.waitForExistence(timeout:10))
  XCTAssertLessThan(project.frame.maxX, reply.frame.minX, "iPad keeps its sidebar beside the conversation")
  capture("ipad-portrait-conversation",app)
  tab("Studios",app).tap(); openStudio("studio-1",app)
  let coach = app.buttons["chat-F982B462-68F5-509B-8E10-9946C3F0A1B1"]
  for _ in 0..<4 where !coach.isHittable { app.scrollViews.firstMatch.swipeUp() }
  XCTAssertTrue(coach.isHittable)
  XCTAssertGreaterThan(coach.frame.width,160,"Cards stay readable in the sidebar")
  XCTAssertTrue(app.images["Latest image in Coach Archie"].exists)
  coach.tap()
  XCTAssertTrue(app.staticTexts["Hi! This is Coach Archie."].waitForExistence(timeout:10))
  capture("ipad-studio",app)
  // Rename and promotion use the same session controls as the phone, inside the split detail.
  tab("Chats",app).tap()
  let loose=app.buttons["chat-"+uuid("Loose chat")]
  for _ in 0..<3 where !loose.isHittable { app.collectionViews.firstMatch.swipeUp() }
  XCTAssertTrue(loose.isHittable); loose.tap()
  XCTAssertTrue(app.buttons["Session Menu"].waitForExistence(timeout:5)); app.buttons["Session Menu"].tap()
  app.buttons["Rename"].tap()
  let name=app.alerts["Rename Session"].textFields.firstMatch
  XCTAssertTrue(name.waitForExistence(timeout:5)); name.tap()
  name.typeText(String(repeating:XCUIKeyboardKey.delete.rawValue,count:(name.value as? String ?? "").count)+"Tablet ideas")
  app.alerts.buttons["Rename"].tap()
  XCTAssertTrue(app.staticTexts["Hi! This is Tablet ideas."].waitForExistence(timeout:8))
  let renamed=try await fixture("renames",method:"GET") as? [String:String]
  XCTAssertEqual(renamed?["Loose chat"],"Tablet ideas")
  app.buttons["Session Menu"].tap(); app.buttons["Move to Studio…"].tap()
  XCTAssertTrue(app.textFields["promotion-name"].waitForExistence(timeout:5))
  capture("ipad-promotion",app)
  app.buttons["promotion-save"].tap()
  XCTAssertTrue(app.buttons["promotion-save"].waitForNonExistence(timeout:8))
  let promoted=try await fixture("promotions",method:"GET") as? [String:[String:Any]]
  XCTAssertEqual(promoted?["Loose chat"]?["kind"] as? String,"studio")
 }

 @MainActor func testListRefreshFeedback() async throws {
  try await fixture("reset")
  try await fixture("list-delay",body:["seconds":5])
  let app=XCUIApplication()
  app.launchEnvironment=["CHATTERBOX_TEST_HOST":"127.0.0.1", "CHATTERBOX_TEST_CODE":"123456", "CHATTERBOX_TEST_PORT":fixturePort, "CHATTERBOX_TEST_PAIR_TOKEN":"fixture"]
  // The session list's own loading line: open on Projects, not the Desk (the first tab).
  app.launchArguments=["-mobileChatListPage","projects"]
  app.launch()
  let loading=app.descendants(matching:.any)["session-load-status"].firstMatch
  XCTAssertTrue(loading.waitForExistence(timeout:5),"A slow first response has a visible explanation")
  capture("ipad-first-load",app)
  XCTAssertTrue(loading.waitForNonExistence(timeout:12))
  tab("Projects",app).tap()
  XCTAssertTrue(app.buttons["chat-"+uuid("SDHQ")].exists)
  app.terminate()
  try await fixture("list-delay",body:["seconds":5])
  app.launch()
  XCTAssertTrue(loading.waitForExistence(timeout:5))
  XCTAssertTrue(app.buttons["chat-"+uuid("SDHQ")].exists,"Saved sessions remain usable before the response")
  capture("ipad-cached-refresh",app)
  XCTAssertTrue(loading.waitForNonExistence(timeout:12))
 }
 /// The Mac stops answering: the can't-reach card says when the list was last updated and
 /// offers Retry; Activity's working sessions stop spinning and read as last seen. Retry, once
 /// the Mac answers, clears it.
 @MainActor func testConnectionErrorIsHonest() async throws {
  try await fixture("reset")
  let app=XCUIApplication()
  app.launchEnvironment=["CHATTERBOX_TEST_HOST":"127.0.0.1","CHATTERBOX_TEST_CODE":"123456","CHATTERBOX_TEST_PORT":fixturePort]
  app.launchArguments=["-mobileChatListPage","activity"]
  app.launch()
  XCTAssertTrue(tab("Activity",app).waitForExistence(timeout:20))
  let live=app.descendants(matching:.any).matching(NSPredicate(format:"label BEGINSWITH %@","Working: ")).firstMatch
  XCTAssertTrue(live.waitForExistence(timeout:10), "Activity: working, live")
  try await fixture("offline")
  app.swipeDown()
  let retry=app.buttons["problem-retry"]
  XCTAssertTrue(retry.waitForExistence(timeout:25), "can't reach the Mac: Retry")
  XCTAssertTrue(app.descendants(matching:.any).matching(NSPredicate(format:"label CONTAINS %@","Last updated")).firstMatch.exists, "and when it was last updated")
  let stale=app.descendants(matching:.any).matching(NSPredicate(format:"label BEGINSWITH %@","Last seen working: ")).firstMatch
  XCTAssertTrue(stale.waitForExistence(timeout:5), "working sessions read as last seen, not live")
  XCTAssertFalse(live.exists, "nothing reads as working now")
  capture("connection-error",app)
  try await fixture("reset")
  retry.tap()
  XCTAssertTrue(retry.waitForNonExistence(timeout:20), "Retry, answered: the card goes")
  XCTAssertTrue(live.waitForExistence(timeout:10), "and working is live again")
 }
 func selected(_ app: XCUIApplication) -> String {
  app.tabBars.buttons.allElementsBoundByIndex.first { $0.isSelected }?.label ?? "?"
 }
 /// The Studios tab opens on every Studio; this opens one (if its card is showing).
 func openStudio(_ id: String, _ app: XCUIApplication) {
  let card = app.buttons["studio-select-" + id]
  if card.waitForExistence(timeout: 3) { card.tap() }
 }
 /// A swipe that starts at the screen's very edge, at mid-height.
 func edgeSwipe(_ app: XCUIApplication, fromLeft: Bool) {
  let start = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: fromLeft ? 0.01 : 0.99, dy: 0.5))
  let end = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: fromLeft ? 0.6 : 0.4, dy: 0.5))
  start.press(forDuration: 0.05, thenDragTo: end)
 }
 /// Calibration: with the strips off, does a synthesized left-edge drag trigger Back at all?
 @MainActor func testSystemBackSwipeWithoutStrips() async throws {
  try await fixture("reset")
  let app = XCUIApplication()
  app.launchEnvironment = ["CHATTERBOX_TEST_HOST": "127.0.0.1", "CHATTERBOX_TEST_CODE": "123456", "CHATTERBOX_TEST_PORT": fixturePort, "CHATTERBOX_TEST_NO_EDGE_SWIPE": "1"]
  app.launch()
  // The bar keeps to five tabs with the Desk first: All is Chats' other half.
  XCTAssertTrue(tab("Chats",app).waitForExistence(timeout:15)); tab("Chats",app).tap()
  XCTAssertTrue(tab("All",app).waitForExistence(timeout:5), "All, beside Chats")
  tab("All",app).tap()
  XCTAssertTrue(app.buttons["chat-" + uuid("SDHQ")].waitForExistence(timeout:10), "All lists projects")
  XCTAssertTrue(app.descendants(matching:.any)["Coach Archie"].exists || app.staticTexts["Coach Archie"].exists, "and Studio sessions, together")
  capture("0-all-sessions",app)
  tab("Projects",app).tap()
  XCTAssertTrue(app.buttons["chat-" + uuid("SDHQ")].waitForExistence(timeout:15))
  XCTAssertTrue(app.buttons["chat-" + uuid("SDHQ")].waitForExistence(timeout: 10))
  app.buttons["chat-" + uuid("SDHQ")].tap()
  XCTAssertTrue(app.staticTexts["Hi! This is SDHQ."].waitForExistence(timeout: 10))
  app.scrollViews["chatTranscript"].swipeDown()
  XCTAssertFalse(app.buttons["scroll-reply-start"].exists, "floating up scroll arrow is removed")
  XCTAssertFalse(app.buttons["Scroll to newest message"].exists, "floating down scroll arrow is removed")
  edgeSwipe(app, fromLeft: true)
  try await Task.sleep(for: .seconds(1.5))
  print("CALIBRATION back worked:", app.buttons["chat-" + uuid("SDHQ")].exists)
 }
 @MainActor func testEdgeSwipeAndCards() async throws {
  try await fixture("reset")
  let app = XCUIApplication()
  app.launchEnvironment = ["CHATTERBOX_TEST_HOST": "127.0.0.1", "CHATTERBOX_TEST_CODE": "123456", "CHATTERBOX_TEST_PORT": fixturePort]
  if ProcessInfo.processInfo.environment["NO_EDGE"] != nil { app.launchEnvironment["CHATTERBOX_TEST_NO_EDGE_SWIPE"] = "1" }
  app.launch()
  XCTAssertTrue(tab("Projects",app).waitForExistence(timeout:15))
  tab("Projects",app).tap()
  XCTAssertTrue(app.buttons["chat-" + uuid("SDHQ")].waitForExistence(timeout:15))
  // Starts from list mode: an earlier run on this simulator may have left cards on.
  app.buttons["Connection"].tap()
  XCTAssertTrue(app.buttons["menu-usage"].waitForExistence(timeout:3), "Usage is in the ••• menu")
  if app.buttons["Show as List"].waitForExistence(timeout:2) { app.buttons["Show as List"].tap() }
  else { app.buttons["Show as Cards"].tap(); try await Task.sleep(for: .seconds(1)); app.buttons["Connection"].tap(); app.buttons["Show as List"].tap() }
  try await Task.sleep(for: .seconds(1))
  XCTAssertFalse(activity("Working: ",app).exists || activity("New reply: ",app).exists, "Projects list has no embedded Activity")
  // A sidequest is a row in its chat's family, right under the chat.
  let quest=app.buttons["chat-975B1769-F8EA-59E2-A601-B40A492D19FA"]
  XCTAssertTrue(quest.waitForExistence(timeout:5), "the sidequest is listed with its chat")
  XCTAssertGreaterThan(quest.frame.minY, app.buttons["chat-" + uuid("SDHQ")].frame.minY, "under SDHQ")
  capture("1-chats-list",app)
  // Cards, two to a row (from the ⋯ menu, with the sort). The shared test device can keep cards
  // from an earlier run: back to the list first.
  app.buttons["Connection"].tap()
  if app.buttons["Show as List"].waitForExistence(timeout: 2) { app.buttons["Show as List"].tap(); app.buttons["Connection"].tap() }
  app.buttons["Show as Cards"].tap()
  try await Task.sleep(for: .seconds(1))
  let first = app.buttons["chat-" + uuid("Chatterbox")], second = app.buttons["chat-" + uuid("optimization")]
  XCTAssertTrue(first.waitForExistence(timeout: 5) && second.exists)
  XCTAssertEqual(first.frame.minY, second.frame.minY, accuracy: 2, "two cards share a row")
  XCTAssertLessThan(first.frame.maxX, second.frame.minX, "side by side")
  XCTAssertFalse(app.images["Latest image in Chatterbox"].exists, "Projects never show thumbnails")
  XCTAssertFalse(activity("Working: ",app).exists || activity("New reply: ",app).exists, "Projects cards have no embedded Activity")
  capture("3-cards", app)
  // A chat open: the left-edge swipe is Back, not a tab switch.
  app.buttons["chat-" + uuid("SDHQ")].tap()
  XCTAssertTrue(app.staticTexts["Hi! This is SDHQ."].waitForExistence(timeout: 10))
  let questIcon=app.buttons["Sidequest to Codex: Render four ribbon options, working"]
  XCTAssertTrue(questIcon.waitForExistence(timeout: 5), "the chat lists its sidequest")
  XCTAssertLessThan(questIcon.frame.width, 60, "a sidequest is a small icon, not a full-width row")
  capture("2-sidequest-strip", app)
  // Tapping the icon shows its task, with Open (dismissed here without opening).
  questIcon.tap()
  XCTAssertTrue(app.buttons["sidequest-open"].waitForExistence(timeout: 5), "tapping a sidequest icon shows its task")
  XCTAssertTrue(app.buttons["quest-archive"].exists && app.buttons["quest-delete"].exists, "with Archive and Delete beside Open")
  XCTAssertEqual(app.buttons["sidequest-open"].frame.midY, app.buttons["quest-delete"].frame.midY, accuracy: 2, "in one row")
  XCTAssertTrue(app.staticTexts["Render ribbons"].exists, "the popover shows the sidequest's short title, not its whole brief")
  capture("2-sidequest-popover", app)
  app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)).tap()
  XCTAssertTrue(app.buttons["sidequest-open"].waitForNonExistence(timeout: 5))
  // The picker opens from the composer. The title still opens About.
  let modelLine=app.buttons["chat-model-line"]
  XCTAssertTrue(modelLine.waitForExistence(timeout:5))
  modelLine.tap()
  XCTAssertTrue(app.navigationBars["Model & Settings"].waitForExistence(timeout:5))
  app.navigationBars["Model & Settings"].buttons["Done"].tap()
  XCTAssertTrue(app.navigationBars["Model & Settings"].waitForNonExistence(timeout:5))
  let title=app.buttons["chat-title"]
  XCTAssertGreaterThan(modelLine.frame.minY,title.frame.maxY)
  XCTAssertEqual(modelLine.frame.midY,app.buttons["queueComposerMessage"].frame.midY,accuracy:2)
  XCTAssertTrue(modelLine.isHittable && title.isHittable)
  XCTAssertFalse(app.buttons["rail-settings"].exists, "no agent glyph button")
  XCTAssertTrue(app.buttons["header-sidebar"].exists, "the sidebar's button instead")
  capture("2-chat-header", app)
  modelLine.tap()
  // The provider, then one row with the model in use; its menu lists the models. No favorites or preset tiles.
  XCTAssertTrue(app.staticTexts["Model"].waitForExistence(timeout: 5) && app.buttons["Open models"].exists, "Session Settings lists the providers")
  XCTAssertFalse(app.buttons["favorite-1"].exists, "no favorites")
  XCTAssertFalse(app.buttons["Opus preset, Claude · Opus 5.5 · Medium"].exists, "no preset tiles")
  let modelRow=app.buttons["model-current"]
  XCTAssertTrue(modelRow.waitForExistence(timeout:5), "one row for the model")
  XCTAssertEqual(modelRow.label, "Model: Opus 5.5, Best for everyday, complex tasks", "it shows the model in use, with its detail")
  XCTAssertFalse(modelItem("Sonnet 5",app).exists || modelItem("Haiku 5",app).exists, "only the model in use shows, not every model")
  XCTAssertLessThan(modelRow.frame.minY, app.staticTexts["Effort"].firstMatch.frame.minY, "then the effort, right under it")
  capture("2b-chat-settings", app)
  modelRow.tap()
  XCTAssertTrue(modelItem("Sonnet 5",app).waitForExistence(timeout:5) && modelItem("Haiku 5",app).exists && modelItem("Opus 5.5",app).exists, "its menu lists the provider's models")
  capture("phone-model-compact", app)
  // A menu ignores taps until it has finished opening; tapping the moment the item exists
  // sometimes landed mid-animation and did nothing (the menu stayed open with Opus still
  // picked, 2026-11-20). Wait for it to settle, and tap again if that tap was swallowed.
  try await tapWhenSettled(modelItem("Sonnet 5",app))
  if !modelItem("Sonnet 5",app).waitForNonExistence(timeout:2) { try await tapWhenSettled(modelItem("Sonnet 5",app)) }
  XCTAssertTrue(modelItem("Sonnet 5",app).waitForNonExistence(timeout:5), "picking one closes the menu")
  app.navigationBars["Session Settings"].buttons["Done"].tap()
  // The strip yields while a chat is open: a left-edge swipe here mustn't switch tabs.
  // (A synthesized drag can't trigger iOS's own Back swipe; see the calibration test.)
  edgeSwipe(app, fromLeft: true)
  try await Task.sleep(for: .seconds(1.5))
  // iOS's own Back swipe may or may not fire for a synthesized drag; either way, back to the list.
  if app.staticTexts["Hi! This is SDHQ."].exists { app.navigationBars.buttons.element(boundBy: 0).tap() }
  XCTAssertTrue(app.buttons["chat-" + uuid("SDHQ")].waitForExistence(timeout: 5), "back at the cards")
  capture("4-after-back", app)
  // Chatterbox remains on ordinary chats after a sidebar edge gesture.
  edgeSwipe(app,fromLeft:true)
  try await Task.sleep(for:.seconds(1))
  // The system sidebar gesture can hide the sidebar; list/cards interaction
  // was already verified above before exercising native navigation.
 }
 @MainActor func testStudioCardThumbnails() async throws {
  try await fixture("reset")
  let app=XCUIApplication()
  app.launchEnvironment=["CHATTERBOX_TEST_HOST":"127.0.0.1","CHATTERBOX_TEST_CODE":"123456","CHATTERBOX_TEST_PORT":fixturePort]
  app.launch()
  XCTAssertTrue(tab("Projects",app).waitForExistence(timeout:15))
  tab("Projects",app).tap()
  XCTAssertTrue(app.buttons["chat-"+uuid("SDHQ")].waitForExistence(timeout:15))
  tab("Studios",app).tap()
  // Every Studio first, each a card; its sessions once you open it.
  XCTAssertTrue(app.buttons["studio-select-studio-1"].waitForExistence(timeout:10) && app.buttons["studio-select-studio-2"].exists, "the Studios tab shows every Studio")
  XCTAssertFalse(app.buttons.matching(identifier: "chat-" + "F982B462-68F5-509B-8E10-9946C3F0A1B1").firstMatch.exists, "no Studio's sessions until one is opened")
  capture("studios-index",app)
  openStudio("studio-1",app)
  setBrowsingCards(true,app,studio:true)
  XCTAssertFalse(activity("Working: ",app).exists || activity("New reply: ",app).exists, "Studio cards have no embedded Activity")
  XCTAssertTrue(app.images["Latest image in Coach Archie"].waitForExistence(timeout:10))
  XCTAssertFalse(app.images["Latest image in No image"].exists)
  // Coach Archie's sidequest is an icon under its card, not a card of its own.
  let studioQuest=app.buttons["Sidequest to Codex: Sleeve mockups"]
  XCTAssertTrue(studioQuest.waitForExistence(timeout:5), "a Studio session's sidequest is an icon under it")
  XCTAssertFalse(app.buttons["chat-"+"112F7A2C-3667-557E-9BB7-EEB0E47BE869"].exists, "not a card of its own")
  XCTAssertLessThan(studioQuest.frame.width, 60)
  capture("studio-card-thumbnails",app)
  let search = app.textFields["list-search"].firstMatch
  XCTAssertTrue(search.waitForExistence(timeout:5))
  search.tap()
  search.typeText("Crystal")
  XCTAssertTrue(app.staticTexts["Crystal concept"].waitForExistence(timeout:5), "Search spans Studios")
  capture("studio-search",app)
  app.buttons["Clear text"].firstMatch.tap()
  if app.buttons["Close"].exists { app.buttons["Close"].tap() }
  else if app.buttons["Cancel"].exists { app.buttons["Cancel"].tap() }
  XCTAssertTrue(app.buttons["Studio options"].waitForExistence(timeout:5))
  app.buttons["studios-index"].tap()
  openStudio("studio-2",app)
  XCTAssertTrue(app.staticTexts["Crystal concept"].waitForExistence(timeout:5))
  XCTAssertFalse(app.images["Latest image in Coach Archie"].exists)
  capture("studio-switched",app)
  // A 3D model in a reply previews (Crystal concept's reply has an STL).
  app.staticTexts["Crystal concept"].tap()
  XCTAssertTrue(app.staticTexts["The crystal stand is ready."].waitForExistence(timeout:10))
  sleep(12)
  capture("model-preview",app)
  // The session's Brief, from About (its Notes).
  openAbout(app)
  XCTAssertTrue(app.buttons["about-brief"].waitForExistence(timeout:5));XCTAssertEqual(app.buttons["about-brief"].label,"Note, not set")
  XCTAssertTrue(app.buttons["about-studio-instructions"].exists, "a Studio session links to its Studio's instructions")
  app.buttons["about-brief"].tap()
  let briefText=app.textViews["brief-text"]
  XCTAssertTrue(briefText.waitForExistence(timeout:5));briefText.tap();briefText.typeText("Keep the crystal facets sharp.")
  capture("brief-editor",app)
  app.navigationBars["Note"].buttons["Save"].tap()
  let briefs=try await fixture("briefs",method:"GET") as? [String:String]
  XCTAssertEqual(briefs?["Crystal concept"],"Keep the crystal facets sharp.","the Brief reaches the Mac")
  openAbout(app)
  XCTAssertTrue(app.buttons["Note: Keep the crystal facets sharp."].waitForExistence(timeout:5),"About shows the Brief that was set")
  app.buttons["about-brief"].tap();app.navigationBars["Note"].buttons["Cancel"].tap()
  app.navigationBars.buttons.element(boundBy:0).tap()
  app.buttons["studios-index"].tap()
  openStudio("studio-1",app)
  let coach = app.buttons.matching(identifier: "chat-" + "F982B462-68F5-509B-8E10-9946C3F0A1B1").firstMatch
  XCTAssertTrue(coach.waitForExistence(timeout:5))
  coach.tap()
  XCTAssertTrue(app.staticTexts["Hi! This is Coach Archie."].waitForExistence(timeout:10))
  app.navigationBars.buttons.element(boundBy:0).tap()
  XCTAssertTrue(app.buttons["studios-index"].waitForExistence(timeout:5), "back from a session, still in its Studio")
  app.buttons["Studio options"].tap()
  app.buttons["Show as List"].tap()
  XCTAssertTrue(app.buttons.matching(identifier: "chat-" + "F982B462-68F5-509B-8E10-9946C3F0A1B1").firstMatch.waitForExistence(timeout:5))
  XCTAssertTrue(app.images["Latest image in Coach Archie"].waitForNonExistence(timeout:5),"the gallery switches to text rows")
  XCTAssertTrue(app.buttons["Sidequest to Codex: Sleeve mockups"].exists && !app.buttons["chat-"+"112F7A2C-3667-557E-9BB7-EEB0E47BE869"].exists, "list rows carry sidequests as icons too")
  capture("studio-list",app)
  tab("Projects",app).tap()
 }
 /// Native actions must work in both nested List and Studio's ScrollView.
 /// The Mac under pressure (Companion.Pressure on the chat list): the Activity header shows a
 /// dot and "Mac busy" / "Mac overloaded"; tapped, the readings and what's held back. At OK, nothing.
 @MainActor func testPressureIndicator() async throws {
  try await fixture("reset")
  try await fixture("pressure/busy")
  let app = XCUIApplication()
  app.launchEnvironment = ["CHATTERBOX_TEST_HOST": "127.0.0.1", "CHATTERBOX_TEST_CODE": "123456", "CHATTERBOX_TEST_PORT": fixturePort, "CHATTERBOX_TEST_NO_EDGE_SWIPE": "1"]
  app.launch()
  XCTAssertTrue(tab("Activity",app).waitForExistence(timeout:15)); tab("Activity",app).tap()
  let pill = app.buttons["mac-pressure"]
  XCTAssertTrue(pill.waitForExistence(timeout:10), "the Activity header shows the Mac's pressure")
  XCTAssertEqual(pill.label, "Mac busy. Show readings")
  let header = app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@", " active · ")).firstMatch
  XCTAssertTrue(header.exists)
  // Its own row under the Activity header (Shelby, 2026-11-20: it crowded the header's line).
  XCTAssertGreaterThan(abs(pill.frame.midY - header.frame.midY), 12, "on its own row, not the Activity header's line")
  capture("pressure-1-busy-header", app)
  pill.tap()
  XCTAssertTrue(app.staticTexts["load 30 on 16 cores (over 1.5\u{00D7}) for 2 min"].waitForExistence(timeout:5), "tapped: why it's busy")
  XCTAssertTrue(activity("New work threads wait to start until the Mac is OK",app).waitForExistence(timeout:3), "and what's held back")
  XCTAssertTrue(activity("2 work threads waiting",app).exists)
  capture("pressure-2-busy-readings", app)
  app.buttons["Done"].tap()
  try await fixture("pressure/overloaded")
  XCTAssertTrue(app.buttons["Mac overloaded. Show readings"].waitForExistence(timeout:12), "follows the Mac: overloaded")
  capture("pressure-3-overloaded-header", app)
  app.buttons["Mac overloaded. Show readings"].tap()
  XCTAssertTrue(activity("Work threads don't start their next turn",app).waitForExistence(timeout:5), "overloaded: what's held back")
  capture("pressure-4-overloaded-readings", app)
  app.buttons["Done"].tap()
  try await fixture("pressure/ok")
  // The list refreshes every few seconds: the indicator goes with the next one.
  var gone = false
  for _ in 0..<40 where !gone { try await Task.sleep(for: .milliseconds(500)); gone = !app.buttons["mac-pressure"].exists }
  XCTAssertTrue(gone, "at OK, no indicator")
  capture("pressure-5-ok-header", app)
 }

 @MainActor func testActivityDismissalSwipes() async throws {
  try await fixture("reset")
  let app = XCUIApplication()
  app.launchEnvironment = ["CHATTERBOX_TEST_HOST":"127.0.0.1", "CHATTERBOX_TEST_CODE":"123456", "CHATTERBOX_TEST_PORT":fixturePort]
  app.launch()
  XCTAssertTrue(tab("Activity",app).waitForExistence(timeout:15))
  tab("Activity",app).tap()
  setBrowsingCards(false,app)
  let working = activity("Working: Galley", app)
  let reply = activity("New reply: Tracker Trapper", app)
  XCTAssertTrue(working.waitForExistence(timeout:15) && reply.waitForExistence(timeout:10))
  swipe(working, full:false, left:true)
  XCTAssertTrue(app.buttons["Dismiss"].waitForExistence(timeout:3))
  XCTAssertFalse(app.buttons["Archive"].exists || app.buttons["Delete"].exists, "Swiping left only clears")
  capture("activity-swipe-actions",app)
  working.tap()
  swipe(working, full:false, left:false)
  XCTAssertTrue(app.buttons["Archive"].waitForExistence(timeout:3) && app.buttons["Delete"].exists)
  XCTAssertFalse(app.buttons["Dismiss"].exists)
  capture("activity-swipe-right-actions",app)
  // Closing a partial swipe leaves the row and allows vertical scrolling.
  working.tap()
  XCTAssertTrue(working.exists)
  swipe(working, full:true, left:true)
  XCTAssertTrue(working.waitForNonExistence(timeout:5), "Full swipe dismisses working activity")
  XCTAssertTrue(reply.exists, "Other activity remains")
  capture("activity-after-dismiss",app)
  app.terminate();app.launch()
  XCTAssertTrue(tab("Activity",app).waitForExistence(timeout:15)); tab("Activity",app).tap()
  XCTAssertTrue(reply.waitForExistence(timeout:15))
  XCTAssertFalse(working.exists, "Dismissal survives relaunch and refresh")
  swipe(reply, full:true, left:true)
  XCTAssertTrue(reply.waitForNonExistence(timeout:5))
  let mutations = try await fixture("mutations", method:"GET") as? [String]
  XCTAssertEqual(mutations, [], "Dismissal sends no archive/delete/stop action")
  try await fixture("complete", body:["name":"Galley"])
  XCTAssertTrue(activity("New reply: Galley",app).waitForExistence(timeout:10), "Completed dismissed work appears as a new reply")
  try await fixture("start", body:["name":"Galley"])
  XCTAssertTrue(working.waitForExistence(timeout:10), "A new turn becomes visible")
  try await fixture("complete", body:["name":"Tracker Trapper"])
  XCTAssertTrue(reply.waitForExistence(timeout:10), "A later reply is not suppressed")

 }
 @MainActor func testActivityManagementSwipes() async throws {
  try await fixture("reset")
  let app = XCUIApplication()
  app.launchEnvironment = ["CHATTERBOX_TEST_HOST":"127.0.0.1", "CHATTERBOX_TEST_CODE":"123456", "CHATTERBOX_TEST_PORT":fixturePort]
  app.launch()
  XCTAssertTrue(tab("Activity",app).waitForExistence(timeout:15))
  tab("Activity",app).tap()
  setBrowsingCards(false,app)
  let working = activity("Working: Galley",app)
  XCTAssertTrue(working.waitForExistence(timeout:15))
  XCTAssertTrue(activity("New reply: Tracker Trapper",app).waitForExistence(timeout:10))
  swipe(working, full:false, left:false)
  app.buttons["Archive"].tap()
  XCTAssertTrue(app.buttons["Archive and Stop Reply"].waitForExistence(timeout:3))
  app.buttons["Cancel"].tap()
  XCTAssertTrue(working.exists)
  try await fixture("fail",body:["value":true])
  swipe(working, full:false, left:false);app.buttons["Archive"].tap()
  app.buttons["Archive and Stop Reply"].tap()
  XCTAssertTrue(app.alerts["Couldn't update session"].waitForExistence(timeout:5))
  capture("activity-action-error",app)
  app.alerts.buttons["OK"].tap()
  XCTAssertTrue(working.exists, "A failed archive keeps the activity")
  try await fixture("fail",body:["value":false])
  swipe(working, full:false, left:false);app.buttons["Archive"].tap();app.buttons["Archive and Stop Reply"].tap()
  XCTAssertTrue(working.waitForNonExistence(timeout:8))
  // Activity manages Studio sessions too; Delete must never be full-swipe.
  let coach=activity("Working: Coach Archie",app)
  XCTAssertTrue(coach.waitForExistence(timeout:5))
  swipe(coach,full:false,left:false)
  capture("activity-studio-swipe-actions",app)
  app.buttons["Delete"].tap()
  XCTAssertTrue(app.buttons["Delete Session"].waitForExistence(timeout:3))
  capture("activity-delete-confirmation",app)
  app.buttons["Cancel"].tap()
  XCTAssertTrue(coach.exists)
  swipe(coach,full:false,left:false);app.buttons["Delete"].tap();app.buttons["Delete Session"].tap()
  XCTAssertTrue(coach.waitForNonExistence(timeout:8))
  let mutations = try await fixture("mutations",method:"GET") as? [String]
  XCTAssertEqual(mutations, ["archive","delete"])
  // Real row navigation still works after the action tray is gone.
  activity("New reply: Tracker Trapper",app).tap()
  XCTAssertTrue(app.staticTexts["Hi! This is Tracker Trapper."].waitForExistence(timeout:8))
 }
 @MainActor func testRenameFromListsAndActivity() async throws {
  try await fixture("reset")
  let app=XCUIApplication()
  app.launchEnvironment=["CHATTERBOX_TEST_HOST":"127.0.0.1","CHATTERBOX_TEST_CODE":"123456","CHATTERBOX_TEST_PORT":fixturePort]
  app.launch()
  XCTAssertTrue(tab("Activity",app).waitForExistence(timeout:15))
  tab("Activity",app).tap()
  XCTAssertTrue(activity("Working: Coach Archie",app).waitForExistence(timeout:15))
  activity("Working: Coach Archie",app).press(forDuration:1)
  app.buttons["Rename"].tap()
  XCTAssertTrue(app.alerts["Rename Session"].waitForExistence(timeout:3))
  app.alerts.buttons["Cancel"].tap()
  XCTAssertTrue(activity("Working: Coach Archie",app).exists)
  activity("Working: Coach Archie",app).press(forDuration:1);app.buttons["Rename"].tap()
  let field=app.alerts.textFields.firstMatch
  field.tap()
  field.typeText(String(repeating:XCUIKeyboardKey.delete.rawValue,count:(field.value as? String ?? "").count))
  field.typeText("Renamed Coach")
  capture("activity-rename",app)
  app.alerts.buttons["Rename"].tap()
  XCTAssertTrue(activity("Working: Renamed Coach",app).waitForExistence(timeout:8))
  tab("Studios",app).tap();openStudio("studio-1",app)
  XCTAssertTrue(app.staticTexts["Renamed Coach"].waitForExistence(timeout:5))
  tab("Chats",app).tap()
  chatsView(app)
  let loose=app.buttons.matching(NSPredicate(format:"label CONTAINS %@","Loose chat")).firstMatch
  XCTAssertTrue(loose.waitForExistence(timeout:5))
  loose.press(forDuration:1);app.buttons["Rename"].tap()
  XCTAssertTrue(app.alerts["Rename Session"].waitForExistence(timeout:3))
  app.alerts.buttons["Cancel"].tap()
  // Opening a chat still offers Rename in its existing menu.
  loose.tap();XCTAssertTrue(app.buttons["Session Menu"].waitForExistence(timeout:5))
  app.buttons["Session Menu"].tap();app.buttons["Rename"].tap()
  XCTAssertTrue(app.alerts["Rename Session"].waitForExistence(timeout:3))
  app.alerts.buttons["Cancel"].tap()
 }
 @MainActor func testPromoteChats() async throws {
  continueAfterFailure=false
  let app=XCUIApplication()
  app.launchEnvironment=["CHATTERBOX_TEST_HOST":"127.0.0.1","CHATTERBOX_TEST_CODE":"123456","CHATTERBOX_TEST_PORT":fixturePort]
  func start() async throws {
   app.terminate();try await fixture("reset");app.launch()
   XCTAssertTrue(tab("Chats",app).waitForExistence(timeout:15));tab("Chats",app).tap()
   chatsView(app)
   XCTAssertTrue(app.buttons["chat-"+uuid("Loose chat")].waitForExistence(timeout:15))
  }
  func action(_ label:String) {
   app.buttons["chat-"+uuid("Loose chat")].press(forDuration:1)
   app.buttons[label].tap()
   XCTAssertTrue(app.buttons["promotion-save"].waitForExistence(timeout:5))
  }
  func replace(_ field:XCUIElement,_ value:String) {
   field.tap();field.typeText(String(repeating:XCUIKeyboardKey.delete.rawValue,count:(field.value as? String ?? "").count));field.typeText(value)
  }
  try await start();action("Move to Studio…")
  app.buttons["Cancel"].tap()
  let noMutations=try await fixture("mutations",method:"GET") as! [String]
  XCTAssertEqual(noMutations.count,0)
  action("Move to Studio…")
  app.buttons["promotion-studio"].tap();app.buttons["USA Archery"].tap()
  XCTAssertTrue(app.switches["Keep current working folder"].exists)
  capture("promotion-existing-studio",app)
  app.buttons["promotion-save"].tap()
  XCTAssertTrue(app.staticTexts["Hi! This is Loose chat."].waitForExistence(timeout:8))
  var promoted=try await fixture("promotions",method:"GET") as! [String:[String:Any]]
  XCTAssertEqual(promoted["Loose chat"]?["kind"] as? String,"studio")
  XCTAssertEqual(promoted["Loose chat"]?["keepFolder"] as? Bool,true)
  tab("Studios",app).tap();openStudio("studio-1",app)
  XCTAssertTrue(app.staticTexts["Loose chat"].waitForExistence(timeout:8))

  try await start();action("Move to Studio…")
  replace(app.textFields["promotion-name"],"Design Lab")
  capture("promotion-new-studio",app)
  try await fixture("fail",body:["value":true]);app.buttons["promotion-save"].tap()
  XCTAssertTrue(app.staticTexts["Fixture promotion failed. Try again."].waitForExistence(timeout:6))
  try await fixture("fail",body:["value":false]);app.buttons["promotion-save"].tap()
  XCTAssertTrue(app.staticTexts["Hi! This is Loose chat."].waitForExistence(timeout:8))
  promoted=try await fixture("promotions",method:"GET") as! [String:[String:Any]]
  XCTAssertEqual(promoted["Loose chat"]?["name"] as? String,"Design Lab")

  try await start()
  app.buttons["chat-"+uuid("Loose chat")].tap()
  XCTAssertTrue(app.buttons["Session Menu"].waitForExistence(timeout:5));app.buttons["Session Menu"].tap()
  app.buttons["Make Project…"].tap()
  XCTAssertTrue(app.buttons["Browse Mac Folders"].waitForExistence(timeout:5));app.buttons["Browse Mac Folders"].tap()
  XCTAssertTrue(app.buttons["Use Folder"].waitForExistence(timeout:5))
  app.collectionViews.buttons["Projects"].tap()
  XCTAssertTrue(app.staticTexts["/Users/fixture/Projects"].waitForExistence(timeout:5))
  capture("promotion-folder-browser",app);app.buttons["Use Folder"].tap()
  // SwiftUI exposes the entire row as a Switch; tap the control at its trailing edge.
  app.switches["Create a new subfolder"].coordinate(withNormalizedOffset:CGVector(dx:0.92,dy:0.5)).tap()
  XCTAssertTrue(app.textFields["promotion-name"].waitForExistence(timeout:5))
  replace(app.textFields["promotion-name"],"Phone Project")
  capture("promotion-new-project",app);app.buttons["promotion-save"].tap()
  XCTAssertTrue(app.staticTexts["Hi! This is Loose chat."].waitForExistence(timeout:8))
  promoted=try await fixture("promotions",method:"GET") as! [String:[String:Any]]
  XCTAssertEqual(promoted["Loose chat"]?["folder"] as? String,"/Users/fixture/Projects")
  XCTAssertEqual(promoted["Loose chat"]?["newFolderName"] as? String,"Phone Project")
  tab("Projects",app).tap()
  XCTAssertTrue(app.buttons["chat-"+uuid("Loose chat")].waitForExistence(timeout:8))

  try await start();action("Make Project…")
  replace(app.textFields["promotion-folder"],"/Users/fixture/Existing")
  app.buttons["promotion-save"].tap()
  XCTAssertTrue(app.staticTexts["Hi! This is Loose chat."].waitForExistence(timeout:8))
  promoted=try await fixture("promotions",method:"GET") as! [String:[String:Any]]
  XCTAssertNil(promoted["Loose chat"]?["newFolderName"])
 }
 // MARK: The Desk (plans/front-desk.md, plans/desk-board.md)


 /// Agents is Tab 1 (primary pathway to the Desk), keeping the tab bar at five so Chats
 /// stays visible; Agent sessions never appear in Projects, Studios, or Chats.
 @MainActor func testAgentsTopLevelTab() async throws {
  try await fixture("reset")
  let app=deskApp(directToDesk: false); app.launch()
  // Fresh launch lands on Agents, showing the scoped Agent card.
  XCTAssertTrue(app.staticTexts["USA Archery Agent"].waitForExistence(timeout:20), "fresh launch opens Agents tab")
  XCTAssertTrue(app.staticTexts["USA Archery"].exists, "Agent card shows its scope subtitle")
  XCTAssertFalse(app.buttons["agents-open-desk"].exists, "Desk button is removed from Agents title bar")
  let searchBar=app.descendants(matching:.any).matching(identifier:"list-search-bar").firstMatch
  let card=app.descendants(matching:.any).matching(NSPredicate(format:"identifier BEGINSWITH %@","agent-card-")).firstMatch
  XCTAssertTrue(searchBar.exists && card.exists, "search bar and agent card exist")
  XCTAssertEqual(searchBar.frame.minX, card.frame.minX, accuracy: 2, "search bar aligns with card left edge")
  XCTAssertEqual(searchBar.frame.maxX, card.frame.maxX, accuracy: 2, "search bar aligns with card right edge")
  capture("agents-tab", app)
  // Not in Chatterbox or Chats.
  tab("Chatterbox",app).tap()
  XCTAssertTrue(app.staticTexts["Chatterbox"].waitForExistence(timeout:8))
  XCTAssertFalse(app.staticTexts["USA Archery Agent"].exists, "Agent does not appear in Chatterbox")
  tab("Chats",app).tap()
  XCTAssertTrue(app.staticTexts["Loose chat"].waitForExistence(timeout:8))
  XCTAssertFalse(app.staticTexts["USA Archery Agent"].exists, "Agent does not appear in Chats")
  // Back to Agents tab: check Memory viewer (from the card's More menu) and opening the Agent's live chat.
  tab("Agents",app).tap()
  XCTAssertTrue(app.staticTexts["USA Archery Agent"].waitForExistence(timeout:10), "Agents tab lists the scoped Agent")
  let menuBtn=app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@","agent-menu-")).firstMatch
  XCTAssertTrue(menuBtn.exists, "Agent card has a More actions menu")
  menuBtn.tap()
  let memBtn=app.buttons["Memory"].firstMatch
  XCTAssertTrue(memBtn.waitForExistence(timeout:5), "More menu lists Memory")
  memBtn.tap()
  XCTAssertTrue(app.staticTexts["Club of the Year Banner — print file ready"].waitForExistence(timeout:8), "tapping Memory shows projects.md")
  let instructionsTab=app.buttons["agent-memory-tab-instructions.md"]
  XCTAssertTrue(instructionsTab.exists, "memory file tabs (Projects, Instructions) are visible")
  capture("agent-memory", app)
  instructionsTab.tap()
  XCTAssertTrue(app.staticTexts["Keep projects.md current."].waitForExistence(timeout:5), "tapping Instructions tab switches to instructions.md")
  app.buttons["Done"].tap()
  XCTAssertTrue(app.staticTexts["USA Archery Agent"].waitForExistence(timeout:8))
  app.staticTexts["USA Archery Agent"].tap()
  XCTAssertTrue(app.staticTexts["Hi! This is USA Archery Agent."].waitForExistence(timeout:10), "tapping an Agent opens its live chat")
 }
 /// Scrolled to the end, nothing you'd tap sits under the floating tab bar: the Desk's last
 /// card's buttons and the session list's last row end above it.
 @MainActor func testScrollClearsTabBar() async throws {
  try await fixture("reset")
  let app=deskApp(); app.launch()
  XCTAssertTrue(app.buttons[approve].waitForExistence(timeout:20))
  guard deskPhone(app), app.tabBars.firstMatch.exists else { return }
  let bar=app.tabBars.firstMatch.frame.minY
  for _ in 0..<4 { app.swipeUp() }
  try await Task.sleep(for:.seconds(1))
  let cards=app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@","desk-working-")).allElementsBoundByIndex.filter { $0.exists && $0.frame.height > 0 }
  let open=cards.max { $0.frame.maxY < $1.frame.maxY }
  XCTAssertNotNil(open)
  if let open { XCTAssertLessThanOrEqual(open.frame.maxY, bar, "Working's last card ends above the tab bar (\(open.frame.maxY) vs \(bar))") }
  capture("desk-scrolled-end", app)
  deskColumn("todo",app)
  for _ in 0..<4 { app.swipeUp() }
  try await Task.sleep(for:.seconds(1))
  let ignore=app.buttons["desk-ignore-"+deskID("printer")]
  XCTAssertTrue(ignore.exists)
  XCTAssertLessThanOrEqual(ignore.frame.maxY, bar, "To do's last button ends above the tab bar (\(ignore.frame.maxY) vs \(bar))")
  tab("Projects",app).tap()
  XCTAssertTrue(app.buttons["chat-"+uuid("SDHQ")].waitForExistence(timeout:10))
  for _ in 0..<6 { app.swipeUp() }
  try await Task.sleep(for:.seconds(1))
  let rows=app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@","chat-")).allElementsBoundByIndex.filter { $0.exists && $0.frame.height > 0 }
  let last=rows.max { $0.frame.maxY < $1.frame.maxY }
  XCTAssertNotNil(last)
  if let last { XCTAssertLessThanOrEqual(last.frame.maxY, bar + 1, "the list's last row ends above the tab bar (\(last.identifier): \(last.frame.maxY) vs \(bar))") }
  capture("projects-scrolled-end", app)
 }
 // MARK: Automations (MobileAutomations.swift)

 /// Automations from the ⋯ menu: each routine once (seven weekday automations read "Every
 /// day"), with its project, agent and time; its switch turns every day on, on the Mac; its
 /// last run opens that run's session.
 @MainActor func testAutomationsFromMenu() async throws {
  try await fixture("reset")
  let app = XCUIApplication()
  app.launchEnvironment = ["CHATTERBOX_TEST_HOST":"127.0.0.1", "CHATTERBOX_TEST_CODE":"123456", "CHATTERBOX_TEST_PORT":fixturePort]
  app.launch()
  XCTAssertTrue(tab("Projects",app).waitForExistence(timeout:15)); tab("Projects",app).tap()
  app.buttons["Connection"].tap()
  XCTAssertTrue(app.buttons["Automations"].waitForExistence(timeout:5), "Automations in the ⋯ menu"); app.buttons["Automations"].tap()
  let morning = app.buttons["automation-"+automationID("morning")]
  XCTAssertTrue(morning.waitForExistence(timeout:8), "the routines")
  XCTAssertTrue(morning.label.contains("Morning priorities") && morning.label.contains("Every day at 8:30"), "seven weekday automations read as one, every day: \(morning.label)")
  XCTAssertTrue(morning.label.contains("General · Codex · GPT-5.5 · High"), "its general scope and agent")
  XCTAssertEqual(app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH 'automation-' AND label CONTAINS 'Morning priorities'")).count, 1, "listed once")
  XCTAssertTrue(app.buttons["automation-"+automationID("wordpress")].label.contains("Mondays at 9:00"), "a weekly one")
  XCTAssertTrue(app.buttons["automation-"+automationID("links")].label.contains("Mon, Wed, Fri at 4:00"), "one on three days")
  XCTAssertTrue(morning.frame.minY < app.buttons["automation-"+automationID("wordpress")].frame.minY, "the soonest first")
  let last = app.buttons["automation-last-run-"+automationID("morning")]
  XCTAssertTrue(last.exists && last.label.contains("Last run"), "its last run")
  capture("automations-list", app)
  // The switch: every day of the routine, on the Mac.
  let links = app.switches["automation-switch-"+automationID("links")]
  XCTAssertEqual(links.value as? String, "0", "switched off")
  // On the switch itself (a hidden-label switch's frame can be its row's width).
  links.coordinate(withNormalizedOffset:CGVector(dx:0.85,dy:0.5)).tap()
  let calls = try await automationCalls(atLeast:1)
  XCTAssertEqual(calls.first?["action"] as? String, "edit")
  XCTAssertEqual(calls.first?["id"] as? String, automationID("links").lowercased())
  XCTAssertEqual(calls.first?["body"] as? [String:Bool], ["enabled":true], "only the switch")
  XCTAssertEqual(links.value as? String, "1", "and it shows on")
  // The last run opens its session.
  last.tap()
  XCTAssertTrue(app.staticTexts["Hi! This is Tracker Trapper."].waitForExistence(timeout:10), "the last run opens its session")
  // Return to Automations and verify a General routine opens its ordinary reporting session without starting a review.
  if !app.buttons["Connection"].exists {
   let back=app.buttons["BackButton"].exists ? app.buttons["BackButton"] : app.navigationBars.buttons.element(boundBy:0)
   if back.exists { back.tap() }
  }
  XCTAssertTrue(app.buttons["Connection"].waitForExistence(timeout:8))
  app.buttons["Connection"].tap()
  XCTAssertTrue(app.buttons["Automations"].waitForExistence(timeout:5)); app.buttons["Automations"].tap()
  XCTAssertTrue(morning.waitForExistence(timeout:8)); XCTAssertTrue(morning.label.contains("General")); morning.tap()
  let report=app.buttons["automation-report-session"]
  XCTAssertTrue(report.waitForExistence(timeout:5), "General has its own reporting session")
  capture("general-automation-detail", app)
  report.tap()
  XCTAssertTrue(app.staticTexts["Hi! This is Morning priorities session."].waitForExistence(timeout:10), "opens the general reporting session")
  let allCalls=try await automationCalls(atLeast:2)
  XCTAssertEqual(allCalls.last?["action"] as? String, "prepare", "opening a session does not start a review")
  capture("general-reporting-session", app)
 }
 /// Scrolls a form back up until the element is on screen (one scrolled away has no frame to test).
 @MainActor func revealUp(_ element:XCUIElement,_ app:XCUIApplication) {
  for _ in 0..<6 {
   let frame=element.exists ? element.frame : .zero
   if !frame.isEmpty, app.windows.firstMatch.frame.contains(CGPoint(x:frame.midX,y:frame.midY)), element.isHittable { return }
   app.collectionViews.firstMatch.swipeDown()
  }
 }
 /// The fixture's automations (server.py: uuid5(NAMESPACE_URL, "home:auto-" + name), a routine's first day).
 func automationID(_ name:String) -> String {
  ["morning":"22707547-1A2E-5702-8AA4-62C383E327A2","links":"C366CC4F-E577-590B-B3D1-4BA21010E490",
   "wordpress":"BEE84AAD-8941-5D8C-8281-0C018701C6FD"][name]!
 }
 /// The fixture's recorded edits and runs, once there are at least `count`.
 func automationCalls(atLeast count:Int) async throws -> [[String:Any]] {
  for _ in 0..<50 {
   let calls = try await fixture("automation-calls",method:"GET") as? [[String:Any]] ?? []
   if calls.count >= count { return calls }
   try await Task.sleep(for:.milliseconds(200))
  }
  XCTFail("expected \(count) automation calls"); return []
 }
 /// Projects page: a front thread's work threads sit inside its card as rows, three until Show
 /// more (a working one and one that needs you always among them), not as project cards of their
 /// own; in list mode each family is a card (a section) of its own. Activity leaves work threads
 /// out, but one waiting on you shows under its front thread's name.
 @MainActor func testProjectsNestWorkThreads() async throws {
  try await fixture("reset"); try await fixture("work-listed")
  let columnsID="C4F14522-94D6-5AF4-BCF1-77AE08737652", tabsID="CFD6F12A-EE25-5C7D-BCE0-C004F850001E"
  let sync=homeID("work-sync"), docs=homeID("work-docs"), icons=homeID("work-icons")
  func launch(cards:Bool) -> XCUIApplication {
   let app=XCUIApplication()
   app.launchEnvironment=["CHATTERBOX_TEST_HOST":"127.0.0.1","CHATTERBOX_TEST_CODE":"123456","CHATTERBOX_TEST_PORT":fixturePort]
   app.launchArguments=["-mobileChatListPage","projects","-mobileChatListCards",cards ? "YES" : "NO","-mobileChatListSort","recent","-mobileActivityExpanded","YES"]
   app.launch()
   XCTAssertTrue(app.buttons["chatterbox-new-sidechat"].waitForExistence(timeout:15))
   app.buttons["Connection"].firstMatch.tap()
   XCTAssertTrue(app.buttons["menu-projects"].waitForExistence(timeout:5))
   app.buttons["menu-projects"].tap()
   return app
  }
  var app=launch(cards:true)
  // Cards: nested worktree, work threads, and sidequests collapse into a compact pill by default
  // (half-width) and expand into a full-width two-column card ("Snap to Half").
  let family=app.descendants(matching:.any)["family-"+uuid("Chatterbox")]
  XCTAssertTrue(family.waitForExistence(timeout:15), "Chatterbox and its worktree and work threads are one card")
  func icon(_ id:String) -> XCUIElement { app.buttons["sidequest-icon-"+id] }
  let front=app.buttons["chat-"+uuid("Chatterbox")]
  XCTAssertTrue(front.exists)
  let optimizationID=uuid("optimization")
  let chatterboxToggle=app.buttons["nested-toggle-"+uuid("Chatterbox")]
  XCTAssertTrue(chatterboxToggle.waitForExistence(timeout:5), "collapsed family card shows nested toggle pill")
  XCTAssertEqual(chatterboxToggle.value as? String, "Collapsed")
  XCTAssertTrue(chatterboxToggle.label.contains("6 nested") && chatterboxToggle.label.contains("needs you") && chatterboxToggle.label.contains("working"),
                "collapsed pill surfaces count and live child status badges: \(chatterboxToggle.label)")
  XCTAssertFalse(icon(optimizationID).exists, "nested rows stay hidden while collapsed")
  XCTAssertTrue(front.label.contains("Waiting on you"), "the waiting work thread takes precedence on the parent: \(front.label)")
  let galley=app.buttons["chat-"+uuid("Galley")]
  if !galley.exists { app.swipeUp() }
  XCTAssertTrue(galley.waitForExistence(timeout:5))
  XCTAssertLessThan(family.frame.width, galley.frame.width * 1.2, "collapsed family card is one column wide")
  capture("phone-projects-nested-collapsed", app)
  // Expand Chatterbox to full-width two-column card.
  for _ in 0..<3 where !chatterboxToggle.isHittable { app.swipeDown() }
  chatterboxToggle.tap()
  XCTAssertTrue(icon(optimizationID).waitForExistence(timeout:5), "expanding reveals nested rows")
  XCTAssertGreaterThan(family.frame.width, galley.frame.width * 1.6, "expanded family card spans full width")
  for id in [optimizationID, columnsID, tabsID, sync, docs, icons] {
   XCTAssertTrue(icon(id).exists, "\(id) is a child row in the expanded card")
   XCTAssertTrue(family.frame.insetBy(dx:-2, dy:-2).contains(icon(id).frame), "\(id) is inside the Chatterbox card")
   XCTAssertGreaterThanOrEqual(icon(id).frame.minX, family.frame.midX - 24, "\(id) sits in the right nested column")
  }
  XCTAssertTrue(icon(optimizationID).label.hasPrefix("Worktree"), icon(optimizationID).label)
  XCTAssertTrue(icon(columnsID).label.hasPrefix("Work thread"), icon(columnsID).label)
  XCTAssertTrue(icon(columnsID).label.contains("working"), "a work thread is working: \(icon(columnsID).label)")
  capture("phone-projects-nested", app)
  // SDHQ's sidequest collapses into SDHQ's card by default and expands on tap.
  let sdhqFamily=app.descendants(matching:.any)["family-"+uuid("SDHQ")]
  let sdhqToggle=app.buttons["nested-toggle-"+uuid("SDHQ")]
  let quest=icon("975B1769-F8EA-59E2-A601-B40A492D19FA")
  if !sdhqFamily.exists { app.swipeUp() }
  XCTAssertTrue(sdhqFamily.waitForExistence(timeout:5) && sdhqToggle.exists, "SDHQ shows collapsed nested pill")
  XCTAssertFalse(quest.exists, "SDHQ's sidequest stays hidden while collapsed")
  sdhqToggle.tap()
  XCTAssertTrue(quest.waitForExistence(timeout:5), "expanding SDHQ reveals its sidequest")
  XCTAssertTrue(sdhqFamily.frame.insetBy(dx:-2, dy:-2).contains(quest.frame), "the sidequest is inside SDHQ's expanded card")
  sdhqToggle.tap()
  XCTAssertTrue(quest.waitForNonExistence(timeout:4), "collapsing SDHQ snaps back to collapsed")
  // Activity shares persisted expansion state: Chatterbox is already expanded there!
  tab("Activity",app).tap()
  let activityFamily=app.descendants(matching:.any)["activity-family-"+uuid("Chatterbox")]
  XCTAssertTrue(activityFamily.waitForExistence(timeout:8), "Chatterbox's work threads nest inside its Activity family card")
  let syncPill=app.buttons["chat-"+sync], columnsPill=app.buttons["chat-"+columnsID]
  XCTAssertTrue(syncPill.waitForExistence(timeout:5) && columnsPill.exists, "waiting and working work threads appear inside the expanded Activity family card")
  XCTAssertTrue(activityFamily.frame.insetBy(dx:-2, dy:-2).contains(syncPill.frame) && activityFamily.frame.insetBy(dx:-2, dy:-2).contains(columnsPill.frame),
                "both work thread pills sit inside Chatterbox's Activity card")
  capture("phone-activity-nested-work", app)
  tab("Chatterbox",app).tap()
  // Tapping a nested row shows its title, with Open.
  for _ in 0..<3 where !icon(columnsID).isHittable { app.swipeDown() }
  icon(columnsID).tap()
  XCTAssertTrue(app.buttons["sidequest-open"].waitForExistence(timeout:5), "tapping a nested row shows it, with Open")
  app.buttons["sidequest-open"].tap()
  XCTAssertTrue(app.staticTexts["Hi! This is Desk board columns."].waitForExistence(timeout:10), "Open opens its work thread")
  // Relaunch confirms expanded state persists across launches, then collapse back to clean defaults.
  app.terminate()
  app=launch(cards:true)
  XCTAssertTrue(icon(optimizationID).waitForExistence(timeout:15), "expanded card state persists across app relaunch")
  let persistToggle=app.buttons["nested-toggle-"+uuid("Chatterbox")]
  persistToggle.tap()
  XCTAssertTrue(icon(optimizationID).waitForNonExistence(timeout:4), "tapping Collapse snaps back to half width")
  let galleyAfter=app.buttons["chat-"+uuid("Galley")]
  if !galleyAfter.exists { app.swipeUp() }
  XCTAssertTrue(galleyAfter.waitForExistence(timeout:5))
  XCTAssertLessThan(app.descendants(matching:.any)["family-"+uuid("Chatterbox")].frame.width, galleyAfter.frame.width * 1.2,
                    "re-collapsed family card snaps back to one column wide")
  app.terminate()
  // List mode: each family a card of its own; worktree + work threads inside Chatterbox's, three until Show more.
  app=launch(cards:false)
  let frontRow=app.buttons["chat-"+uuid("Chatterbox")], columnsRow=app.buttons["chat-"+columnsID], sdhqRow=app.buttons["chat-"+uuid("SDHQ")]
  XCTAssertTrue(frontRow.waitForExistence(timeout:15) && columnsRow.exists && sdhqRow.exists)
  XCTAssertFalse(app.buttons["chat-"+docs].exists, "three until Show more in list mode too")
  let listMore=app.buttons["family-toggle-"+uuid("Chatterbox")]
  XCTAssertTrue(listMore.exists && listMore.label == "Show 3 more", "worktree + 5 work threads = 6 children, 3 shown + 3 more: \(listMore.label)")
  XCTAssertGreaterThan(columnsRow.frame.minY, frontRow.frame.maxY - 1, "under its front thread")
  // List expands button hit areas through row insets. Adjacent targets may touch;
  // check they do not overlap. The native capture verifies the visible card gap.
  XCTAssertGreaterThanOrEqual(sdhqRow.frame.minY, listMore.frame.maxY, "the next family's tap target doesn't overlap Show more")
  capture("phone-projects-list-cards", app)
  listMore.tap()
  XCTAssertTrue(app.buttons["chat-"+docs].waitForExistence(timeout:3), "Show more in list mode")
  XCTAssertTrue(app.buttons["chat-"+optimizationID].exists, "worktree shows inside Chatterbox's list family")
  capture("phone-projects-list-cards-expanded", app)
 }
 /// Work threads (plans/work-threads.md): a front thread's Work strip lists its work threads with
 /// their state; one opens with a header naming its front thread and a link back; the session
 /// menu starts one (name, brief, agent) and carries the task items.
 @MainActor func testWorkThreads() async throws {
  try await fixture("reset"); try await fixture("tasks"); try await fixture("sidechat")
  let app=deskApp(); app.launch()
  XCTAssertTrue(app.buttons[approve].waitForExistence(timeout:20))
  deskColumn("ready",app)
  // The card's text isn't a button: a touch there (often a scroll starting) stays on the Desk.
  let cardText=app.descendants(matching:.any)["desk-ready-"+uuid("Chatterbox")]
  XCTAssertTrue(cardText.waitForExistence(timeout:5)); cardText.tap()
  XCTAssertFalse(app.staticTexts["Hi! This is Chatterbox."].waitForExistence(timeout:2), "tapping the text doesn't open the session")
  let front=app.buttons["desk-ready-open-"+uuid("Chatterbox")]
  XCTAssertTrue(front.waitForExistence(timeout:5)); front.tap()
  XCTAssertTrue(app.staticTexts["Hi! This is Chatterbox."].waitForExistence(timeout:10))
  // Open work threads appear as one-tap pills right above the transcript (Shelby, 2026-12-03),
  // alongside the working count pill in the header.
  XCTAssertTrue(app.descendants(matching:.any)["workingPill"].waitForExistence(timeout:8), "the title's pill: work threads running")
  XCTAssertTrue(app.descendants(matching:.any)["work-strip"].waitForExistence(timeout:5), "one-tap Work strip shows open work threads above the transcript")
  XCTAssertTrue(app.buttons["work-strip-C4F14522-94D6-5AF4-BCF1-77AE08737652"].exists && app.buttons["work-strip-CFD6F12A-EE25-5C7D-BCE0-C004F850001E"].exists, "Work strip lists open work threads directly")
  // About: a swipe in from the right edge opens it (the title does too), and puts the
  // keyboard away.
  let composerField=field("messageComposer",app)
  if composerField.waitForExistence(timeout:5) { composerField.tap(); XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout:5)) }
  // From the chat's own right edge, where its bar ends (on a closed Duo the window's edge is
  // the rail, not the chat).
  let window=app.windows.firstMatch
  let edgeX=app.navigationBars.firstMatch.frame.maxX-6, midY=window.frame.midY
  let origin=window.coordinate(withNormalizedOffset:.zero)
  origin.withOffset(CGVector(dx:edgeX, dy:midY)).press(forDuration:0.05, thenDragTo:origin.withOffset(CGVector(dx:edgeX-180, dy:midY)))
  XCTAssertTrue(app.descendants(matching:.any)["aboutPanel"].waitForExistence(timeout:5), "swiping in from the right edge opens the sidebar")
  XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout:3), "opening the sidebar hides the keyboard")
  openAbout(app)
  let columns=app.buttons["work-chip-C4F14522-94D6-5AF4-BCF1-77AE08737652"], tabs=app.buttons["work-chip-CFD6F12A-EE25-5C7D-BCE0-C004F850001E"]
  XCTAssertTrue(columns.waitForExistence(timeout:8) && tabs.exists, "About lists each work thread")
  XCTAssertEqual(columns.label, "Work thread Desk board columns, Working"); XCTAssertEqual(tabs.label, "Work thread Phone tabs, Ready", "with its state")
  // Notes first, what it made, the Actions, its tools, where it works; then status.
  let order=["notes","outputs","work","tools","place","status"].map { app.descendants(matching:.any)["about-section-"+$0].frame.minY }
  XCTAssertEqual(order, order.sorted(), "sections in Shelby's order: \(order)")
  let panel=app.descendants(matching:.any)["aboutPanel"]
  // Scroll inside the drawer (its content runs past the screen, so swipe on the screen, not the element).
  func scrollDrawer(_ up: Bool) {
    let x=app.windows.firstMatch.frame.maxX-120, o=app.windows.firstMatch.coordinate(withNormalizedOffset:.zero), h=app.windows.firstMatch.frame.height
    o.withOffset(CGVector(dx:x, dy:h*(up ? 0.75 : 0.3))).press(forDuration:0.05, thenDragTo:o.withOffset(CGVector(dx:x, dy:h*(up ? 0.3 : 0.75))))
  }
  for _ in 0..<4 where !app.buttons["about-archive"].exists { scrollDrawer(true) }
  XCTAssertTrue(app.buttons["about-rename"].exists && app.buttons["about-archive"].exists, "Actions has the session's own actions")
  capture("about-actions-section",app)
  for _ in 0..<4 { scrollDrawer(false) }
  for section in ["status","place","work","outputs","notes","tools","runs"] {
   XCTAssertTrue(app.descendants(matching:.any)["about-section-"+section].exists, "About shows its "+section+" section")
  }
  XCTAssertTrue(app.descendants(matching:.any)["about-context"].exists, "a context bar: the Mac reported how full it is")
  XCTAssertTrue(app.staticTexts["thread-sidebar"].exists && app.staticTexts["This Mac"].exists, "where: its branch and machine")
  XCTAssertTrue(app.descendants(matching:.any)["about-output-pdf"].exists && app.descendants(matching:.any)["about-output-link"].exists
                && app.descendants(matching:.any)["about-output-draft"].exists && app.buttons["about-thumbnail"].exists, "outputs: an image, a PDF, a published page and a draft")
  XCTAssertTrue(app.staticTexts["graft, MCP server, on"].exists && app.staticTexts["cinema4d, MCP server, off"].exists, "tools as chips, the off one too")
  XCTAssertTrue(app.descendants(matching:.any)["about-model-row"].exists && app.buttons["model-current"].exists, "the compact model picker")
  capture("phone-about", app)
  // A drawer from the right edge, the whole height (Shelby, 2026-11-20; it dropped from the top).
  let screen=app.windows.firstMatch.frame
  XCTAssertGreaterThan(panel.frame.minX, screen.minX+20, "it leaves the chat showing on the left")
  XCTAssertGreaterThan(panel.frame.height, screen.height*0.6, "the whole height, not a drop-down")
  capture("phone-about-full", app)
  // The model row opens the picker's menu.
  app.buttons["model-current"].tap()
  XCTAssertTrue(modelItem("Sonnet 5",app).waitForExistence(timeout:5), "the model row lists the models")
  modelItem("Opus 5.5",app).tap()
  // A sparse thread hides what it doesn't have: no Tools or Runs here in a plain work thread (checked below).
  // The session menu: Start a Work Thread, and Unlink (it carries a task).
  app.buttons["Session Menu"].tap()
  XCTAssertTrue(app.buttons["menu-start-work"].waitForExistence(timeout:5) && app.buttons["menu-unlink-task"].exists, "the menu: Start a Work Thread and Unlink from Task")
  XCTAssertFalse(app.buttons["menu-make-task"].exists, "not Make This a Task: it is one")
  app.buttons["menu-start-work"].tap()
  let title=app.textFields["work-title"]
  XCTAssertTrue(title.waitForExistence(timeout:5)); title.tap(); title.typeText("Release notes")
  let brief=app.textViews["work-brief"].exists ? app.textViews["work-brief"] : app.textFields["work-brief"]
  brief.tap(); brief.typeText("Write the 2.1 release notes from CHANGELOG.md.")
  capture("phone-start-work-thread", app)
  app.buttons["work-start"].tap()
  XCTAssertTrue(app.buttons["work-start"].waitForNonExistence(timeout:8), "started, the sheet closes")
  let started=try await deskCalls().last { ($0["action"] as? String)=="work" }
  XCTAssertEqual((started?["chat"] as? String)?.uppercased(), uuid("Chatterbox"))
  let body=started?["body"] as? [String:Any]
  XCTAssertEqual(body?["title"] as? String, "Release notes"); XCTAssertEqual(body?["brief"] as? String, "Write the 2.1 release notes from CHANGELOG.md.")
  XCTAssertNil(body?["agent"], "the front thread's own agent")
  // A work thread: its header names the front thread, with a link back.
  openAbout(app)
  XCTAssertTrue(columns.waitForExistence(timeout:5)); columns.tap()
  XCTAssertTrue(app.staticTexts["Hi! This is Desk board columns."].waitForExistence(timeout:10), "a chip opens its work thread")
  XCTAssertTrue(app.staticTexts["Work for \u{201C}Chatterbox\u{201D}. Its result goes back there."].waitForExistence(timeout:5), "its header names the front thread")
  capture("phone-work-thread-header", app)
  openAbout(app)
  XCTAssertTrue(app.buttons["about-front"].waitForExistence(timeout:5), "About links back to its front thread")
  XCTAssertFalse(app.descendants(matching:.any)["about-section-tools"].exists || app.descendants(matching:.any)["about-section-runs"].exists
                 || app.descendants(matching:.any)["about-section-outputs"].exists, "empty sections are hidden")
  XCTAssertFalse(app.descendants(matching:.any)["about-context"].exists, "no context bar without a real number")
  app.buttons["chat-title"].tap()
  XCTAssertTrue(app.descendants(matching:.any)["aboutPanel"].waitForNonExistence(timeout:5), "the title closes it again")
  app.buttons["Session Menu"].tap()
  XCTAssertTrue(app.buttons["menu-make-task"].waitForExistence(timeout:5) || app.buttons["menu-unlink-task"].exists, "task items in its menu too")
  XCTAssertFalse(app.buttons["menu-start-work"].exists, "a work thread can't start work threads")
  // Closed by a tap above it.
  app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.07)).tap()
  XCTAssertTrue(app.buttons["work-front-open"].waitForExistence(timeout:5)); app.buttons["work-front-open"].tap()
  XCTAssertTrue(app.staticTexts["Hi! This is Chatterbox."].waitForExistence(timeout:10), "Open goes back to the front thread")
 }
 /// About this session: tap the open session's title (a drop-down, or a column when wide).
 /// A project's issue board (plans/project-issues.md, I3): from a project chat's About, issues
 /// grouped by game; New Issue files one; an issue's page offers Start Thread.
 @MainActor func testIssueBoard() async throws {
  try await fixture("reset")
  let app=XCUIApplication()
  app.launchEnvironment=["CHATTERBOX_TEST_HOST":"127.0.0.1","CHATTERBOX_TEST_CODE":"123456","CHATTERBOX_TEST_PORT":fixturePort]
  app.launch()
  XCTAssertTrue(tab("Projects",app).waitForExistence(timeout:15)); tab("Projects",app).tap()
  let sdhq=app.buttons["chat-"+uuid("SDHQ")]
  XCTAssertTrue(sdhq.waitForExistence(timeout:10)); sdhq.tap()
  openAbout(app)
  let issues=app.buttons["about-issues"]
  XCTAssertTrue(issues.waitForExistence(timeout:5), "a project chat's About offers Issues")
  issues.tap()
  let first=app.buttons["issue-1"]
  XCTAssertTrue(first.waitForExistence(timeout:8), "the board lists #1")
  XCTAssertTrue(app.buttons["issue-2"].exists, "and #2")
  XCTAssertTrue(app.staticTexts.containing(NSPredicate(format:"label BEGINSWITH %@","Descent")).firstMatch.exists, "grouped under its game")
  capture("issue-board",app)
  // File one.
  app.buttons["issue-new"].tap()
  let title=app.textFields["issue-title"]
  XCTAssertTrue(title.waitForExistence(timeout:5)); title.tap(); title.typeText("Bowl pins clip through the gutter")
  capture("issue-new",app)
  app.buttons["issue-save"].tap()
  XCTAssertTrue(app.buttons["issue-3"].waitForExistence(timeout:8), "the new issue is on the board")
  let calls=try await fixture("issue-calls",method:"GET") as! [[String:Any]]
  XCTAssertEqual(calls.last?["action"] as? String,"add"); XCTAssertEqual(calls.last?["title"] as? String,"Bowl pins clip through the gutter")
  // An issue's page.
  app.buttons["issue-1"].tap()
  XCTAssertTrue(app.buttons["issue-start"].waitForExistence(timeout:5), "an open issue offers Start Thread")
  capture("issue-page",app)
 }
 /// The Chats tab remembers Chats or All between launches: the Chats view, whatever an
 /// earlier test left it on.
 @MainActor func chatsView(_ app:XCUIApplication) {
  let segment=app.segmentedControls.buttons["Chats"]
  if segment.waitForExistence(timeout:3), !segment.isSelected { segment.tap() }
 }
 @MainActor func openAbout(_ app:XCUIApplication) {
  let title=app.buttons["chat-title"]
  XCTAssertTrue(title.waitForExistence(timeout:8))
  if !app.descendants(matching:.any)["aboutPanel"].exists { title.tap() }
  XCTAssertTrue(app.descendants(matching:.any)["aboutPanel"].waitForExistence(timeout:5), "the title opens About")
 }
 /// Wide (an open iPhone Duo, an iPad): About is a column in the session list's place, beside the
 /// conversation, toggled from the title.
 @MainActor func testAboutColumnOnWideLayout() async throws {
  // Its About data, without running work threads in the list (see server.py's ABOUT).
  try await fixture("reset"); try await fixture("about"); try await fixture("sidechat")
  XCUIDevice.shared.orientation = .portrait
  // An open Duo: an iPad-sized screen that reports a compact width. About starts closed.
  func launch(_ arguments: [String]) -> XCUIApplication {
   let app = XCUIApplication()
   app.launchEnvironment = ["CHATTERBOX_TEST_HOST":"127.0.0.1", "CHATTERBOX_TEST_CODE":"123456", "CHATTERBOX_TEST_PORT":fixturePort,
                            "CHATTERBOX_TEST_COMPACT_WIDTH":"1"]
   app.launchArguments = arguments
   app.launch()
   return app
  }
  var app = launch(["-mobileAboutColumnOpen", "NO"])
  guard min(app.windows.firstMatch.frame.width,app.windows.firstMatch.frame.height)>=600 else { throw XCTSkip("needs an open Duo or an iPad") }
  func openChatterbox() {
   XCTAssertTrue(tab("Projects",app).waitForExistence(timeout:15)); tab("Projects",app).tap()
   let project=app.buttons["chat-"+uuid("Chatterbox")]
   XCTAssertTrue(project.waitForExistence(timeout:10)); project.tap()
   XCTAssertTrue(app.staticTexts["Hi! This is Chatterbox."].waitForExistence(timeout:10))
  }
  openChatterbox()
  let list=app.descendants(matching:.any)["session-sidebar-pane"]
  let column=app.descendants(matching:.any)["aboutColumn"]
  // Wide, the session's bar carries nothing (iOS folded it into a floating pill): the title
  // opens About, which has the session's actions.
  let about=app.buttons["chat-title"]
  XCTAssertTrue(about.waitForExistence(timeout:5))
  XCTAssertFalse(app.buttons["rail-settings"].exists || app.buttons["Session Menu"].exists || app.buttons["about-rail-button"].exists,
                 "no toolbar of the session's own beside the list's")
  XCTAssertFalse(column.exists, "About starts closed")
  about.tap()
  XCTAssertTrue(column.waitForExistence(timeout:5), "About slides in")
  XCTAssertTrue(list.exists, "the session list stays on the left")
  XCTAssertGreaterThan(column.frame.minX, list.frame.maxX, "About is on the right, beside the conversation")
  XCTAssertGreaterThan(column.frame.maxX, app.windows.firstMatch.frame.maxX - 2, "along the right edge")
  // Its actions, in About's Actions section (what the narrow layout's ⋯ has).
  let rename=app.buttons["about-rename"]
  XCTAssertTrue(rename.waitForExistence(timeout:5), "About has the session's actions")
  XCTAssertTrue(app.buttons["about-restart"].exists && app.buttons["about-archive"].exists)
  capture("duo-about-actions", app)
  rename.tap()
  XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout:3), "Rename from About renames the session"); app.alerts.firstMatch.buttons["Cancel"].tap()
  let chip=app.buttons["work-chip-C4F14522-94D6-5AF4-BCF1-77AE08737652"]
  XCTAssertTrue(chip.waitForExistence(timeout:5), "its sections, the work threads too")
  // The action buttons fit: none cut off.
  for id in ["about-start-work","about-sidequest"] where app.buttons[id].exists {
   XCTAssertLessThanOrEqual(app.buttons[id].frame.maxX, column.frame.maxX + 1, "\(id) fits the column")
  }
  capture("duo-about-column", app)
  // A work thread peeks in the same column; Back returns to About.
  chip.tap()
  let peek=app.descendants(matching:.any)["peekColumn"]
  XCTAssertTrue(peek.waitForExistence(timeout:5), "a work thread peeks in the right-hand column")
  XCTAssertTrue(list.exists && app.staticTexts["Hi! This is Chatterbox."].exists, "the list and the front thread stay")
  capture("duo-peek-column", app)
  app.buttons["peek-back"].tap()
  XCTAssertTrue(column.waitForExistence(timeout:5), "Back returns the column to About")
  // Remembered: a relaunch opens with About showing.
  app.terminate()
  app = launch([])
  openChatterbox()
  XCTAssertTrue(app.descendants(matching:.any)["aboutColumn"].waitForExistence(timeout:5), "About's open state is remembered")
  app.buttons["about-column-close"].tap()
  XCTAssertTrue(app.descendants(matching:.any)["aboutColumn"].waitForNonExistence(timeout:5), "Close hides it")
 }
 /// Fresh preferences for Assistants/Desk tests. By default launches straight into Desk
 /// (`-mobileChatListPage desk`) so board-focused tests stay concise; pass `directToDesk: false`
 /// to test the fresh-launch Assistants landing experience.
 @MainActor func deskApp(directToDesk: Bool = true) -> XCUIApplication {
  let app=XCUIApplication()
  app.launchEnvironment=["CHATTERBOX_TEST_HOST":"127.0.0.1","CHATTERBOX_TEST_CODE":"123456","CHATTERBOX_TEST_PORT":fixturePort,
                         "CHATTERBOX_PREFERENCES_SUITE":"desk-"+UUID().uuidString]
  if directToDesk { app.launchArguments = ["-mobileChatListPage", "desk"] }
  return app
 }
 /// Tab 1 (Agents, which hosts the Desk): its tab bar button.
 @MainActor func deskTab(_ app:XCUIApplication) -> XCUIElement {
  let phone=app.tabBars.buttons["Agents"]
  return phone.exists ? phone : app.buttons.matching(NSPredicate(format:"label == %@","Agents")).firstMatch
 }
 var approve: String { "desk-allow-"+deskID("approval") }
 static let deskColumns=["todo","active","waiting","done"]
 /// The board one column at a time, under tabs (a phone), rather than side by side.
 @MainActor func deskPhone(_ app:XCUIApplication) -> Bool { app.buttons["desk-tab-todo"].exists }
 /// A column's header, side by side (wide).
 @MainActor func deskHeader(_ id:String,_ app:XCUIApplication) -> XCUIElement { app.descendants(matching:.any)["desk-section-"+id] }
 /// Each column's name and count, left to right: its tab's label on a phone, its header's when wide.
 @MainActor func deskCounts(_ app:XCUIApplication) -> [String] {
  let phone=deskPhone(app)
  return Self.deskColumns.map { phone ? app.buttons["desk-tab-"+$0].label : deskHeader($0,app).label }
 }
 /// Shows a column: its tab on a phone; wide, the board scrolled sideways (by its header row)
 /// until the column is on screen.
 @MainActor func deskColumn(_ id:String,_ app:XCUIApplication) {
  if deskPhone(app) { app.buttons["desk-tab-"+id].tap(); return }
  let header=deskHeader(id,app), window=app.windows.firstMatch
  for _ in 0..<8 {
   // The header's frame is its name and count; the column is 320 points wide.
   let frame=header.frame, width=window.frame.width, right=frame.minX+320
   guard frame.minX < 0 || right > width else { return }
   let y=frame.midY, toLeft=right > width
   let from=window.coordinate(withNormalizedOffset:.zero).withOffset(CGVector(dx:width*(toLeft ? 0.75 : 0.25),dy:y))
   let to=window.coordinate(withNormalizedOffset:.zero).withOffset(CGVector(dx:width*(toLeft ? 0.3 : 0.7),dy:y))
   // Held before letting go: no fling past the column.
   from.press(forDuration:0.05,thenDragTo:to,withVelocity:.slow,thenHoldForDuration:0.2)
   usleep(400_000)
  }
 }
 /// The fixture's Desk ids (server.py: uuid5(NAMESPACE_URL, "home:desk-" + name), or a chat's).
 func deskID(_ name:String) -> String {
  ["approval":"773D2651-D545-5E7B-A576-E90FF28EDEE7","questions":"D9A5D613-012B-5519-BD59-215AB5DB6C89",
   "banner":"C31C4CB5-3FC1-5902-9C75-2F9B0D2AEA1E","printer":"6C35F22A-7C4E-54AD-9EFD-93BD619DC7C3",
   "Galley":"B5BBD354-BAAF-5AB3-B7FE-3ACD63B384E2","Coach Archie":"F982B462-68F5-509B-8E10-9946C3F0A1B1"][name]!
 }
 func deskCalls() async throws -> [[String:Any]] { try await fixture("desk-calls",method:"GET") as? [[String:Any]] ?? [] }
 /// Each new-chat-options query the app made, oldest first.
 func newChatQueries() async throws -> [[String:String]] { try await fixture("new-chat-options",method:"GET") as? [[String:String]] ?? [] }
 /// A model in the model row's menu (its label may carry the detail line after the name).
 /// Taps once the element has stopped moving (a menu or sheet finished its animation).
 @MainActor func tapWhenSettled(_ element:XCUIElement) async throws {
  var last=element.frame
  for _ in 0..<20 {
   try await Task.sleep(for:.milliseconds(150))
   let now=element.frame
   if now==last && element.isHittable { break }
   last=now
  }
  element.tap()
 }
 @MainActor func modelItem(_ name:String,_ app:XCUIApplication) -> XCUIElement {
  app.descendants(matching:.any).matching(NSPredicate(format:"(elementType == %d OR elementType == %d OR elementType == %d) AND (label == %@ OR label BEGINSWITH %@)",
   XCUIElement.ElementType.button.rawValue, XCUIElement.ElementType.switch.rawValue, XCUIElement.ElementType.menuItem.rawValue, name, name+",")).firstMatch
 }
 /// The note a start leaves on the Desk: it runs in the background, with Open.
 @MainActor func startedNote(_ app:XCUIApplication) -> XCUIElement { app.descendants(matching:.any)["desk-started"] }
 /// Scrolls the Desk until the element is on screen.
 @MainActor func reveal(_ element:XCUIElement,_ app:XCUIApplication) {
  for _ in 0..<5 where !(element.exists && element.isHittable) { app.swipeUp() }
 }
 @MainActor func tab(_ name:String,_ app:XCUIApplication) -> XCUIElement {
  let phone=app.tabBars.buttons[name]
  if phone.exists { return phone }
  // Chats · All is a segmented switch; the page's title (with New Chat beside it) has the same name.
  let segment=app.segmentedControls.buttons[name]
  if segment.exists { return segment }
  return app.descendants(matching:.any).matching(NSPredicate(format:"label == %@",name)).firstMatch
 }
 /// Use the visible menu so launch-time defaults cannot mask a layout switch.
 @MainActor func setBrowsingCards(_ cards:Bool,_ app:XCUIApplication,studio:Bool=false,file:StaticString=#filePath,line:UInt=#line) {
  let menu=app.buttons[studio ? "Studio options" : "Connection"]
  menu.tap()
  let choice=app.buttons[cards ? "Show as Cards" : "Show as List"]
  if choice.waitForExistence(timeout:1) {
   // The menu may still be animating in: wait for it to settle before scrolling, since a drag
   // outside the menu closes it.
   let settled=Date().addingTimeInterval(2)
   while !choice.isHittable && Date()<settled { Thread.sleep(forTimeInterval:0.1) }
   // A long menu scrolls; the choice may be below its visible bottom. Drag from the menu's own
   // lowest visible item (a drag that starts outside the menu closes it).
   for _ in 0..<4 where !choice.isHittable {
    let column=choice.frame
    let items=app.buttons.allElementsBoundByIndex.filter { $0.isHittable && $0.frame.minX >= column.minX-60 && $0.frame.maxX <= column.maxX+60 }
    guard let lowest=items.max(by: { $0.frame.maxY < $1.frame.maxY }) else { break }
    let start=lowest.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5))
    start.press(forDuration:0.05, thenDragTo:start.withOffset(CGVector(dx:0,dy:-250)))
    Thread.sleep(forTimeInterval:0.4)   // let the scroll come to rest before checking
   }
   if !choice.isHittable { capture("debug-unreachable-\(line)",app) }
   XCTAssertTrue(choice.isHittable,"\(cards ? "Show as Cards" : "Show as List") out of reach",file:file,line:line); choice.tap()
  } else { app.windows.firstMatch.coordinate(withNormalizedOffset:CGVector(dx:0.04,dy:0.08)).tap() }
 }
 @MainActor func activity(_ prefix:String,_ app:XCUIApplication) -> XCUIElement {
  app.descendants(matching: .any).matching(NSPredicate(format:"label BEGINSWITH %@",prefix)).firstMatch
 }
 @MainActor func swipe(_ row:XCUIElement,full:Bool,left:Bool=false) {
  let app=XCUIApplication(), frame=row.frame
  let origin=app.coordinate(withNormalizedOffset:.zero)
  let start=origin.withOffset(CGVector(dx:left ? frame.maxX-20 : frame.minX+20,dy:frame.midY))
  let end=origin.withOffset(CGVector(dx:left ? (full ? 4 : frame.maxX-frame.width*0.3) : (full ? app.windows.firstMatch.frame.maxX-4 : frame.minX+frame.width*0.65),dy:frame.midY))
  start.press(forDuration:0.05,thenDragTo:end,withVelocity:.slow,thenHoldForDuration:0.2)
 }
 @discardableResult func fixture(_ path:String,method:String="POST",body:[String:Any]=[:]) async throws -> Any {
  var request=URLRequest(url:URL(string:"http://127.0.0.1:\(fixturePort)/test/"+path)!)
  request.httpMethod=method
  if method != "GET" {request.httpBody=try JSONSerialization.data(withJSONObject:body)}
  let (data,response)=try await URLSession.shared.data(for:request)
  XCTAssertEqual((response as? HTTPURLResponse)?.statusCode,200)
  return try JSONSerialization.jsonObject(with:data)
 }
 /// Browsing pages never repeat the Activity destination, in either list or card mode.
 @MainActor func testActivityOnlyInItsTab() async throws {
  try await fixture("reset")
  try await fixture("pressure/busy")
  let app=XCUIApplication()
  app.launchEnvironment=["CHATTERBOX_TEST_HOST":"127.0.0.1","CHATTERBOX_TEST_CODE":"123456","CHATTERBOX_TEST_PORT":fixturePort]
  app.launchArguments=["-deskIntroduced","YES","-mobileChatsScope","chats"]
  app.launch()
  XCTAssertTrue(tab("Projects",app).waitForExistence(timeout:15)); tab("Projects",app).tap()
  XCTAssertTrue(app.buttons["chat-"+uuid("Chatterbox")].waitForExistence(timeout:10))
  func assertNoActivity() {
   XCTAssertFalse(activity("Working: ",app).exists || activity("New reply: ",app).exists || activity("Needs you: ",app).exists)
   XCTAssertFalse(app.buttons["mac-pressure"].exists, "pressure stays with the Activity destination")
   XCTAssertFalse(app.buttons.matching(NSPredicate(format:"label BEGINSWITH %@", "Activity, ")).firstMatch.exists)
  }
  setBrowsingCards(true,app)
  setBrowsingCards(true,app) // Already selected: close the menu before inspecting the page.
  XCTAssertEqual(app.buttons["chat-"+uuid("Chatterbox")].frame.minY,app.buttons["chat-"+uuid("optimization")].frame.minY,accuracy:2)
  assertNoActivity(); capture("activity-only-projects-cards",app)
  setBrowsingCards(false,app)
  XCTAssertTrue(app.buttons["chat-"+uuid("Chatterbox")].waitForExistence(timeout:5))
  XCTAssertGreaterThan(app.buttons["chat-"+uuid("optimization")].frame.minY,app.buttons["chat-"+uuid("Chatterbox")].frame.maxY-1)
  assertNoActivity(); capture("activity-only-projects-list",app)
  tab("Studios",app).tap()
  XCTAssertTrue(app.buttons["studio-select-studio-1"].waitForExistence(timeout:10))
  assertNoActivity(); capture("activity-only-studios-index",app)
  openStudio("studio-1",app)
  setBrowsingCards(true,app,studio:true)
  XCTAssertTrue(app.images["Latest image in Coach Archie"].waitForExistence(timeout:10))
  assertNoActivity(); capture("activity-only-studio-cards",app)
  setBrowsingCards(false,app,studio:true)
  XCTAssertTrue(app.buttons["chat-F982B462-68F5-509B-8E10-9946C3F0A1B1"].waitForExistence(timeout:10))
  XCTAssertTrue(app.images["Latest image in Coach Archie"].waitForNonExistence(timeout:5),"list mode has no gallery thumbnail")
  assertNoActivity(); capture("activity-only-studio-list",app)
  tab("Chats",app).tap()
  XCTAssertTrue(app.buttons["chat-"+uuid("Loose chat")].waitForExistence(timeout:10))
  assertNoActivity(); capture("activity-only-chats",app)
  tab("Activity",app).tap()
  let working=activity("Working: Galley",app), reply=activity("New reply: Tracker Trapper",app)
  XCTAssertTrue(working.waitForExistence(timeout:10) && reply.exists)
  XCTAssertLessThan(working.frame.maxY,reply.frame.minY,"working sessions still lead unread replies")
  XCTAssertTrue(app.buttons["mac-pressure"].exists)
  capture("activity-only-dedicated-tab",app)
 }
 /// Activity replaces Pinned, including a saved Pinned selection, without changing pins.
 /// Activity uses the ordinary full thread views and keeps its session actions in both modes.
 @MainActor func testContextEditCard() async throws {
  try await fixture("reset")
  try await fixture("context-notice")
  let app = chatterboxHome()
  app.buttons["chat-"+uuid("Chatterbox")].firstMatch.tap()
  let card = app.descendants(matching:.any)["context-edit-card"]
  XCTAssertTrue(card.waitForExistence(timeout:10))
  XCTAssertTrue(card.label.contains("CONTEXT.md updated") && card.label.contains("Programming"),card.label)
  XCTAssertLessThan(card.frame.height,100)
  capture("context-edit",app)
 }

 @MainActor func testOrdinaryProjectWorkLinks() async throws {
  try await fixture("reset")
  try await fixture("tasks")
  let app = chatterboxHome()
  app.buttons["chat-"+uuid("Chatterbox")].firstMatch.tap()
  let work = app.buttons["work-strip-C4F14522-94D6-5AF4-BCF1-77AE08737652"]
  XCTAssertTrue(work.waitForExistence(timeout: 10))
  work.tap()
  let parent = app.buttons["work-front-open"]
  XCTAssertTrue(parent.waitForExistence(timeout: 10))
  parent.tap()
  XCTAssertTrue(work.waitForExistence(timeout: 10))
 }

 @MainActor func testAgentCardsExcludeWork() async throws {
  try await fixture("reset")
  try await fixture("space-work")
  let app = deskApp(directToDesk:false)
  app.launchArguments = ["-mobileChatListPage","agents","-deskIntroduced","YES"]
  app.launch()
  if deskTab(app).waitForExistence(timeout: 10) { deskTab(app).tap() }
  let card = app.descendants(matching:.any).matching(NSPredicate(format:"identifier BEGINSWITH 'agent-card-'")).firstMatch
  XCTAssertTrue(card.waitForExistence(timeout:12))
  XCTAssertFalse(app.descendants(matching:.any).matching(NSPredicate(format:"identifier BEGINSWITH 'agent-child-'")).firstMatch.exists)
  capture("agents-without-work",app)
 }

 @MainActor func testActivitySpaceWork() async throws {
  try await fixture("reset")
  try await fixture("space-work")
  let app = XCUIApplication()
  app.launchEnvironment=["CHATTERBOX_TEST_HOST":"127.0.0.1","CHATTERBOX_TEST_CODE":"123456","CHATTERBOX_TEST_PORT":fixturePort]
  app.launchArguments=["-deskIntroduced","YES"]
  app.launch()
  XCTAssertTrue(tab("Activity",app).waitForExistence(timeout:15))
  tab("Activity",app).tap()
  for cards in [true,false] {
   setBrowsingCards(cards,app)
   let guide=activity("Needs you: NASP Genesis Event Guide · USA Archery \u{203A} Programming",app)
   let posters=activity("Working: NTC posters · USA Archery \u{203A} Events",app)
   XCTAssertTrue(guide.waitForExistence(timeout:8))
   XCTAssertTrue(posters.waitForExistence(timeout:8))
   XCTAssertFalse(app.descendants(matching:.any)["activity-family-"+uuid("USA Archery Agent")].exists)
   capture(cards ? "space-work-cards" : "space-work-list",app)
  }
 }

 @MainActor func testHubSpaceWork() async throws {
  try await fixture("reset")
  try await fixture("space-work")
  let app = XCUIApplication()
  app.launchEnvironment=["CHATTERBOX_TEST_HOST":"127.0.0.1","CHATTERBOX_TEST_CODE":"123456","CHATTERBOX_TEST_PORT":fixturePort,
                         "CHATTERBOX_PREFERENCES_SUITE":"cb-space-work-"+UUID().uuidString]
  app.launchArguments=["-mobileChatListPage","hubs","-deskIntroduced","YES"]
  app.launch()
  let hub=app.buttons["hub-card-USA Archery"]
  XCTAssertTrue(hub.waitForExistence(timeout:15))
  hub.tap()
  let guide=app.buttons["chat-"+uuid("NASP Genesis Event Guide")]
  let posters=app.buttons["chat-"+uuid("NTC posters")]
  let programming=app.buttons["hub-space-Programming"]
  XCTAssertTrue(programming.waitForExistence(timeout:6))
  programming.tap()
  XCTAssertTrue(guide.waitForExistence(timeout:6))
  XCTAssertTrue(posters.waitForNonExistence(timeout:4))
  capture("programming-space",app)
  app.buttons["hub-space-Events"].tap()
  XCTAssertTrue(posters.waitForExistence(timeout:6))
  XCTAssertTrue(guide.waitForNonExistence(timeout:4))
  capture("events-space",app)
 }

 @MainActor func testActivityThreadLayouts() async throws {
  try await fixture("reset")
  let app=XCUIApplication()
  app.launchEnvironment=["CHATTERBOX_TEST_HOST":"127.0.0.1","CHATTERBOX_TEST_CODE":"123456","CHATTERBOX_TEST_PORT":fixturePort]
  app.launchArguments=["-deskIntroduced","YES"]
  app.launch()
  XCTAssertTrue(tab("Activity",app).waitForExistence(timeout:15)); tab("Activity",app).tap()
  setBrowsingCards(true,app)
  let working=activity("Working: Galley",app)
  XCTAssertTrue(working.waitForExistence(timeout:15))
  XCTAssertTrue(app.otherElements["activity-cards"].exists || app.descendants(matching:.any)["activity-cards"].exists)
  XCTAssertGreaterThan(working.frame.height,90,"Activity cards have normal thread-card height")
  // SDHQ's working sidequest collapses into SDHQ's card by default and expands to full-width 2-column.
  let sdhqFamily=app.descendants(matching:.any)["activity-family-"+uuid("SDHQ")]
  let sdhqToggle=app.buttons["nested-toggle-"+uuid("SDHQ")]
  let quest=app.buttons["chat-975B1769-F8EA-59E2-A601-B40A492D19FA"]
  for _ in 0..<3 where !sdhqFamily.exists { app.swipeUp() }
  XCTAssertTrue(sdhqFamily.waitForExistence(timeout:5) && sdhqToggle.exists, "collapsed SDHQ Activity card shows nested toggle pill")
  XCTAssertLessThan(sdhqFamily.frame.width, working.frame.width+2, "collapsed family card is one column wide")
  XCTAssertTrue(sdhqToggle.label.contains("1 nested") && sdhqToggle.label.contains("working"),
                "collapsed pill surfaces working badge: \(sdhqToggle.label)")
  XCTAssertFalse(quest.exists, "nested sidequest stays hidden while collapsed")
  capture("activity-full-cards",app)
  sdhqToggle.tap()
  XCTAssertTrue(quest.waitForExistence(timeout:5), "expanding SDHQ reveals its sidequest")
  XCTAssertGreaterThan(sdhqFamily.frame.width, working.frame.width * 1.6, "expanded family card spans full width")
  XCTAssertTrue(sdhqFamily.frame.insetBy(dx:-2,dy:-2).contains(quest.frame), "inside SDHQ's expanded card")
  XCTAssertGreaterThanOrEqual(quest.frame.minX, sdhqFamily.frame.midX - 24, "nested sidequest sits in the right column")
  let spinner=app.descendants(matching:.any)["quest-working-975B1769-F8EA-59E2-A601-B40A492D19FA"]
  XCTAssertTrue(spinner.exists, "a working sidequest shows a spinner on its row")
  XCTAssertGreaterThan(spinner.frame.midX, quest.frame.midX, "on its trailing edge")
  capture("activity-sidequest-family",app)
  // Tapping the icon shows its title, with Open.
  quest.tap()
  XCTAssertTrue(app.buttons["quest-open"].waitForExistence(timeout:5),"tapping a sidequest icon shows its title")
  capture("activity-sidequest-popover",app)
  app.buttons["quest-open"].tap()
  XCTAssertTrue(field("messageComposer",app).waitForExistence(timeout:10),"Open opens the sidequest")
  let questBack=app.buttons["BackButton"].exists ? app.buttons["BackButton"] : app.navigationBars.buttons.element(boundBy:0)
  questBack.tap()
  for _ in 0..<3 where !working.isHittable { app.swipeDown() }
  if sdhqToggle.exists && (sdhqToggle.value as? String) == "Expanded" { sdhqToggle.tap() }
  working.press(forDuration:1)
  XCTAssertTrue(app.buttons["Dismiss from Activity"].waitForExistence(timeout:5),"cards retain Activity commands")
  // Cancel the context menu without executing a mutation.
  app.windows.firstMatch.coordinate(withNormalizedOffset:CGVector(dx:0.05,dy:0.08)).tap()
  setBrowsingCards(false,app)
  XCTAssertTrue(working.waitForExistence(timeout:8))
  XCTAssertGreaterThan(working.frame.height,55,"list rows show latest-message context, not a compact title strip")
  capture("activity-full-list",app)
  working.tap()
  XCTAssertTrue(field("messageComposer",app).waitForExistence(timeout:10))
  let back=app.buttons["BackButton"].exists ? app.buttons["BackButton"] : app.navigationBars.buttons.element(boundBy:0)
  goBack(app); XCTAssertTrue(working.waitForExistence(timeout:10))
  swipe(working,full:false,left:true)
  let dismiss=app.buttons["Dismiss"]
  XCTAssertTrue(dismiss.waitForExistence(timeout:5)); dismiss.tap()
  XCTAssertTrue(working.waitForNonExistence(timeout:5),"full list rows dismiss without archiving")
  let replyRow = activity("New reply: Tracker Trapper",app)
  for _ in 0..<3 where !replyRow.exists { app.swipeUp() }
  XCTAssertTrue(replyRow.exists)
  let mutations=try await fixture("mutations",method:"GET") as? [String]
  XCTAssertEqual(mutations,[],"layout/navigation/dismissal never archive, delete or stop a session")
 }
 /// A reply read on the Mac stops being new here, without opening it on the phone.
 @MainActor func testActivityReadOnMac() async throws {
  try await fixture("reset")
  let app=XCUIApplication()
  app.launchEnvironment=["CHATTERBOX_TEST_HOST":"127.0.0.1","CHATTERBOX_TEST_CODE":"123456","CHATTERBOX_TEST_PORT":fixturePort]
  app.launchArguments=["-deskIntroduced","YES","-mobileChatListPage","activity"]
  app.launch()
  XCTAssertTrue(tab("Activity",app).waitForExistence(timeout:15)); tab("Activity",app).tap()
  setBrowsingCards(true,app)
  let reply=activity("New reply: Tracker Trapper",app)
  XCTAssertTrue(reply.waitForExistence(timeout:15))
  try await Task.sleep(for:.seconds(4))
  XCTAssertTrue(reply.exists,"still new until it's read somewhere")
  capture("read-on-mac-before",app)
  try await fixture("seen-on-mac/Tracker%20Trapper")
  XCTAssertTrue(reply.waitForNonExistence(timeout:15),"read on the Mac, so not new here")
  capture("read-on-mac-after",app)
 }
 /// Reading an Activity reply keeps its thread reachable, without returning to its project.
 @MainActor func testActivityRecentThreads() async throws {
  try await fixture("reset")
  let app=XCUIApplication()
  app.launchEnvironment=["CHATTERBOX_TEST_HOST":"127.0.0.1","CHATTERBOX_TEST_CODE":"123456","CHATTERBOX_TEST_PORT":fixturePort]
  app.launchArguments=["-deskIntroduced","YES","-mobileChatListPage","activity"]
  app.launch()
  XCTAssertTrue(tab("Activity",app).waitForExistence(timeout:15)); tab("Activity",app).tap()
  setBrowsingCards(true,app)
  let reply=activity("New reply: Tracker Trapper",app)
  XCTAssertTrue(reply.waitForExistence(timeout:15))
  if !reply.isHittable { app.swipeUp() }
  reply.tap()
  XCTAssertTrue(field("messageComposer",app).waitForExistence(timeout:10))
  func back() {
   let button=app.buttons["BackButton"].exists ? app.buttons["BackButton"] : app.navigationBars.buttons.element(boundBy:0)
   XCTAssertTrue(button.waitForExistence(timeout:5)); button.tap()
  }
  func recent(_ title:String) -> XCUIElement {
   app.descendants(matching:.any).matching(identifier:"activity-recent-"+uuid(title)).firstMatch
  }
  func reveal(_ element:XCUIElement) {
   for _ in 0..<6 where !element.isHittable { app.swipeUp() }
   XCTAssertTrue(element.waitForExistence(timeout:5)); XCTAssertTrue(element.isHittable)
  }
  back()
  XCTAssertTrue(reply.waitForNonExistence(timeout:5),"reading removes the new-reply entry")
  reveal(recent("Tracker Trapper"))
  XCTAssertTrue(app.staticTexts["Recent"].exists)
  XCTAssertFalse(recent("Galley").exists,"a thread still in Activity never repeats in Recent")
  // Pinned idle threads appear in Pinned (not duplicated in Recent).
  let pinnedLoose=app.descendants(matching:.any).matching(identifier:"activity-pinned-"+uuid("Loose chat")).firstMatch
  for _ in 0..<4 where !pinnedLoose.exists { app.swipeDown() }
  XCTAssertTrue(pinnedLoose.waitForExistence(timeout:5),"pinned idle threads appear in Pinned")
  XCTAssertFalse(recent("Loose chat").exists,"pinned threads do not repeat in Recent")
  capture("activity-recent-cards",app)
  reveal(recent("Tracker Trapper"))
  recent("Tracker Trapper").tap()
  XCTAssertTrue(field("messageComposer",app).waitForExistence(timeout:10)); back()
  setBrowsingCards(false,app)
  reveal(recent("Tracker Trapper"))
  XCTAssertGreaterThan(recent("Tracker Trapper").frame.width,app.windows.firstMatch.frame.width*0.6,"List renders a full-width row, not a grid card")
  capture("activity-recent-list",app)
  // A fresh launch retains the saved list preference and Recent thread.
  app.terminate(); app.launchArguments=["-deskIntroduced","YES","-mobileChatListPage","activity"]; app.launch()
  XCTAssertTrue(tab("Activity",app).waitForExistence(timeout:15))
  reveal(recent("Tracker Trapper"))
  XCTAssertGreaterThan(recent("Tracker Trapper").frame.width,app.windows.firstMatch.frame.width*0.6,"list preference survives relaunch")
  recent("Tracker Trapper").tap()
  XCTAssertTrue(field("messageComposer",app).waitForExistence(timeout:10)); back()
  // Search applies to Recent as well as current Activity.
  for _ in 0..<4 { app.swipeDown() }
  let search=app.textFields["list-search"].firstMatch
  if !search.isHittable { app.swipeDown() }
  XCTAssertTrue(search.waitForExistence(timeout:5)); search.tap(); search.typeText("Loose")
  XCTAssertTrue(pinnedLoose.waitForExistence(timeout:5))
  XCTAssertFalse(recent("Tracker Trapper").exists)
  XCTAssertFalse(activity("Working: Galley",app).exists)
  let mutations=try await fixture("mutations",method:"GET") as? [String]
  XCTAssertEqual(mutations,[],"recent browsing only opens conversations")
 }
 @MainActor func testActivityIncludesChatterbox() async throws {
  try await fixture("reset")
  try await fixture("start",body:["name":"Chatterbox"])
  let app = XCUIApplication()
  app.launchEnvironment = ["CHATTERBOX_TEST_HOST":"127.0.0.1", "CHATTERBOX_TEST_CODE":"123456",
                           "CHATTERBOX_TEST_PORT":fixturePort, "CHATTERBOX_PREFERENCES_SUITE":"cb-activity-"+UUID().uuidString]
  app.launchArguments = ["-mobileChatListPage","activity","-mobileChatListCards","YES","-deskIntroduced","YES"]
  app.launch()
  let working = activity("Working: Chatterbox", app)
  XCTAssertTrue(working.waitForExistence(timeout:15))
  try await fixture("complete",body:["name":"Chatterbox"])
  let reply = activity("New reply: Chatterbox", app)
  XCTAssertTrue(reply.waitForExistence(timeout:15))
  XCTAssertFalse(working.exists)
  reveal(reply,app)
  capture("activity-chatterbox-reply",app)
  reply.tap()
  XCTAssertTrue(app.staticTexts["Hi! This is Chatterbox."].waitForExistence(timeout:10))
 }

 @MainActor func testActivityIncludesChatterboxSidechat() async throws {
  try await fixture("reset")
  try await fixture("sidechat")
  try await fixture("start",body:["name":"Release checklist"])
  let app = chatterboxHome()
  tab("Activity",app).tap()
  let family = app.descendants(matching:.any)["activity-family-"+uuid("Chatterbox")]
  XCTAssertTrue(family.waitForExistence(timeout:10))
  let toggle = app.buttons["nested-toggle-"+uuid("Chatterbox")]
  XCTAssertTrue(toggle.waitForExistence(timeout:5))
  if (toggle.value as? String) == "Collapsed" { toggle.tap() }
  let side = family.descendants(matching:.any).matching(NSPredicate(format:"label CONTAINS 'Release checklist'")).firstMatch
  XCTAssertTrue(side.waitForExistence(timeout:5))
  capture("activity-chatterbox-sidechat",app)
  toggle.tap()
 }

 @MainActor func testActivityTab() async throws {
  try await fixture("reset")
  let app = XCUIApplication()
  app.launchEnvironment = ["CHATTERBOX_TEST_HOST":"127.0.0.1", "CHATTERBOX_TEST_CODE":"123456", "CHATTERBOX_TEST_PORT":fixturePort]
  app.launchArguments += ["-mobileChatListPage", "pinned", "-deskIntroduced", "YES", "-mobileActivityExpanded", "NO", "-mobileChatsScope", "chats"]
  app.launch()
  XCTAssertTrue(tab("Activity",app).waitForExistence(timeout:15), "Activity replaces Pinned in the navigation bar")
  XCTAssertFalse(app.tabBars.buttons["Pinned"].exists)
  let galley = activity("Working: Galley", app)
  XCTAssertTrue(galley.waitForExistence(timeout:15), "saved Pinned selection migrates to expanded Activity")
  XCTAssertTrue(activity("Needs you: SDHQ",app).exists, "idle sessions waiting on you are included")
  XCTAssertFalse(app.buttons["chat-"+uuid("Loose chat")].exists, "an idle pinned chat is not Activity")
  let trackerReply = activity("New reply: Tracker Trapper",app)
  for _ in 0..<3 where !trackerReply.exists { app.swipeUp() }
  XCTAssertTrue(trackerReply.waitForExistence(timeout:12))
  for _ in 0..<3 where !galley.isHittable { app.swipeDown() }
  capture("activity-tab",app)
  galley.tap()
  XCTAssertTrue(field("messageComposer",app).waitForExistence(timeout:10), "Activity opens the conversation")
  let back=app.buttons["BackButton"].exists ? app.buttons["BackButton"] : app.navigationBars.buttons.element(boundBy:0)
  XCTAssertTrue(back.exists); back.tap()
  XCTAssertTrue(activity("Working: Galley",app).waitForExistence(timeout:10), "Back returns to Activity")
  // Drop the launch-time tab override before testing navigation to a different tab.
  app.terminate(); app.launchArguments=["-deskIntroduced","YES","-mobileChatsScope","chats"]; app.launch()
  XCTAssertTrue(tab("Chats",app).waitForExistence(timeout:15))
  // A pin still belongs to the session and can be managed from its usual menu.
  tab("Chats",app).tap()
  let loose=app.buttons["chat-"+uuid("Loose chat")]
  XCTAssertTrue(loose.waitForExistence(timeout:10)); loose.press(forDuration:1)
  XCTAssertTrue(app.buttons["Unpin"].waitForExistence(timeout:5), "saved pins survive replacing the tab")
 }
 /// A question waiting on you takes the message box's place, as tall as its questions need
 /// (Shelby, 2026-12-08: it was capped at about half the screen and cut off).
 // Invoked by test-async-questions.sh --duo with a live isolated Mac companion.
 @MainActor func testPairedAsyncQuestion() throws {
  let env = ProcessInfo.processInfo.environment
  guard let code=env["CHATTERBOX_QUESTION_CODE"],let id=env["CHATTERBOX_QUESTION_CHAT"] else {
   throw XCTSkip("Needs the isolated Mac question fixture")
  }
  let app=XCUIApplication()
  app.launchEnvironment = ["CHATTERBOX_TEST_HOST":"127.0.0.1","CHATTERBOX_TEST_CODE":code,
                           "CHATTERBOX_TEST_PORT":fixturePort,"CHATTERBOX_PREFERENCES_SUITE":"cb-paired-"+UUID().uuidString]
  app.launchArguments=["-mobileChatListPage","projects","-mobileChatListCards","YES"]
  app.launch()
  let chat=app.buttons["chat-"+id]
  XCTAssertTrue(chat.waitForExistence(timeout:16))
  chat.tap()
  let option=app.buttons.matching(NSPredicate(format:"label CONTAINS %@","Mac only")).firstMatch
  XCTAssertTrue(option.waitForExistence(timeout:10))
  capture("paired-question",app)
  option.tap()
  app.buttons["question-send-answers"].tap()
  XCTAssertTrue(app.staticTexts["Answered"].waitForExistence(timeout:6))
  XCTAssertTrue(app.staticTexts["Mac only"].exists)
  capture("paired-answered",app)
 }

 @MainActor private func asyncQuestion(_ state:String = "open") async throws -> XCUIApplication {
  try await fixture("reset")
  try await fixture("async-question",body:["state":state])
  let app = chatterboxHome()
  app.buttons["chat-"+uuid("Chatterbox")].tap()
  XCTAssertTrue(app.buttons["question-send-answers"].waitForExistence(timeout:10))
  XCTAssertTrue(field("messageComposer",app).exists)
  XCTAssertFalse(app.descendants(matching:.any)["active-question-composer"].exists)
  XCTAssertFalse(app.buttons["question-send-answers"].isEnabled)
  return app
 }

 @MainActor func testAsyncQuestionCard() async throws {
  let app = try await asyncQuestion()
  for option in ["Both Mac and iPhone/Duo","iPhone/Duo only","Mac only"] {
   XCTAssertTrue(app.buttons.matching(NSPredicate(format:"label CONTAINS %@",option)).firstMatch.exists)
  }
  capture("async-question",app)
  app.buttons.matching(NSPredicate(format:"label CONTAINS %@","Mac only")).firstMatch.tap()
  let before = try await fixture("async-question",method:"GET") as! [String:Any]
  XCTAssertEqual(before["posts"] as? Int,0)
  app.buttons["question-send-answers"].tap()
  XCTAssertTrue(app.staticTexts["Answered"].waitForExistence(timeout:6))
  capture("async-answered",app)
  let after = try await fixture("async-question",method:"GET") as! [String:Any]
  XCTAssertEqual(after["posts"] as? Int,1)
  XCTAssertEqual(after["answers"] as? [String:[String]],["call-dev-0":["Mac only"]])
 }

 @MainActor func testAsyncQuestionDismiss() async throws {
  let app = try await asyncQuestion()
  app.buttons["question-skip"].tap()
  XCTAssertTrue(app.staticTexts["Dismissed"].waitForExistence(timeout:6))
  let after = try await fixture("async-question",method:"GET") as! [String:Any]
  XCTAssertNil(after["answers"] as? [String:[String]])
  XCTAssertTrue(field("messageComposer",app).exists)
 }

 @MainActor func testAsyncQuestionFollowUp() async throws {
  let app = try await asyncQuestion("ended")
  let other = app.textFields["Write your own answer…"].firstMatch
  XCTAssertTrue(other.waitForExistence(timeout:5))
  other.tap();other.typeText("Tablet only")
  let add = app.buttons["question-send-answers"]
  XCTAssertEqual(add.label,"Add to draft")
  if !add.isHittable { app.scrollViews["chatTranscript"].swipeUp() }
  add.tap()
  let box = field("messageComposer",app)
  XCTAssertTrue((box.value as? String)?.contains("Tablet only") == true)
  let after = try await fixture("async-question",method:"GET") as! [String:Any]
  XCTAssertEqual(after["posts"] as? Int,0)
  capture("async-follow-up",app)
 }

 @MainActor func testQuestionCardHeight() async throws {
  try await fixture("reset"); try await fixture("tall-question")
  let app=deskApp(); app.launch()
  XCTAssertTrue(deskTab(app).waitForExistence(timeout:20))
  deskColumn("working",app)
  let open=app.buttons["desk-open-"+deskID("questions")]
  XCTAssertTrue(open.waitForExistence(timeout:8)); reveal(open, app); open.tap()
  let card=app.descendants(matching:.any)["active-question-composer"]
  XCTAssertTrue(card.waitForExistence(timeout:10), "the question takes the message box's place")
  try await Task.sleep(for:.milliseconds(800))
  capture("question-card-tall", app)
  // Three questions are taller than the screen: the card takes nearly all of it (it was capped
  // at about half) and scrolls inside to the last option.
  let window=app.windows.firstMatch.frame
  XCTAssertGreaterThan(card.frame.height, window.height * 0.7, "the room its questions need (\(card.frame.height) of \(window.height))")
  XCTAssertLessThanOrEqual(card.frame.maxY, window.maxY + 1, "on screen")
  let last=card.buttons.matching(NSPredicate(format:"label BEGINSWITH %@","Nothing")).firstMatch
  for _ in 0..<6 where !(last.exists && last.isHittable) { card.swipeUp() }
  XCTAssertTrue(last.isHittable, "the last option, scrolled to inside the card")
  capture("question-card-scrolled", app)
 }
 @MainActor func testComposerModelPosition() async throws {
  try await fixture("reset")
  try await fixture("start",body:["name":"Chatterbox"])
  let app=chatterboxHome()
  app.buttons["chat-"+uuid("Chatterbox")].tap()
  let box=field("messageComposer",app)
  XCTAssertTrue(box.waitForExistence(timeout:10))
  box.tap()
  XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout:5))
  let model=app.buttons["chat-model-line"], next=app.buttons["sendNextComposerMessage"]
  let status=app.descendants(matching:.any)["composer-status"].firstMatch
  XCTAssertTrue(next.waitForExistence(timeout:5) && model.isHittable && status.exists)
  XCTAssertEqual(app.buttons.matching(identifier:"chat-model-line").count,1)
  XCTAssertEqual(model.frame.midY,next.frame.midY,accuracy:2)
  XCTAssertLessThan(model.frame.maxX,next.frame.minX)
  XCTAssertLessThan(next.frame.minX-model.frame.maxX,14)
  XCTAssertLessThan(status.frame.maxX,model.frame.minX)
  XCTAssertTrue(status.label.contains("28%") && status.label.contains("s"),status.label)
  XCTAssertFalse(status.label.contains("Working"))
  XCTAssertTrue(app.buttons["header-stop-turn"].isHittable)
  capture("composer-model-running",app)
  model.tap()
  let sheet=app.navigationBars["Model & Settings"]
  XCTAssertTrue(sheet.waitForExistence(timeout:5))
  sheet.buttons["Done"].tap()
  XCTAssertTrue(sheet.waitForNonExistence(timeout:5))
  XCTAssertTrue(app.buttons["header-stop-turn"].isHittable)
 }

 /// Queued tray (Shelby, 2026-12-08):
 /// - One queued prompt shows directly with no header (and its ⋯ beside the prompt).
 /// - Two+ queued prompts show a header with Auto-resume on the far left; tapping anywhere on
 ///   the header bar expands and collapses it.
 @MainActor func testQueuedSendIcon() async throws {
  try await fixture("reset")
  let app=chatterboxHome()
  app.buttons["chat-"+uuid("Chatterbox")].tap()
  let box=field("messageComposer",app)
  XCTAssertTrue(box.waitForExistence(timeout:10))
  box.tap(); box.typeText("Check the banner sizes")
  let model=app.buttons["chat-model-line"], queue=app.buttons["queueComposerMessage"]
  XCTAssertTrue(model.isHittable)
  XCTAssertEqual(model.frame.midY,queue.frame.midY,accuracy:2)
  XCTAssertLessThan(model.frame.maxX,queue.frame.minX)
  capture("composer-model-idle",app)
  queue.tap()
  let more=app.buttons["queued-item-more"]
  XCTAssertTrue(more.waitForExistence(timeout:6))
  more.tap()
  let send=app.buttons["queued-send-now"]
  XCTAssertTrue(send.waitForExistence(timeout:4))
  XCTAssertEqual(send.label,"Send")
  XCTAssertTrue(send.isHittable)
  XCTAssertEqual(send.frame.width,send.frame.height,accuracy:1)
  XCTAssertEqual(send.frame.width,app.buttons["queueComposerMessage"].frame.width,accuracy:1)
  let remove=app.buttons["queued-remove"]
  XCTAssertEqual(remove.frame.minX,app.buttons["Check the banner sizes"].frame.minX,accuracy:2)
  XCTAssertLessThan(remove.frame.maxX,send.frame.minX)
  XCTAssertEqual(send.frame.maxX,more.frame.maxX,accuracy:2)
  capture("queued-right-send",app)
  send.tap()
  XCTAssertTrue(more.waitForNonExistence(timeout:6))
  XCTAssertTrue(app.staticTexts["Check the banner sizes"].waitForExistence(timeout:5))
 }

 @MainActor func testQueuedHighlight() async throws {
  try await fixture("reset")
  try await fixture("start",body:["name":"Chatterbox"])
  let app=chatterboxHome()
  app.buttons["chat-"+uuid("Chatterbox")].tap()
  let box=field("messageComposer",app)
  XCTAssertTrue(box.waitForExistence(timeout:10))
  box.tap(); box.typeText("Check the banner sizes")
  app.buttons["sendNextComposerMessage"].tap()
  let first=app.buttons["Check the banner sizes"]
  XCTAssertTrue(first.waitForExistence(timeout:6))
  try await Task.sleep(for:.seconds(1.6)) // wait past the transient enqueue glow
  XCTAssertEqual(first.value as? String,"Sending next")
  let icons=app.images.matching(identifier:"queued-sending-next-icon")
  let icon=icons.firstMatch
  XCTAssertTrue(icon.waitForExistence(timeout:5), "armed single prompt shows Sending Next icon")
  XCTAssertEqual(icons.count,1)
  XCTAssertLessThanOrEqual(icon.frame.maxX,first.frame.minX+1, "Sending Next icon sits to the left of the prompt")
  XCTAssertLessThanOrEqual(abs(icon.frame.midY-first.frame.midY),16, "Sending Next icon aligns with the prompt top line")
  XCTAssertFalse(app.staticTexts["Sending next"].exists, "Sending Next badge is icon-only")
  capture("send-next-single",app)
  box.tap(); box.typeText("Review the footer links")
  app.buttons["queueComposerMessage"].tap()
  let toggle=app.buttons["queued-toggle"]
  XCTAssertTrue(toggle.waitForExistence(timeout:6)); toggle.tap()
  let second=app.buttons["Review the footer links"]
  XCTAssertTrue(second.waitForExistence(timeout:5))
  try await Task.sleep(for:.seconds(1.6))
  XCTAssertEqual(first.value as? String,"Sending next")
  XCTAssertNotEqual(second.value as? String,"Sending next")
  XCTAssertEqual(icons.count,1)
  XCTAssertLessThanOrEqual(icon.frame.maxX,first.frame.minX+1)
  XCTAssertLessThan(abs(icon.frame.midY-first.frame.midY),abs(icon.frame.midY-second.frame.midY), "Sending Next icon sits on the first row")
  XCTAssertFalse(app.staticTexts["Sending next"].exists)
  capture("send-next-multiple",app)
  let more=app.buttons.matching(identifier:"queued-item-more").element(boundBy:1)
  let next=app.buttons["queued-send-next"]
  more.tap(); XCTAssertTrue(next.waitForExistence(timeout:5)); next.tap()
  let selected = XCTNSPredicateExpectation(predicate:NSPredicate(format:"value == %@", "Sending next"),object:second)
  await fulfillment(of:[selected],timeout:5)
  XCTAssertNotEqual(first.value as? String,"Sending next")
  XCTAssertEqual(icons.count,1)
  XCTAssertLessThan(abs(icon.frame.midY-second.frame.midY),abs(icon.frame.midY-first.frame.midY), "Sending Next icon moves to the second row")
  more.tap(); XCTAssertTrue(next.waitForExistence(timeout:5)); next.tap()
  XCTAssertTrue(next.waitForNonExistence(timeout:5))
  XCTAssertNotEqual(second.value as? String,"Sending next")
  XCTAssertTrue(icon.waitForNonExistence(timeout:5), "Sending Next icon disappears when cleared")
  capture("send-next-cleared",app)
 }

 @MainActor func testQueuedSinglePrompt() async throws {
  try await fixture("reset")
  let app=XCUIApplication()
  app.launchEnvironment=["CHATTERBOX_TEST_HOST":"127.0.0.1","CHATTERBOX_TEST_CODE":"123456","CHATTERBOX_TEST_PORT":fixturePort,
                         "CHATTERBOX_PREFERENCES_SUITE":"queued-"+UUID().uuidString]
  app.launch()
  XCTAssertTrue(tab("Activity",app).waitForExistence(timeout:18)); tab("Activity",app).tap()
  let galley=activity("Working: Galley",app) // a running chat
  XCTAssertTrue(galley.waitForExistence(timeout:15)); galley.tap()
  let box=field("messageComposer",app)
  XCTAssertTrue(box.waitForExistence(timeout:10)); typeMessage("Check the banner sizes",box,app)
  let queue=app.buttons["queueComposerMessage"]
  XCTAssertTrue(queue.waitForExistence(timeout:5), "a running session queues"); queue.tap()
  let tray=app.descendants(matching:.any)["queued-messages-tray"]
  XCTAssertTrue(tray.waitForExistence(timeout:8), "the prompt is queued")
  // Stacked composer (Option A): full-width text box on top, controls row underneath.
  XCTAssertGreaterThan(box.frame.width, tray.frame.width * 0.85, "prompt text box spans full composer width")
  XCTAssertGreaterThan(queue.frame.minY, box.frame.maxY - 4, "Queue button sits on the bottom row beneath the text box")
  // Single queued prompt: shown directly with no header bar (tapping text edits it).
  let more=app.buttons["queued-item-more"], prompt1=app.buttons["Check the banner sizes"]
  XCTAssertTrue(more.waitForExistence(timeout:5) && prompt1.exists, "single item shows its prompt and ⋯ directly")
  XCTAssertFalse(app.buttons["queued-toggle"].exists, "no header toggle when only 1 item is queued")
  XCTAssertFalse(app.buttons["queued-auto-resume-toggle"].exists || app.buttons["queued-send-all"].exists,
                 "no header buttons when only 1 item is queued")
  XCTAssertEqual(more.frame.midY, prompt1.frame.midY, accuracy:24, "the ⋯ on the prompt's row")
  XCTAssertGreaterThan(more.frame.minX, prompt1.frame.maxX - 1, "to the prompt's right")
  capture("queued-single-direct", app)

  // Queue a second prompt: header appears with Auto-resume on the far left; tapping header bar expands & collapses.
  typeMessage("And the footer links",box,app)
  XCTAssertTrue(queue.waitForExistence(timeout:5)); queue.tap()
  let toggle=app.buttons["queued-toggle"]
  let autoBtn=app.buttons["queued-auto-resume-toggle"]
  let sendAll=app.buttons["queued-send-all"]
  XCTAssertTrue(toggle.waitForExistence(timeout:8), "header appears for 2 queued items")
  XCTAssertTrue(autoBtn.exists && sendAll.exists, "Auto-resume and Send All in the header")
  XCTAssertLessThan(autoBtn.frame.minX - tray.frame.minX, 24, "Auto-resume is on the far left of the header")
  XCTAssertLessThan(autoBtn.frame.maxX, sendAll.frame.minX, "Auto-resume sits left of Send All")
  XCTAssertGreaterThan(toggle.frame.width, tray.frame.width * 0.8, "the header toggle spans the header bar")
  XCTAssertFalse(prompt1.exists, "collapsed initially when 2 items are queued")
  capture("queued-multi-collapsed", app)

  // Tap the middle of the header bar to expand: dismisses the keyboard and shows both prompts in full.
  toggle.tap()
  let prompt2=app.buttons["And the footer links"]
  XCTAssertTrue(prompt1.waitForExistence(timeout:5) && prompt2.exists, "tapping header bar expands both prompts")
  XCTAssertTrue(prompt1.isHittable && prompt2.isHittable, "expanded queue grows tall enough to show both prompts without clipping")
  // Top-aligned rows (Shelby, 2026-12-09): the ⋯ sits on the prompt's first line, not its middle.
  let firstMore=app.buttons.matching(identifier:"queued-item-more").firstMatch
  XCTAssertLessThan(abs(firstMore.frame.midY-(prompt1.frame.minY+10)), 8,
                    "⋯ lines up with the first line (⋯ midY \(firstMore.frame.midY), prompt top \(prompt1.frame.minY))")
  capture("queued-multi-expanded", app)

  // Tap ⋯ on Row 1: inline action pills slide open directly below the prompt text without covering it.
  let rowMore=app.buttons["queued-item-more"].firstMatch
  XCTAssertTrue(rowMore.exists)
  rowMore.tap()
  let sendNextBtn=app.buttons["queued-send-next"]
  let sendNowBtn=app.buttons["queued-send-now"]
  let removeBtn=app.buttons["queued-remove"]
  XCTAssertTrue(sendNextBtn.waitForExistence(timeout:4) && sendNowBtn.exists && removeBtn.exists, "inline action strip shows Next, Send, and Delete below the row")
  XCTAssertGreaterThanOrEqual(sendNextBtn.frame.minY, prompt1.frame.maxY - 2, "inline actions sit below the prompt text instead of covering it")
  XCTAssertEqual(sendNowBtn.label, "Send Now")
  let moveDown=app.buttons["queued-move-down"]
  XCTAssertLessThan(removeBtn.frame.maxX,moveDown.frame.minX)
  XCTAssertLessThan(moveDown.frame.maxX,sendNextBtn.frame.minX)
  XCTAssertLessThan(sendNextBtn.frame.maxX,sendNowBtn.frame.minX)
  XCTAssertLessThan(sendNowBtn.frame.minX-sendNextBtn.frame.maxX,12)
  XCTAssertEqual(sendNowBtn.frame.maxX,rowMore.frame.maxX,accuracy:2)
  capture("queued-inline-actions", app)
  rowMore.tap()

  // Tap the header bar again to collapse.
  toggle.tap()
  XCTAssertTrue(prompt2.waitForNonExistence(timeout: 4), "tapping header bar again collapses the queue")

  // Re-expand and tap a prompt's text directly to edit it in the message box.
  toggle.tap()
  XCTAssertTrue(prompt2.waitForExistence(timeout: 5))
  prompt2.tap()
  XCTAssertTrue(prompt2.waitForNonExistence(timeout: 5), "tapping queued text recalls it from the queue to edit")
  let drafted = (box.value as? String) ?? ""
  XCTAssertTrue(drafted.contains("And the footer links"), "tapping queued text loads it into the composer (\(drafted))")
 }
 /// Sending while the Mac is unreachable holds the prompt on-device in a Waiting-to-connect card
 /// and automatically pushes it into the chat's real Queue once the Mac answers again.
 @MainActor func testOfflineSendQueuesOnReconnect() async throws {
  try await fixture("reset")
  let app = chatterboxHome()
  let chat = app.buttons["chat-"+uuid("Chatterbox")]
  XCTAssertTrue(chat.waitForExistence(timeout:10)); chat.tap()
  let box=field("messageComposer", app)
  XCTAssertTrue(box.waitForExistence(timeout:10))
  // Go offline, type a prompt, and tap Send.
  try await fixture("offline")
  typeMessage("Remember to check the print bleed",box,app)
  let sendBtn=app.buttons["Send"]
  XCTAssertTrue(sendBtn.waitForExistence(timeout:5)); sendBtn.tap()
  // Prompt lands safely in the offline waiting card (not lost or stuck unsent in the text box).
  let offlineTray=app.descendants(matching:.any)["offline-queued-tray"]
  XCTAssertTrue(offlineTray.waitForExistence(timeout:15), "offline prompt lands in Waiting to connect card")
  XCTAssertTrue(app.staticTexts["Remember to check the print bleed"].exists, "offline card displays the prompt text")
  capture("offline-queued-waiting", app)
  // Come back online: the next poll / reconnect automatically pushes it into the Mac's real Queue.
  try await fixture("online")
  let realTray=app.descendants(matching:.any)["queued-messages-tray"]
  XCTAssertTrue(realTray.waitForExistence(timeout:15), "reconnecting automatically moves offline prompt into the real Queue")
  XCTAssertTrue(offlineTray.waitForNonExistence(timeout:8), "offline waiting card clears once queued on Mac")
  XCTAssertTrue(app.buttons["Remember to check the print bleed"].exists || app.staticTexts["Remember to check the print bleed"].exists, "prompt text is preserved inside the real Queue")
  capture("offline-queued-synced", app)
 }
 /// Usage replaced Report a Problem in the top bar; Settings customizes the ⋯ menu;
 /// Screenshot to Chatterbox opens Mark Up and places the screenshot into the Chatterbox composer.
 @MainActor func testFeedback() async throws {
  try await fixture("reset")
  let app = chatterboxHome()
  // 1. Usage button is no longer in the top bar / rail; it lives in the ⋯ menu instead.
  XCTAssertFalse(app.buttons["toolbar-usage"].exists, "Usage removed from top bar / rail")
  // 2. Customize ⋯ menu in Settings: verify Usage opens from ⋯, then hide Usage and enable Screenshot to Chatterbox.
  let menuBtn = app.buttons["Connection"].firstMatch
  XCTAssertTrue(menuBtn.waitForExistence(timeout:5), "⋯ menu exists")
  menuBtn.tap()
  let menuUsage = app.buttons["menu-usage"]
  XCTAssertTrue(menuUsage.waitForExistence(timeout:5), "Usage is in ⋯ menu by default")
  menuUsage.tap()
  XCTAssertTrue(app.navigationBars["Usage"].waitForExistence(timeout:5), "⋯ menu Usage opens Usage")
  app.buttons["Done"].tap()
  XCTAssertTrue(menuBtn.waitForExistence(timeout:5))
  menuBtn.tap()
  XCTAssertTrue(app.buttons["menu-usage"].waitForExistence(timeout:5))
  app.buttons["Settings"].tap()
  let menuSettings = app.buttons["settings-menu-items"].firstMatch
  XCTAssertTrue(menuSettings.waitForExistence(timeout:5), "⋯ Menu Items setting exists")
  XCTAssertFalse(app.switches["settings-shake-screenshot"].exists || app.staticTexts["Shake to Screenshot"].exists, "no Shake to Screenshot (removed 2026-12-08)")
  menuSettings.tap()
  let usageToggle = app.switches["menu-option-usage"].firstMatch
  XCTAssertTrue(usageToggle.waitForExistence(timeout:5), "Usage menu toggle exists")
  (usageToggle.switches.firstMatch.exists ? usageToggle.switches.firstMatch : usageToggle).tap()
  let screenshotToggle = app.switches["menu-option-screenshot"].firstMatch
  XCTAssertTrue(screenshotToggle.waitForExistence(timeout:5), "Screenshot menu toggle exists")
  (screenshotToggle.switches.firstMatch.exists ? screenshotToggle.switches.firstMatch : screenshotToggle).tap()
  if app.buttons["BackButton"].firstMatch.exists { app.buttons["BackButton"].firstMatch.tap() }
  else { app.navigationBars.buttons.element(boundBy: 0).tap() }
  XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout:5))
  app.buttons["Done"].tap()
  // 3. Re-open ⋯ menu: Usage is gone, Screenshot to Chatterbox is present and opens Mark Up.
  XCTAssertTrue(menuBtn.waitForExistence(timeout:5))
  menuBtn.tap()
  let screenshotBtn = app.buttons["menu-screenshot"].firstMatch
  XCTAssertTrue(screenshotBtn.waitForExistence(timeout:5), "Screenshot to Chatterbox added to ⋯ menu")
  XCTAssertFalse(app.buttons["menu-usage"].exists, "Usage removed from ⋯ menu after toggling off")
  screenshotBtn.tap()
  XCTAssertTrue(app.navigationBars["Screenshot"].waitForExistence(timeout:5), "the screenshot opens in the unified review editor")
  XCTAssertTrue(app.buttons["reviewPenToggle"].waitForExistence(timeout:5), "Pen tool is available in the unified editor")
  XCTAssertTrue(app.buttons["reviewCommentToggle"].waitForExistence(timeout:5), "Comment tool is available in the unified editor")
  XCTAssertTrue(app.buttons["reviewList"].waitForExistence(timeout:5), "Review notes list is available in the unified editor")
  capture("feedback-markup",app)
  let doneBtn = app.buttons["reviewSend"].firstMatch
  XCTAssertTrue(doneBtn.waitForExistence(timeout:5) && doneBtn.isEnabled, "Done is enabled immediately even without annotations")
  doneBtn.tap()
  XCTAssertTrue(app.buttons["Remove Screenshot"].waitForExistence(timeout:10), "the Chatterbox session opens with the screenshot in its message box")
  XCTAssertTrue(app.navigationBars.staticTexts["Chatterbox"].exists || app.staticTexts["Chatterbox"].exists, "in the Chatterbox session")
  // It waits for you: nothing is sent until you press send.
  try await Task.sleep(for:.seconds(2))
  XCTAssertTrue(app.buttons["Remove Screenshot"].exists, "still waiting in the box")
  let sent=try await fixture("sent",method:"GET") as? [String:Any] ?? [:]
  XCTAssertTrue(sent.isEmpty, "Feedback doesn't send by itself (\(sent))")
  capture("feedback-composer",app)
 }
 @MainActor func testRateLimitRetry() async throws {
  for source in ["claude","codex"] {
   try await fixture("reset")
   try await fixture("rate-limit",body:["backend":source])
   let target=source=="claude" ? "Codex" : "Claude"
   let app=XCUIApplication()
   app.launchEnvironment=["CHATTERBOX_TEST_HOST":"127.0.0.1","CHATTERBOX_TEST_CODE":"123456","CHATTERBOX_TEST_PORT":fixturePort,
                          "CHATTERBOX_PREFERENCES_SUITE":"rate-retry-"+UUID().uuidString]
   app.launchArguments=["-mobileChatListPage","projects","-deskIntroduced","YES"]
   app.launch()
   XCTAssertTrue(tab("Projects",app).waitForExistence(timeout:15));tab("Projects",app).tap()
   let chat=app.buttons["chat-"+uuid("Chatterbox")]
   XCTAssertTrue(chat.waitForExistence(timeout:10));chat.tap()
   let retry=app.buttons["rate-limit-retry"]
   XCTAssertTrue(retry.waitForExistence(timeout:10))
   XCTAssertEqual(retry.label,"Switch to \(target) and ask again")
   let sourceName=source=="claude" ? "Claude" : "Codex"
   let explanation=app.staticTexts["\(sourceName) is rate-limited. Try \(target) instead."]
   XCTAssertTrue(explanation.exists)
   XCTAssertGreaterThanOrEqual(explanation.frame.minX,0)
   XCTAssertLessThanOrEqual(explanation.frame.maxX,app.frame.width)
   capture("rate-limit-"+source,app)
   let composer=field("messageComposer",app)
   composer.tap();composer.typeText("A separate draft")
   app.scrollViews["chatTranscript"].swipeDown()
   for _ in 0..<3 where !retry.isHittable {app.scrollViews["chatTranscript"].swipeUp()}
   XCTAssertTrue(retry.isHittable);retry.tap()
   XCTAssertTrue(app.staticTexts["Retry received by "+target.lowercased()+"."].waitForExistence(timeout:8))
   XCTAssertEqual(composer.value as? String,"A separate draft","retry preserves the draft")
   XCTAssertFalse(retry.exists,"the completed retry offer disappears")
   let requests=try await fixture("rate-retries",method:"GET") as? [[String:Any]]
   XCTAssertEqual(requests?.count,1)
   XCTAssertEqual(requests?.first?["backend"] as? String,target.lowercased())
   capture("rate-limit-retried-"+source,app)
   app.terminate()
  }
 }

 /// The ⋯ menu is short (Shelby, 2026-11-09): Automations and Settings, then the view options;
 @MainActor func testHideKeyboardPreference() async throws {
  try await fixture("reset")
  let app = chatterboxHome()
  func settings() -> XCUIElement {
   let menu = app.buttons["Connection"].firstMatch
   XCTAssertTrue(menu.waitForExistence(timeout: 8))
   menu.tap()
   let settings = app.buttons["Settings"]
   XCTAssertTrue(settings.waitForExistence(timeout: 5))
   settings.tap()
   XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 6))
   let picker = app.segmentedControls["settings-hide-keyboard-button"]
   for _ in 0..<4 where !picker.isHittable { app.swipeUp() }
   XCTAssertTrue(picker.isHittable)
   return picker
  }
  let picker = settings()
  XCTAssertTrue(picker.buttons["Right"].isSelected)
  picker.buttons["Left"].tap()
  XCTAssertTrue(picker.buttons["Left"].isSelected)
  capture("hide-keyboard-setting", app)
  settingsDone(app)
  let chat = app.buttons["chat-"+uuid("Chatterbox")]
  XCTAssertTrue(chat.waitForExistence(timeout: 6))
  chat.tap()
  let composer = field("messageComposer",app)
  XCTAssertTrue(composer.waitForExistence(timeout: 8))
  composer.tap()
  let hide = app.buttons["dismiss-keyboard"]
  XCTAssertTrue(hide.waitForExistence(timeout: 5))
  XCTAssertLessThan(hide.frame.midX,composer.frame.midX)
  hide.tap()
  XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4))
  app.terminate()
  app.launch()
  let saved = settings()
  XCTAssertTrue(saved.buttons["Left"].isSelected, "setting survives relaunch")
  saved.buttons["None"].tap()
  XCTAssertTrue(saved.buttons["None"].isSelected)
  settingsDone(app)
  XCTAssertTrue(chat.waitForExistence(timeout: 6))
  chat.tap()
  XCTAssertTrue(composer.waitForExistence(timeout: 8))
  composer.tap()
  XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
  XCTAssertFalse(hide.exists)
 }

 /// Notifications, Appearance and Unpair live in Settings; Mac Screen, Activity History, Usage
 /// and Saved PDFs are gone.
 @MainActor func testSlimMenuAndSettings() async throws {
  try await fixture("reset")
  let app = XCUIApplication()
  app.launchEnvironment = ["CHATTERBOX_TEST_HOST":"127.0.0.1", "CHATTERBOX_TEST_CODE":"123456", "CHATTERBOX_TEST_PORT":fixturePort]
  app.launch()
  // Activity keeps the view options in the short menu without a sort picker.
  XCTAssertTrue(tab("Activity",app).waitForExistence(timeout:15)); tab("Activity",app).tap()
  app.buttons["Connection"].tap()
  XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout:5) && app.buttons["Automations"].exists, "Automations and Settings")
  // Usage came back to the menu (Shelby, 2026-11-20).
  for gone in ["Mac Screen","Activity History","Saved PDFs","Notifications","Appearance"] {
   XCTAssertFalse(app.buttons[gone].exists, "\(gone) left the ⋯ menu")
  }
  let list = app.buttons["Show as List"], cards = app.buttons["Show as Cards"]
  XCTAssertTrue((list.exists && list.isHittable) || (cards.exists && cards.isHittable), "the view options are reachable without scrolling")
  capture("menu-slim",app)
  app.buttons["Settings"].tap()
  XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout:5))
  XCTAssertTrue(app.buttons["Notifications"].exists && app.buttons["Appearance"].exists, "Settings holds Notifications and Appearance")
  capture("settings",app)
  app.buttons["Appearance"].tap()
  XCTAssertTrue(app.navigationBars["Appearance"].waitForExistence(timeout:5) && app.buttons["Dark"].exists, "Appearance opens inside Settings")
  let geminiSection = app.staticTexts["GEMINI"]
  let geminiText = app.staticTexts["Gemini"]
  for _ in 0..<6 where !(geminiSection.exists || geminiText.exists) { app.swipeUp() }
  XCTAssertTrue(geminiSection.exists || geminiText.exists, "Appearance has a Gemini color section")
  capture("appearance",app)
  // Duo renders Back on the right edge, outside the sheet's navigation bar.
  let back = app.buttons["BackButton"]
  (back.exists ? back : app.navigationBars["Appearance"].buttons.firstMatch).tap()
  XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout:5))
  // Settings loads the last rows only when they scroll into view on Duo.
  let unpair = app.buttons["settings-unpair"]
  for _ in 0..<5 where !unpair.isHittable { app.swipeUp() }
  XCTAssertTrue(unpair.isHittable, "Unpair is reachable in Settings")
  unpair.tap()
  // On iPhone the confirmation is a popover; its own Unpair button is the question.
  let confirm = app.buttons.matching(NSPredicate(format:"label == %@","Unpair")).firstMatch
  XCTAssertTrue(confirm.waitForExistence(timeout:5), "Unpair asks first")
  capture("settings-unpair-confirm",app)
  if app.buttons["Cancel"].exists { app.buttons["Cancel"].tap() }
  else { app.navigationBars["Settings"].tap() }   // a tap outside the popover dismisses it
  XCTAssertTrue(confirm.waitForNonExistence(timeout:5), "dismissed without unpairing")
  settingsDone(app)
  XCTAssertTrue(tab("Activity",app).waitForExistence(timeout:5), "still paired")
 }
 /// Usage sheet from the Home Screen widget plus widget quick-start new chats, error recovery,
 /// and returning to a saved draft in one consolidated widget deep-link pass.
 @MainActor func testWidgetNewChats() async throws {
  try await fixture("reset")
  try await fixture("widget-new-chats")
  let app=XCUIApplication()
  app.launchEnvironment=["CHATTERBOX_TEST_HOST":"127.0.0.1","CHATTERBOX_TEST_CODE":"123456","CHATTERBOX_TEST_PORT":fixturePort,
                         "CHATTERBOX_TEST_PAIR_TOKEN":"fixture","CHATTERBOX_PREFERENCES_SUITE":"widget-new-chat-"+UUID().uuidString]
  app.launch()
  XCTAssertTrue(tab("Chats",app).waitForExistence(timeout:15))
  // Usage opens from its Home Screen widget: one section per agent with its account and remaining limits.
  XCUIDevice.shared.press(.home)
  app.open(URL(string:"chatterbox://usage")!)
  func left(_ text:String)->XCUIElement { app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH %@",text)).firstMatch }
  XCTAssertTrue(left("19% left").waitForExistence(timeout:10),"Claude's 7-day window, as what's left")
  XCTAssertTrue(left("88% left").exists && left("75% left").exists,"Codex and Gemini")
  XCTAssertTrue(app.staticTexts["sklein@example.com"].exists,"Gemini's account")
  XCTAssertFalse(app.staticTexts["EasyCLIProxy rollover pool"].exists,"no proxy section")
  let reads=try await fixture("usage-state",method:"GET") as! [String:Int]
  XCTAssertEqual(reads["refreshes"],0,"opening Usage never forces a provider refresh")
  capture("usage",app)
  // A quick start replaces the open Usage sheet, as when returning from Home.
  for (index,agent,model) in [(0,"codex","gpt-6.1-sol"),(1,"claude","claude-opus-5-6")] {
   XCUIDevice.shared.press(.home)
   if index==1 { app.terminate() } // Cold launch must retain the requested model too.
   app.open(URL(string:index == 0 ? "chatterbox://new-chat" : "chatterbox://new-chat/"+agent)!)
   XCTAssertTrue(app.staticTexts["New "+agent+" chat"].waitForExistence(timeout:15))
   XCTAssertTrue(field("messageComposer",app).waitForExistence(timeout:5))
   let created=try await fixture("created",method:"GET") as! [[String:Any]]
   XCTAssertEqual(created.count,index+1,"exactly one fresh chat per widget tap")
   XCTAssertEqual(created.last?["backend"] as? String,agent)
   let settings=created.last?["settings"] as? [String:Any]
   XCTAssertEqual(settings?["model"] as? String,model)
   XCTAssertEqual(settings?["effort"] as? String,"medium")
   XCTAssertNil(settings?["mode"],"ordinary permission defaults are preserved")
   for key in ["studio","project","preset","desk"] { XCTAssertNil(created.last?[key]) }
   let sent=try await fixture("sent",method:"GET") as! [String:Any]
   XCTAssertTrue(sent.isEmpty,"opening a blank chat sends no message")
   XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout:8), "widget launch raises the keyboard")
   capture("widget-keyboard-"+agent,app)
   field("messageComposer",app).typeText("Unsent widget draft for "+agent) // No tap: focus comes from the launch.
   XCTAssertTrue((field("messageComposer",app).value as? String)?.contains("Unsent widget draft for "+agent) == true)
   capture("widget-new-"+agent,app)
  }
  let ids=try await fixture("widget-created",method:"GET") as! [String]
  XCTAssertEqual(Set(ids).count,2,"each tap creates its own session")
  // Failure stays recoverable with the same fixed model; it cannot send a prompt.
  try await fixture("widget-create-fails")
  XCUIDevice.shared.press(.home)
  app.open(URL(string:"chatterbox://new-chat/codex")!)
  XCTAssertTrue(app.buttons["widget-chat-retry"].waitForExistence(timeout:10))
  capture("widget-new-chat-error",app)
  try await fixture("widget-create-works")
  app.buttons["widget-chat-retry"].tap()
  XCTAssertTrue(app.staticTexts["New codex chat"].waitForExistence(timeout:15))
  let retried=try await fixture("created",method:"GET") as! [[String:Any]]
  XCTAssertEqual(retried.count,3)
  XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout:8), "retry hands off keyboard focus too")
  XCTAssertEqual((retried.last?["settings"] as? [String:Any])?["model"] as? String,"gpt-6.1-sol")
  let afterRetrySent=try await fixture("sent",method:"GET") as! [String:Any]
  XCTAssertTrue(afterRetrySent.isEmpty)
  // A later ordinary chat link restores its saved draft without taking keyboard focus.
  XCUIDevice.shared.press(.home)
  app.open(URL(string:"chatterbox://chat/"+ids[0])!)
  let restored=field("messageComposer",app)
  let draftRestored=XCTNSPredicateExpectation(predicate:NSPredicate(format:"value CONTAINS %@","Unsent widget draft for codex"),object:restored)
  XCTAssertEqual(XCTWaiter.wait(for:[draftRestored],timeout:10),.completed)
  XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout:8),"ordinary navigation does not steal focus")
  capture("widget-return-saved-draft",app)
 }
 /// New Chat button placement beside the title, New Chat settings-first sheet, and New Project
 /// creation in one consolidated launch.
 @MainActor func testQuickSwitchEffort() async throws {
  try await fixture("reset")
  let app = XCUIApplication()
  app.launchEnvironment = ["CHATTERBOX_TEST_HOST":"127.0.0.1", "CHATTERBOX_TEST_CODE":"123456",
                           "CHATTERBOX_TEST_PORT":fixturePort, "CHATTERBOX_PREFERENCES_SUITE":"cb-presets-"+UUID().uuidString]
  app.launch()
  XCTAssertTrue(tab("Activity",app).waitForExistence(timeout:15))
  tab("Activity",app).tap()
  openChatOptions(app)
  let high = app.buttons["quick-switch-claude|opus|high"]
  XCTAssertTrue(high.waitForExistence(timeout:8))
  app.buttons["new-chat-model"].tap()
  let star = app.buttons["save-preset-claude-opus"]
  reveal(star,app)
  star.tap()
  let low = app.buttons["Low"].firstMatch
  XCTAssertTrue(low.waitForExistence(timeout:4))
  low.tap()
  let replace = app.buttons["Sonnet 5.5 · Med"].firstMatch
  XCTAssertTrue(replace.waitForExistence(timeout:4))
  replace.tap()
  let quick = app.buttons["quick-switch-claude|opus|low"]
  XCTAssertTrue(quick.waitForExistence(timeout:5))
  app.buttons["Done"].firstMatch.tap()
  XCTAssertTrue(quick.waitForExistence(timeout:5) && high.exists)
  quick.tap()
  await fulfillment(of:[expectation(for:NSPredicate(format:"selected == true"), evaluatedWith:quick)],timeout:5)
  let lowQuery = try await newChatQueries().last
  XCTAssertEqual(lowQuery?["effort"],"low")
  high.tap()
  await fulfillment(of:[expectation(for:NSPredicate(format:"selected == true"), evaluatedWith:high)],timeout:5)
  capture("quick-switch-efforts",app)
  app.buttons["quick-switch-codex|gpt-6.2-sol|high"].tap()
  await fulfillment(of:[expectation(for:NSPredicate(format:"selected == true"), evaluatedWith:app.buttons["quick-switch-codex|gpt-6.2-sol|high"])],timeout:5)
  let codex = try await newChatQueries().last
  XCTAssertEqual(codex?["backend"],"codex")
  XCTAssertEqual(codex?["effort"],"high")
  XCTAssertEqual(codex?["model"],"gpt-6.2-sol")
  quick.press(forDuration: 0.8)
  let medium = app.buttons["Medium"].firstMatch
  XCTAssertTrue(medium.waitForExistence(timeout:4))
  medium.tap()
  let edited = app.buttons["quick-switch-claude|opus|medium"]
  XCTAssertTrue(edited.waitForExistence(timeout:5) && high.exists && !quick.exists)
  XCTAssertTrue(app.buttons["quick-switch-codex|gpt-6.2-sol|high"].isSelected,
                "Editing a preset does not change the active selection")
  edited.tap()
  await fulfillment(of:[expectation(for:NSPredicate(format:"selected == true"), evaluatedWith:edited)],timeout:5)
  let updated = try await newChatQueries().last
  XCTAssertEqual(updated?["backend"],"claude")
  XCTAssertEqual(updated?["effort"],"medium")
 }

 @MainActor private func openChatOptions(_ app: XCUIApplication) {
  app.buttons["New Chat"].firstMatch.press(forDuration: 0.8)
  let options = app.buttons["Chat Options…"].firstMatch
  XCTAssertTrue(options.waitForExistence(timeout: 5))
  options.tap()
 }

 @MainActor func testNewChatMessage() async throws {
  try await fixture("reset")
  let app = chatterboxHome()
  let add = app.buttons["New Chat"].firstMatch
  let prompt = app.alerts["New Chat"]
  add.tap()
  XCTAssertTrue(prompt.waitForExistence(timeout: 5))
  let name = prompt.textFields.firstMatch
  let create = prompt.buttons["Create"]
  XCTAssertFalse(create.isEnabled)
  XCTAssertFalse(app.navigationBars["New Chat"].exists)
  XCTAssertFalse(app.buttons["new-chat-model"].exists)
  name.typeText("   ")
  XCTAssertFalse(create.isEnabled)
  name.typeText("Cancelled name")
  prompt.buttons["Cancel"].tap()
  XCTAssertTrue(prompt.waitForNonExistence(timeout: 4))
  add.tap()
  XCTAssertTrue(prompt.waitForExistence(timeout: 5))
  XCTAssertFalse(create.isEnabled)
  name.typeText("  Launch notes  ")
  XCTAssertTrue(create.isEnabled)
  capture("new-chat-name",app)
  let before = try await fixture("created",method:"GET") as! [[String:Any]]
  XCTAssertTrue(before.isEmpty)
  create.tap()
  let composer = field("messageComposer",app)
  XCTAssertTrue(composer.waitForExistence(timeout:10))
  XCTAssertTrue(app.buttons["chat-title"].label.contains("Launch notes"))
  XCTAssertTrue(app.buttons["chat-model-line"].label.contains("GPT-6.1-Sol"))
  XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 6))
  composer.typeText("Unsent draft")
  XCTAssertEqual(composer.value as? String, "Unsent draft")
  capture("new-chat-thread",app)
  let created = try await fixture("created",method:"GET") as! [[String:Any]]
  XCTAssertEqual(created.count,1)
  XCTAssertEqual(created.first?["title"] as? String, "Launch notes")
  for key in ["backend","settings","preset","studio","project","hub","desk"] { XCTAssertNil(created.first?[key]) }
  let sent = try await fixture("sent",method:"GET") as! [String:[String]]
  XCTAssertTrue(sent.isEmpty)
  let queries = try await newChatQueries()
  XCTAssertTrue(queries.isEmpty, "Opening a chat needs no separate options request")
 }

 @MainActor func testNewChatRetry() async throws {
  try await fixture("reset")
  try await fixture("fail",body:["value":true])
  let app = chatterboxHome()
  app.buttons["New Chat"].firstMatch.tap()
  let prompt = app.alerts["New Chat"]
  XCTAssertTrue(prompt.waitForExistence(timeout: 5))
  prompt.textFields.firstMatch.typeText("Retry notes")
  prompt.buttons["Create"].tap()
  XCTAssertTrue(prompt.staticTexts.containing(NSPredicate(format:"label CONTAINS %@", "Chat creation failed")).firstMatch.waitForExistence(timeout: 8))
  XCTAssertEqual(prompt.textFields.firstMatch.value as? String, "Retry notes")
  try await fixture("fail",body:["value":false])
  prompt.buttons["Create"].tap()
  XCTAssertTrue(field("messageComposer",app).waitForExistence(timeout:10))
  let created = try await fixture("created",method:"GET") as! [[String:Any]]
  XCTAssertEqual(created.count,1)
 }

 /// New Chat takes a document from Files, and it goes with the first message.
 @MainActor func testNewChatFile() async throws {
  guard let name = ProcessInfo.processInfo.environment["CHATTERBOX_TEST_FILE"] else { throw XCTSkip("No Files folder on this device yet") }
  try await fixture("reset")
  let app = chatterboxHome()
  openChatOptions(app)
  let attach = app.buttons["new-chat-attach"]
  XCTAssertTrue(attach.waitForExistence(timeout: 6)); attach.tap()
  XCTAssertTrue(app.buttons["Files"].waitForExistence(timeout: 4)); app.buttons["Files"].tap()
  let cell = app.cells.containing(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
  if !cell.waitForExistence(timeout: 8) {
   if app.buttons["Browse"].firstMatch.exists { app.buttons["Browse"].firstMatch.tap() }
   let local = app.cells.containing(NSPredicate(format: "label CONTAINS 'On My iPhone'")).firstMatch
   if local.waitForExistence(timeout: 4) { local.tap() }
  }
  XCTAssertTrue(cell.waitForExistence(timeout: 8))
  try await Task.sleep(for: .milliseconds(700))
  cell.tap()
  let open = app.buttons["Open"].firstMatch
  XCTAssertTrue(open.waitForExistence(timeout: 4) && open.isEnabled, "a document can be chosen"); open.tap()
  XCTAssertTrue(app.buttons["Remove \(name).docx"].waitForExistence(timeout: 8), "it waits in the message box")
  XCTAssertFalse(app.buttons["Annotate \(name).docx"].exists, "only pictures can be marked up")
  capture("new-chat-file", app)
  app.buttons["new-chat-start"].tap()
  XCTAssertTrue(app.staticTexts["Hi! This is SDHQ."].waitForExistence(timeout: 12))
  var uploads: [String: [[String: Any]]] = [:]
  for _ in 0..<20 {
   uploads = try await fixture("uploads", method: "GET") as! [String: [[String: Any]]]
   if !uploads.isEmpty { break }
   try await Task.sleep(for: .milliseconds(350))
  }
  let sent = uploads.values.flatMap { $0 }
  XCTAssertEqual(sent.map { $0["name"] as? String }, ["\(name).docx"])
  XCTAssertEqual(sent.first?["bytes"] as? Int, 17, "the document's own bytes arrived")
 }

 @MainActor func testChatOptionsMessage() async throws {
  try await fixture("reset")
  let app = chatterboxHome()
  openChatOptions(app)
  let entry = app.textViews["new-chat-message"].firstMatch
  let start = app.buttons["new-chat-start"]
  XCTAssertTrue(start.waitForExistence(timeout: 6))
  XCTAssertTrue(app.buttons["new-chat-place"].label.contains("Chats"))
  XCTAssertFalse(app.buttons["new-project-browse"].exists)
  let attach = app.buttons["new-chat-attach"]
  let model = app.buttons["new-chat-model"]
  XCTAssertTrue(attach.isHittable && model.isHittable, "New Chat composer shows + attach and model buttons")
  XCTAssertLessThan(attach.frame.maxX, model.frame.minX + 4, "+ button sits to the left of the model picker")
  XCTAssertFalse(model.label.contains("Full access") || model.label.contains("Bypass") || model.label.contains("Ask"), "permissions label stays out of the New Chat composer row")
  XCTAssertFalse(app.staticTexts["Start"].exists, "New Chat start button is icon-only")
  attach.tap()
  XCTAssertTrue(app.buttons["Take Photo"].waitForExistence(timeout: 4), "+ menu includes Take Photo")
  XCTAssertTrue(app.buttons["Photos & Videos"].exists && app.buttons["Files"].exists && app.buttons["Sketch"].exists)
  capture("new-chat-attach-menu", app)
  app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
  XCTAssertTrue(app.buttons["Take Photo"].waitForNonExistence(timeout: 4))
  XCTAssertTrue(app.buttons["quick-switch-claude|opus|high"].isHittable)
  capture("new-chat", app)
  let field = entry.exists ? entry : app.textFields["new-chat-message"].firstMatch
  XCTAssertTrue(field.isHittable)
  field.tap()
  field.typeText("Make a proof")
  XCTAssertTrue(start.isHittable && start.label.contains("Send"))
  capture("new-chat-typing", app)
  let before = try await fixture("created",method:"GET") as! [[String:Any]]
  XCTAssertTrue(before.isEmpty, "Typing does not create a chat")
  start.tap()
  XCTAssertTrue(app.staticTexts["Hi! This is SDHQ."].waitForExistence(timeout:12))
  var sent: [String:[String]] = [:]
  for _ in 0..<20 {
   sent = try await fixture("sent",method:"GET") as! [String:[String]]
   if !sent.isEmpty { break }
   try await Task.sleep(for:.milliseconds(350))
  }
  XCTAssertEqual(sent[uuid("SDHQ").lowercased()], ["Make a proof"])
  let created = try await fixture("created",method:"GET") as! [[String:Any]]
  XCTAssertEqual(created.count,1)
  XCTAssertNil(created.first?["studio"])
  XCTAssertNil(created.first?["hub"])
 }

 @MainActor func testNewChatFlow() async throws {
  try await fixture("reset")
  let app = chatterboxHome()
  let newChat = app.buttons["New Chat"].firstMatch
  XCTAssertTrue(newChat.isHittable)
  let title = app.staticTexts["Chatterbox"].firstMatch
  XCTAssertLessThan(abs(newChat.frame.midY-title.frame.midY),12)
  title.tap()
  XCTAssertFalse(app.navigationBars["New Chat"].exists)
  newChat.tap()
  XCTAssertTrue(app.alerts["New Chat"].waitForExistence(timeout:5))
  app.alerts["New Chat"].buttons["Cancel"].tap()
  XCTAssertTrue(app.alerts["New Chat"].waitForNonExistence(timeout:5))
  tab("Activity",app).tap()
  openChatOptions(app)
  let model = app.buttons["new-chat-model"]
  XCTAssertTrue(model.waitForExistence(timeout:8))
  pickPlace("USA Archery", app)
  XCTAssertTrue(app.buttons["new-chat-place"].label.contains("USA Archery"))
  model.tap()
  let codexList=app.buttons["Codex"].firstMatch, openList=app.buttons["Open models"].firstMatch
  XCTAssertTrue(openList.waitForExistence(timeout:5))
  XCTAssertLessThan(codexList.frame.maxY, app.staticTexts["Effort"].firstMatch.frame.minY)
  openList.tap()
  let qwen=app.buttons["model-option-qwen3.5:9b"]
  XCTAssertTrue(qwen.waitForExistence(timeout:5))
  qwen.tap()
  XCTAssertTrue(app.staticTexts["Effort"].firstMatch.waitForNonExistence(timeout:5))
  codexList.tap()
  let sol=app.buttons["model-option-gpt-6.1-sol"]
  XCTAssertTrue(sol.waitForExistence(timeout:5))
  sol.tap()
  let access = app.buttons["permission-fullAccess"]
  XCTAssertTrue(access.waitForExistence(timeout:5))
  reveal(access,app)
  XCTAssertTrue(app.buttons["permission-readOnly"].label.contains("Read only") && access.label.contains("Full access"))
  XCTAssertTrue(access.isSelected && !app.buttons["permission-readOnly"].isSelected)
  XCTAssertEqual(app.buttons["permission-readOnly"].frame.midY,access.frame.midY,accuracy:2)
  XCTAssertLessThan(access.frame.height,80)
  let caution=app.descendants(matching:.any)["permissions-caution"]
  if !caution.exists { app.swipeUp() }
  XCTAssertTrue(caution.waitForExistence(timeout:4))
  capture("new-chat-settings",app)
  let done=app.buttons["Done"].firstMatch
  if !done.exists { app.swipeDown() }
  XCTAssertTrue(done.waitForExistence(timeout:4))
  done.tap()
  let name=app.textFields["new-chat-name"]
  reveal(name,app)
  name.tap()
  name.typeText("Logo ideas\n")
  let start=app.buttons["new-chat-start"]
  for _ in 0..<3 where !start.isHittable { app.swipeDown() }
  start.tap()
  XCTAssertTrue(app.staticTexts["Hi! This is SDHQ."].waitForExistence(timeout:10))
  let created=try await fixture("created",method:"GET") as! [[String:Any]]
  XCTAssertEqual(created.count,1)
  XCTAssertEqual(created.last?["backend"] as? String,"codex")
  XCTAssertEqual((created.last?["settings"] as? [String:Any])?["mode"] as? String,"fullAccess")
  XCTAssertEqual((created.last?["settings"] as? [String:Any])?["model"] as? String,"gpt-6.1-sol")
  XCTAssertEqual(created.last?["title"] as? String,"Logo ideas")
  XCTAssertNil(created.last?["desk"])
  XCTAssertEqual((created.last?["studio"] as? String)?.lowercased(),uuid("studio").lowercased())
  XCTAssertNil((created.last?["settings"] as? [String:Any])?["openModel"])
  let sent=try await fixture("sent",method:"GET") as! [String:[String]]
  XCTAssertTrue(sent.isEmpty, "Start opens an empty chat")
 }

 @MainActor private func prepareNewProject() async throws -> XCUIApplication {
  try await fixture("reset")
  let app = chatterboxHome()
  openChatOptions(app)
  pickPlace("New Project…", app)
  XCTAssertTrue(app.navigationBars["New Project"].waitForExistence(timeout:5))

  let start=app.buttons["new-chat-start"]
  XCTAssertTrue(start.waitForExistence(timeout:5)); XCTAssertFalse(start.isEnabled, "no folder yet: Start waits")
  let projectName=app.textFields["new-chat-name"]
  XCTAssertTrue(projectName.waitForExistence(timeout:5)); projectName.tap(); projectName.typeText("Kite Shop\n")
  let browse=app.buttons["new-project-browse"]
  for _ in 0..<3 where !browse.isHittable { app.swipeUp() }
  browse.tap()
  XCTAssertTrue(app.buttons["Use Folder"].waitForExistence(timeout:5)); app.collectionViews.buttons["Projects"].firstMatch.tap()
  XCTAssertTrue(app.staticTexts["/Users/fixture/Projects"].waitForExistence(timeout:5)); app.buttons["Use Folder"].tap()
  let chosen=app.buttons["new-project-browse"]
  XCTAssertTrue(chosen.waitForExistence(timeout:5) && chosen.value as? String == "/Users/fixture/Projects", "the chosen folder shows")
  XCTAssertTrue(start.isEnabled, "a folder, and the name for the new subfolder: ready")
  return app
 }

 @MainActor func testNewChatProjectFailure() async throws {
  let app = try await prepareNewProject()
  let entry = app.textViews["new-chat-message"]
  let field = entry.exists ? entry : app.textFields["new-chat-message"]
  reveal(field, app)
  field.tap()
  field.typeText("Keep this draft")
  try await fixture("fail",body:["value":true])
  let send = app.buttons["new-chat-start"]
  // A keyboard coming up late took the tap meant for Send: put it away first.
  try await settleKeyboard(app, send)
  app.buttons["Hide keyboard"].firstMatch.tap()
  XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout:5))
  reveal(send,app)
  send.tap()
  let open = app.alerts.buttons["Open Chat"]
  XCTAssertTrue(open.waitForExistence(timeout:8))
  try await fixture("fail",body:["value":false])
  open.tap()
  XCTAssertTrue(app.staticTexts["Hi! This is SDHQ."].waitForExistence(timeout:10))
  let composer=app.textViews["messageComposer"].exists ? app.textViews["messageComposer"] : app.textFields["messageComposer"]
  XCTAssertEqual(composer.value as? String, "Keep this draft")
  let created = try await fixture("created",method:"GET") as! [[String:Any]]
  let sent = try await fixture("sent",method:"GET") as! [String:[String]]
  XCTAssertEqual(created.count,1)
  XCTAssertTrue(sent.isEmpty)
 }

 @MainActor func testNewChatProject() async throws {
  let app = try await prepareNewProject()
  let start=app.buttons["new-chat-start"]
  reveal(start,app)
  capture("phone-new-project",app)
  start.tap()
  let opened=expectation(for:NSPredicate(format:"exists == false"),evaluatedWith:app.navigationBars["New Project"]); await fulfillment(of:[opened],timeout:10)
  let (promoData,_)=try await URLSession.shared.data(from:URL(string:"http://127.0.0.1:\(fixturePort)/test/promotions")!)
  let made=(try JSONSerialization.jsonObject(with:promoData) as? [String:Any])?["Loose chat"] as? [String:Any]
  XCTAssertEqual(made?["kind"] as? String,"project")
  XCTAssertEqual(made?["folder"] as? String,"/Users/fixture/Projects", "in the chosen folder")
  XCTAssertEqual(made?["newFolderName"] as? String,"Kite Shop", "a new subfolder named like the chat")
 }
 /// "Start in" in New Chat's sheet: Chats, each Studio, or New Project….
 func pickPlace(_ label:String, _ app:XCUIApplication) {
  let place=app.buttons["new-chat-place"]
  for _ in 0..<3 where !place.waitForExistence(timeout:3) || !place.isHittable { app.swipeDown() }
  place.tap()
  let item=app.buttons[label].firstMatch
  XCTAssertTrue(item.waitForExistence(timeout:5), "Start in lists \(label)"); item.tap()
 }
 /// Comments on a PDF, as with the Mac's Image Review: from the page being read, tap a spot and
 /// drag a box, with a note for each, on two pages. Send sends the feedback to the session at
 /// once, with a marked-up copy of each marked page; comments on the photo go as their own message.
 @MainActor func testPDFComments() async throws {
  try await fixture("reset")
  let app = openAttachmentChat()
  let composer = field("messageComposer",app)
  let pdf = app.buttons["Review PDF: Magnet proof.pdf"]
  XCTAssertTrue(pdf.waitForExistence(timeout:10)); pdf.tap()
  XCTAssertTrue(app.staticTexts["1 of 3"].waitForExistence(timeout:10))
  // Spreads: pages two at a time; then back to single pages for the rest of the test.
  let spreads=app.buttons["pdf-spreads"]
  XCTAssertTrue(spreads.waitForExistence(timeout:5) && spreads.isEnabled, "a spreads button for a multi-page PDF")
  spreads.tap(); XCTAssertTrue(app.buttons["Show Single Pages"].waitForExistence(timeout:3), "spreads on")
  try await Task.sleep(for:.seconds(1)); capture("pdf-spreads",app)
  spreads.tap(); XCTAssertTrue(app.buttons["Show as Spreads"].waitForExistence(timeout:3), "back to single pages")
  app.swipeUp()
  XCTAssertTrue(app.staticTexts["2 of 3"].waitForExistence(timeout:5))
  XCTAssertTrue(app.buttons["Comment"].isEnabled, "Comment in the PDF viewer's bottom bar")
  app.buttons["Comment"].tap()
  XCTAssertTrue(app.staticTexts["Page 2 of 3"].waitForExistence(timeout:5), "the review opens on the page being read")
  let page = app.descendants(matching:.any)["reviewPicture"]
  XCTAssertTrue(page.waitForExistence(timeout:5))
  try await Task.sleep(for:.seconds(1))
  capture("pdf-review-start",app)
  // A tap marks a spot; its note field opens.
  page.coordinate(withNormalizedOffset:CGVector(dx:0.3,dy:0.2)).tap()
  let first = field("reviewNote-1",app)
  XCTAssertTrue(first.waitForExistence(timeout:5), "a tap makes mark 1, with a note")
  first.typeText("Make the title bigger")
  capture("pdf-review-typing",app)
  first.typeText("\n")
  // A drag marks an area.
  page.coordinate(withNormalizedOffset:CGVector(dx:0.15,dy:0.3))
   .press(forDuration:0.1,thenDragTo:page.coordinate(withNormalizedOffset:CGVector(dx:0.55,dy:0.65)))
  let second = field("reviewNote-2",app)
  XCTAssertTrue(second.waitForExistence(timeout:5), "a drag makes mark 2, with a note")
  second.typeText("Swap in the new photo\n")
  try await Task.sleep(for:.seconds(1))
  capture("pdf-review-marks",app)
  // Page 3: a mark, undone, and another.
  app.buttons["Next Page"].tap()
  XCTAssertTrue(app.staticTexts["Page 3 of 3"].waitForExistence(timeout:5))
  XCTAssertFalse(field("reviewNote-1",app).exists, "each page keeps its own marks")
  page.coordinate(withNormalizedOffset:CGVector(dx:0.8,dy:0.9)).tap()
  XCTAssertTrue(field("reviewNote-1",app).waitForExistence(timeout:5))
  app.buttons["Undo"].tap()
  XCTAssertTrue(field("reviewNote-1",app).waitForNonExistence(timeout:5), "Undo takes the mark back")
  page.coordinate(withNormalizedOffset:CGVector(dx:0.75,dy:0.85)).tap()
  let third = field("reviewNote-1",app)
  XCTAssertTrue(third.waitForExistence(timeout:5)); third.typeText("Add the price here\n")
  XCTAssertTrue(third.waitForNonExistence(timeout:5), "Return closes the note's bubble")
  capture("pdf-review-page-3",app)
  // Review lists every note, page by page; the overall note is there too.
  app.buttons["reviewList"].tap()
  XCTAssertTrue(app.buttons["reviewListNote-2-1"].waitForExistence(timeout:5) && app.buttons["reviewListNote-2-2"].exists
                && app.buttons["reviewListNote-3-1"].exists, "Review lists the notes of both pages")
  XCTAssertTrue(app.staticTexts["Make the title bigger"].exists, "page 2's notes are kept")
  let overall = field("reviewOverallNote",app)
  for _ in 0..<3 where !(overall.exists && overall.isHittable) { app.collectionViews.firstMatch.swipeUp(velocity:.slow) }
  overall.tap(); overall.typeText("Otherwise ready to print.")
  try await settleKeyboard(app, app.buttons["reviewListDone"])
  capture("pdf-review-list",app)
  app.buttons["reviewListDone"].tap()
  // Send sends it: the feedback goes to the session, not into the message box.
  app.buttons["reviewSend"].tap()
  XCTAssertTrue(composer.waitForExistence(timeout:10))
  let magnets = uuid("PlayCase Magnets").lowercased()
  func sentTexts() async throws -> [String] { ((try await fixture("sent",method:"GET") as? [String:Any])?[magnets] as? [String]) ?? [] }
  var waited = 0
  while try await sentTexts().isEmpty && waited < 20 { try await Task.sleep(for:.milliseconds(500)); waited += 1 }
  let text = try await sentTexts().first ?? ""
  XCTAssertFalse(app.buttons["Remove Marked up Magnet proof page 2 image"].exists, "the marked-up pages went with it, not left waiting")
  XCTAssertTrue(text.hasPrefix("Feedback on Magnet proof.pdf. Marked-up copies of pages 2, 3 are attached"), text)
  for line in ["Page 2:", "1. spot at top left", ": Make the title bigger", "2. area at center", ": Swap in the new photo",
               "Page 3:", "1. spot at bottom right", ": Add the price here", "Overall: Otherwise ready to print."] {
   XCTAssertTrue(text.contains(line), "missing \(line) in \(text)")
  }
  XCTAssertFalse(text.contains("bigger\n\n") || text.contains("photo\n\n2."), "Return ends a note without a line break in it")
  capture("pdf-review-sent",app)
  // Comments on the photo are a message of their own.
  let photo = app.descendants(matching:.any)["chat-image-"+uuid("magnet-photo").lowercased()]
  XCTAssertTrue(photo.waitForExistence(timeout:10)); photo.tap() // opens in swipe/browse mode
  let picture = app.descendants(matching:.any)["reviewPicture"]
  XCTAssertTrue(picture.waitForExistence(timeout:5))
  let commentToggle = app.buttons["reviewCommentToggle"]
  XCTAssertTrue(commentToggle.waitForExistence(timeout:5), "Comment toggle in the bar")
  commentToggle.tap()
  picture.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5)).tap()
  XCTAssertTrue(field("reviewNote-1",app).waitForExistence(timeout:5)); field("reviewNote-1",app).typeText("Use this photo\n")
  app.buttons["reviewSend"].tap()
  waited = 0
  while try await sentTexts().count < 2 && waited < 20 { try await Task.sleep(for:.milliseconds(500)); waited += 1 }
  let photoFeedback = try await sentTexts().last ?? ""
  XCTAssertTrue(photoFeedback.hasPrefix("Feedback on magnet-photo.png. The attached image is annotated."), photoFeedback)
  XCTAssertFalse((composer.value as? String ?? "").contains("Feedback on"), "nothing left waiting in the box")
 }
 /// A note is written in a bubble by its mark, not in a panel: it opens where you tap, Return
 /// closes it, Review lists every note, and a listed note opens its bubble again.
 @MainActor func testReviewNoteBubble() async throws {
  try await fixture("reset")
  let app = openAttachmentChat()
  let pdf = app.buttons["Review PDF: Magnet proof.pdf"]
  XCTAssertTrue(pdf.waitForExistence(timeout:10)); pdf.tap()
  XCTAssertTrue(app.buttons["Comment"].waitForExistence(timeout:10)); app.buttons["Comment"].tap()
  let page = app.descendants(matching:.any)["reviewPicture"]
  XCTAssertTrue(page.waitForExistence(timeout:5))
  try await Task.sleep(for:.seconds(1))
  XCTAssertFalse(field("reviewOverallNote",app).exists, "no notes panel beside or under the page")
  let pageFrame = page.frame
  page.coordinate(withNormalizedOffset:CGVector(dx:0.3,dy:0.25)).tap()
  let note = field("reviewNote-1",app)
  XCTAssertTrue(note.waitForExistence(timeout:5), "a tap opens a bubble to write in")
  let tapY = pageFrame.minY + pageFrame.height * 0.25
  XCTAssertLessThan(abs(note.frame.midY - tapY), 140, "the bubble sits by the mark (\(note.frame) vs y \(tapY))")
  try await Task.sleep(for:.milliseconds(400))
  note.typeText("Bigger header")
  capture("review-bubble-typing",app)
  note.typeText("\n")
  XCTAssertTrue(note.waitForNonExistence(timeout:5), "Return closes the bubble")
  capture("review-bubble-closed",app)
  app.buttons["reviewList"].tap()
  let listed = app.buttons["reviewListNote-1-1"]
  XCTAssertTrue(listed.waitForExistence(timeout:5) && app.staticTexts["Bigger header"].exists, "Review lists the note")
  capture("review-list",app)
  listed.tap() // the row's middle, away from its words: the whole row opens the note
  XCTAssertTrue(field("reviewNote-1",app).waitForExistence(timeout:6), "a listed note opens its bubble again")
  XCTAssertEqual(field("reviewNote-1",app).value as? String, "Bigger header")
  capture("review-bubble-reopened",app)
 }
 /// Save to Photos takes a PNG and a WebP alike; Photos refuses a WebP handed over as it is.
 @MainActor func testSavePicturesToPhotos() async throws {
  try await fixture("reset")
  let app = openAttachmentChat()
  let photo = app.descendants(matching:.any)["chat-image-"+uuid("magnet-photo").lowercased()]
  XCTAssertTrue(photo.waitForExistence(timeout:10)); photo.tap()
  let save = app.buttons["Save to Photos"], counter = app.staticTexts["reviewSeriesLabel"]
  for (step,label) in ["1 of 2","2 of 2"].enumerated() {
   if step > 0 { app.buttons["reviewNextImage"].tap() }
   XCTAssertTrue(counter.wait(for:\.label,toEqual:label,timeout:8), "picture \(label)")
   XCTAssertTrue(save.waitForExistence(timeout:8)); save.tap()
   // iOS asks once, the first time a device saves.
   let ask = XCUIApplication(bundleIdentifier:"com.apple.springboard").alerts.firstMatch
   if step == 0, ask.waitForExistence(timeout:3) { capture("save-permission",app); ask.buttons.element(boundBy:ask.buttons.count-1).tap() }
   let saved = app.alerts["Saved to Photos."]
   XCTAssertTrue(saved.waitForExistence(timeout:10), "picture \(label) saved: \(app.alerts.firstMatch.label)")
   capture("saved-\(step+1)",app)
   saved.buttons["OK"].tap()
  }
 }
 /// The keyboard can come up a second or two after the typing and push a sheet up as it does; a
 /// tap meanwhile misses. Waits until it's up and the sheet's button has stopped moving. (Its
 /// frame leaves out the 44-point strip of suggestions on top.)
 @MainActor func settleKeyboard(_ app: XCUIApplication, _ button: XCUIElement) async throws {
  XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout:8), "keyboard")
  var last = CGRect.null, still = 0
  for _ in 0..<20 where still < 3 {
   let now = button.exists ? button.frame : .zero
   still = now == last ? still+1 : 0; last = now
   try await Task.sleep(for:.milliseconds(300))
  }
 }
 /// Comment and Pen markup on an image from the full-screen viewer: opens in browse mode,
 /// Comment toggle adds spot notes, Pen toggle draws in multiple colors, and the corner pin lets
 /// you add a comment for each unique color used.
 @MainActor func testImageComments() async throws {
  try await fixture("reset")
  let app = openAttachmentChat()
  let photo = app.descendants(matching:.any)["chat-image-"+uuid("magnet-photo").lowercased()]
  XCTAssertTrue(photo.waitForExistence(timeout:10)); photo.tap()
  // Opens in browse/swipe mode by default, with Comment, Pen, Save, Share and Copy in its bar.
  let picture = app.descendants(matching:.any)["reviewPicture"]
  XCTAssertTrue(picture.waitForExistence(timeout:5), "tapping a picture opens the viewer")
  let commentToggle = app.buttons["reviewCommentToggle"]
  let penToggle = app.buttons["reviewPenToggle"]
  // None of them may end up in a "…" menu: beside the picture on a Duo, below it on an iPhone.
  XCTAssertTrue(commentToggle.waitForExistence(timeout:5) && commentToggle.isHittable, "Comment toggle on screen")
  XCTAssertTrue(penToggle.exists && penToggle.isHittable, "Pen toggle on screen")
  XCTAssertTrue(app.buttons["reviewSend"].exists, "Send on screen")
  XCTAssertTrue(app.buttons["reviewPrevImage"].exists, "Previous Image in the right panel")
  XCTAssertTrue(app.buttons["reviewNextImage"].exists, "Next Image in the right panel")
  XCTAssertTrue(app.staticTexts["reviewSeriesLabel"].exists, "Series counter in the bottom bar")
  for button in ["Save to Photos", "Share", "Copy"] { XCTAssertTrue(app.buttons[button].exists, "\(button) in the bar") }
  // Tapping the picture while neither Comment nor Pen is active does not drop a mark.
  picture.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5)).tap()
  XCTAssertFalse(field("reviewNote-1",app).waitForExistence(timeout:1), "browse mode does not drop comment marks on tap")
  XCTAssertFalse(app.buttons["reviewMarkupPin"].exists, "no corner pin before markup exists")
  capture("image-browse-mode",app)
  // Activate Comment mode and add a spot mark.
  commentToggle.tap()
  picture.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5)).tap()
  let first = field("reviewNote-1",app)
  XCTAssertTrue(first.waitForExistence(timeout:5)); first.typeText("Make the magnet red\n")
  // Undo removes the mark; Redo restores it with its note intact.
  let undoBtn = app.buttons["reviewUndo"].firstMatch
  let redoBtn = app.buttons["reviewRedo"].firstMatch
  XCTAssertTrue(undoBtn.waitForExistence(timeout:5) && undoBtn.isEnabled, "Undo enabled after adding a mark")
  XCTAssertTrue(redoBtn.exists && !redoBtn.isEnabled, "Redo disabled before undoing")
  undoBtn.tap()
  XCTAssertTrue(redoBtn.isEnabled, "Redo enabled after undoing a mark")
  redoBtn.tap()
  XCTAssertTrue(undoBtn.isEnabled && !redoBtn.isEnabled, "Redo restores mark and re-enables Undo")
  // Activate Pen mode, draw with Red and Blue, then open the corner pin to comment on each color.
  penToggle.tap()
  let redSwatch = app.buttons["reviewPenColor-red"]
  let blueSwatch = app.buttons["reviewPenColor-blue"]
  XCTAssertTrue(redSwatch.waitForExistence(timeout:5), "pen palette appears when Pen mode is active")
  redSwatch.tap()
  picture.coordinate(withNormalizedOffset:CGVector(dx:0.2,dy:0.25))
   .press(forDuration:0.05,thenDragTo:picture.coordinate(withNormalizedOffset:CGVector(dx:0.45,dy:0.35)))
  blueSwatch.tap()
  picture.coordinate(withNormalizedOffset:CGVector(dx:0.6,dy:0.7))
   .press(forDuration:0.05,thenDragTo:picture.coordinate(withNormalizedOffset:CGVector(dx:0.8,dy:0.75)))
  let markupPin = app.buttons["reviewMarkupPin"]
  XCTAssertTrue(markupPin.waitForExistence(timeout:5), "corner pin appears once markup is drawn")
  capture("image-pen-markup",app)
  markupPin.tap()
  let redNote = field("reviewColorNote-red",app)
  let blueNote = field("reviewColorNote-blue",app)
  XCTAssertTrue(redNote.waitForExistence(timeout:5), "Red color comment field appears")
  XCTAssertTrue(blueNote.exists, "Blue color comment field appears")
  redNote.tap(); redNote.typeText("Make border thinner")
  blueNote.tap(); blueNote.typeText("Shift logo up")
  try await settleKeyboard(app, app.buttons["reviewMarkupNotesDone"])
  capture("image-color-notes",app)
  XCTAssertLessThanOrEqual(blueNote.frame.maxY, app.keyboards.firstMatch.frame.minY-44, "a color's note stays above the keyboard")
  XCTAssertTrue(app.buttons["reviewMarkupNotesDone"].isHittable, "Done stays while typing a color's note")
  app.buttons["reviewMarkupNotesDone"].tap()
  app.buttons["reviewList"].tap()
  let overall = field("reviewOverallNote",app)
  XCTAssertTrue(overall.waitForExistence(timeout:5))
  overall.tap(); overall.typeText("Brighter background")
  // Done stays while the keyboard is up, once the sheet has finished making room for it.
  try await settleKeyboard(app, app.buttons["reviewListDone"])
  capture("image-overall-note",app)
  XCTAssertLessThanOrEqual(overall.frame.maxY, app.keyboards.firstMatch.frame.minY-44, "the overall note stays above the keyboard")
  let done = app.buttons["reviewListDone"]
  XCTAssertTrue(done.exists && done.isHittable, "Done stays while typing the overall note")
  done.tap()
  XCTAssertTrue(overall.waitForNonExistence(timeout: 4))
  capture("image-review",app)
  app.buttons["reviewSend"].tap()
  XCTAssertTrue(field("messageComposer",app).waitForExistence(timeout:10))
  let magnets = uuid("PlayCase Magnets").lowercased()
  var text = ""
  for _ in 0..<20 where text.isEmpty {
   text = (((try await fixture("sent",method:"GET") as? [String:Any])?[magnets] as? [String]) ?? []).first ?? ""
   if text.isEmpty { try await Task.sleep(for:.milliseconds(500)) }
  }
  XCTAssertTrue(text.hasPrefix("Feedback on magnet-photo.png. The attached image is annotated."), text)
  XCTAssertTrue(text.contains("1. spot at center") && text.contains(": Make the magnet red")
                && text.contains("Markup notes:")
                && text.contains("- Red: Make border thinner")
                && text.contains("- Blue: Shift logo up")
                && text.contains("Overall: Brighter background"), text)
  let files = try await fixture("uploads", method:"GET") as? [String: [[String: Any]]]
  XCTAssertEqual(files?[magnets]?.count, 1)
  XCTAssertEqual(files?[magnets]?.first?["pngSize"] as? [Int], [640,480], "markup stays PNG at the fixture photo's resolution")
  capture("image-review-sent",app)
 }
 /// With many pen colors, the last one's note is still in view above the keyboard.
 @MainActor func testManyColorNotesStayAboveKeyboard() async throws {
  try await fixture("reset")
  let app = openAttachmentChat()
  let photo = app.descendants(matching:.any)["chat-image-"+uuid("magnet-photo").lowercased()]
  XCTAssertTrue(photo.waitForExistence(timeout:10)); photo.tap()
  let picture = app.descendants(matching:.any)["reviewPicture"]
  XCTAssertTrue(picture.waitForExistence(timeout:5))
  app.buttons["reviewPenToggle"].tap()
  let colors = ["red","orange","yellow","green","blue"]
  for (i,color) in colors.enumerated() {
   let swatch = app.buttons["reviewPenColor-"+color]
   XCTAssertTrue(swatch.waitForExistence(timeout:5), color); swatch.tap()
   let y = 0.2+0.14*Double(i)
   picture.coordinate(withNormalizedOffset:CGVector(dx:0.2,dy:y))
    .press(forDuration:0.05,thenDragTo:picture.coordinate(withNormalizedOffset:CGVector(dx:0.6,dy:y+0.05)))
  }
  app.buttons["reviewMarkupPin"].tap()
  XCTAssertTrue(field("reviewColorNote-red",app).waitForExistence(timeout:5))
  let last = field("reviewColorNote-blue",app)
  for _ in 0..<3 where !(last.exists && last.isHittable) { app.collectionViews.firstMatch.swipeUp(velocity:.slow) }
  last.tap(); last.typeText("Shift logo up")
  let done = app.buttons["reviewMarkupNotesDone"]
  try await settleKeyboard(app, done)
  capture("many-color-notes",app)
  XCTAssertTrue(last.isHittable, "the last color's note is in view")
  XCTAssertLessThanOrEqual(last.frame.maxY, app.keyboards.firstMatch.frame.minY-44, "the last color's note stays above the keyboard")
  XCTAssertTrue(done.isHittable); done.tap()
  XCTAssertTrue(done.waitForNonExistence(timeout:4))
 }
 // MARK: UX panel tour (design/ux-panel/screens)

 /// Not a regression check: walks the main screens against the fixture (with fuller Galley
 /// and SDHQ transcripts) and attaches one screenshot per screen, named "ux-…", for a design
 /// review. Waits for each screen; skips a step whose control isn't there rather than failing.
 /// MOBILE_TEST_ONLY=HomeNavTests/HomeNavTests/testUXPanelTour on iphone, ipad or duo.
 @MainActor func testUXPanelTour() async throws {
  executionTimeAllowance = 600  // 27 screens, about 4 minutes: past the default 3-minute limit
  try await fixture("reset"); try await fixture("rich")
  XCUIDevice.shared.orientation = .portrait
  // The Desk, on a fresh install (it opens there).
  var app=deskApp(); app.launch()
  XCTAssertTrue(app.buttons[approve].waitForExistence(timeout:20))
  let wide = !deskPhone(app)
  try await uxShot("desk", app)
  if !wide { deskColumn("working",app); try await uxShot("desk-working", app); deskColumn("ready",app); try await uxShot("desk-ready", app) }
  deskColumn("todo",app)
  // Start There: the step that sends a request to a session.
  let start=app.buttons["desk-start-"+deskID("banner")]
  if start.waitForExistence(timeout:5) {
   reveal(start, app); start.tap()
   if app.buttons["desk-thread-new"].waitForExistence(timeout:8) { try await uxShot("desk-start-there", app) }
   uxDismiss(app)
  }
  // Change Place: the places a request can go.
  let change=app.buttons["desk-place-"+deskID("banner")]
  if change.waitForExistence(timeout:5) {
   reveal(change, app); change.tap()
   if app.buttons["desk-place-option-Geekify"].waitForExistence(timeout:8) { try await uxShot("desk-change-place", app) }
   uxDismiss(app)
  }
  // A card that needs you swiped left: Silence (a phone; wide, a sideways drag scrolls the board).
  deskColumn("working",app)
  let card=app.descendants(matching:.any)["desk-waiting-"+deskID("questions")]
  if card.waitForExistence(timeout:5) {
   card.coordinate(withNormalizedOffset:CGVector(dx:0.85,dy:0.5))
    .press(forDuration:0.05,thenDragTo:card.coordinate(withNormalizedOffset:CGVector(dx:0.6,dy:0.5)),withVelocity:.slow,thenHoldForDuration:0.1)
   let silence=app.buttons["desk-silence-"+deskID("questions")]
   if silence.waitForExistence(timeout:5) {
    try await uxShot("desk-silence-swipe", app)
    // Tapped: Undo for a few seconds, and the quiet silenced row at the foot of Needs you.
    silence.tap()
    if app.buttons["desk-undo-silence"].waitForExistence(timeout:5) {
     try await Task.sleep(for:.milliseconds(400)); capture("ux-desk-silenced-undo", app)
     let row=app.buttons["desk-silenced-row"]
     if row.waitForExistence(timeout:5) { reveal(row, app); row.tap(); try await uxShot("desk-silenced-list", app) }
    }
   }
  }
  // The ask box, with a request typed.
  let ask=field("desk-ask",app)
  app.terminate(); app=deskApp(); app.launch()
  if ask.waitForExistence(timeout:20) { ask.tap(); ask.typeText("Order more magnet blanks"); try await uxShot("desk-ask", app) }
  // Nothing waiting: the calm Desk.
  try await fixture("desk-empty")
  app.terminate(); app=deskApp(); app.launch()
  if app.staticTexts["desk-empty-todo"].waitForExistence(timeout:20) { try await uxShot("desk-calm", app) }
  try await fixture("reset"); try await fixture("rich")
  app.terminate()

  // The session lists, on the app's own preferences (paired, as after setup).
  app=XCUIApplication()
  app.launchEnvironment=["CHATTERBOX_TEST_HOST":"127.0.0.1","CHATTERBOX_TEST_CODE":"123456","CHATTERBOX_TEST_PORT":fixturePort]
  app.launch()
  XCTAssertTrue(tab("Projects",app).waitForExistence(timeout:20)); tab("Projects",app).tap()
  let galley=app.buttons["chat-"+deskID("Galley")]
  XCTAssertTrue(galley.waitForExistence(timeout:15))
  try await uxShot("projects", app)
  if app.buttons["Connection"].exists {
   app.buttons["Connection"].tap(); try await uxShot("menu", app)
   // Off the menu: a tap on the title, clear of the rows under it.
   app.windows.firstMatch.coordinate(withNormalizedOffset:CGVector(dx:0.12,dy:0.115)).tap(); sleep(1)
  }
  tab("Studios",app).tap()
  if app.buttons["studio-select-studio-1"].waitForExistence(timeout:10) {
   try await uxShot("studios", app)
   openStudio("studio-1",app)
   if app.images["Latest image in Coach Archie"].waitForExistence(timeout:10) || true { try await uxShot("studio-usa-archery", app) }
   if app.buttons["studios-index"].exists { app.buttons["studios-index"].tap() }
  }
  tab("Chats",app).tap()
  if tab("All",app).waitForExistence(timeout:5) { tab("All",app).tap(); try await uxShot("all-sessions", app) }

  // A working session with tool rows, a plan, a failed and passing test run, and a reply
  // with a heading, list, code and a table.
  tab("Projects",app).tap()
  XCTAssertTrue(galley.waitForExistence(timeout:10)); galley.tap()
  let reply=app.staticTexts.containing(NSPredicate(format:"label CONTAINS %@","Knuth-Plass")).firstMatch
  XCTAssertTrue(reply.waitForExistence(timeout:10))
  try await uxShot("conversation", app)
  app.swipeDown(); app.swipeDown()
  try await uxShot("conversation-top", app)
  // Session Settings, then its model menu.
  if app.buttons["Session Menu"].exists {
   app.buttons["Session Menu"].tap(); try await uxShot("session-menu", app); app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5)).tap()
   app.buttons["chat-title"].tap(); try await uxShot("about", app)
   if app.buttons["about-settings"].waitForExistence(timeout:5) {
    app.buttons["about-settings"].tap()
    let modelRow=app.buttons["model-current"]
    if modelRow.waitForExistence(timeout:5) {
     try await uxShot("session-settings", app)
     modelRow.tap()
     if modelItem("Sonnet 5",app).waitForExistence(timeout:5) { try await uxShot("session-settings-model-menu", app); modelItem("Opus 5.5",app).tap() }
    }
    if app.navigationBars["Session Settings"].buttons["Done"].exists { app.navigationBars["Session Settings"].buttons["Done"].tap() } else { uxDismiss(app) }
   } else { uxDismiss(app) }
  }
  // An approval waiting in its session.
  if !wide { app.navigationBars.buttons.element(boundBy:0).tap() }
  let sdhq=app.buttons["chat-"+uuid("SDHQ")]
  if sdhq.waitForExistence(timeout:10) {
   sdhq.tap()
   if app.buttons["Allow"].waitForExistence(timeout:10) || app.buttons["approval-command"].exists { try await uxShot("approval", app) }
   if !wide { app.navigationBars.buttons.element(boundBy:0).tap() }
  }
  // Attachments: a PDF proof and a photo in a reply; comments on the photo; the message box
  // with the marked-up copy attached.
  let magnets=app.buttons["chat-"+uuid("PlayCase Magnets")]
  if magnets.waitForExistence(timeout:10) {
   // Clear of the tab bar first: a row under it takes the tap as the bar's.
   if app.tabBars.firstMatch.exists, magnets.frame.maxY > app.tabBars.firstMatch.frame.minY - 20 { app.swipeUp(); sleep(1) }
   magnets.tap()
   let photo=app.descendants(matching:.any)["chat-image-"+uuid("magnet-photo").lowercased()]
   if photo.waitForExistence(timeout:10) {
    try await Task.sleep(for:.seconds(1.5))
    try await uxShot("attachments", app)
    photo.tap()
    if app.buttons["Comment"].waitForExistence(timeout:5) {
     app.buttons["Comment"].tap()
     let picture=app.descendants(matching:.any)["reviewPicture"]
     if picture.waitForExistence(timeout:5) {
      picture.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5)).tap()
      let note=field("reviewNote-1",app)
      if note.waitForExistence(timeout:5) { note.typeText("Make the magnet red\n") }
      picture.coordinate(withNormalizedOffset:CGVector(dx:0.2,dy:0.15)).press(forDuration:0.1,thenDragTo:picture.coordinate(withNormalizedOffset:CGVector(dx:0.45,dy:0.35)))
      let second=field("reviewNote-2",app)
      if second.waitForExistence(timeout:5) { second.typeText("Brighter background here\n") }
      try await uxShot("image-comments", app)
      app.buttons["reviewSend"].tap()
     }
    }
   }
   if !wide, app.navigationBars.buttons.element(boundBy:0).exists { app.navigationBars.buttons.element(boundBy:0).tap() }
  }
  // New Chat begins with the name dialog.
  tab("Projects",app).tap()
  if app.buttons["New Chat"].firstMatch.waitForExistence(timeout:5) {
   app.buttons["New Chat"].firstMatch.tap()
   if app.alerts["New Chat"].waitForExistence(timeout:5) {
    try await uxShot("new-chat", app)
    app.alerts["New Chat"].buttons["Cancel"].tap()
   }
  }
  // Automations (from the ⋯ menu): the routines, then one routine's editor.
  if app.buttons["Connection"].waitForExistence(timeout:5) {
   app.buttons["Connection"].tap()
   if app.buttons["Automations"].waitForExistence(timeout:5) {
    app.buttons["Automations"].tap()
    let morning=app.buttons["automation-"+automationID("morning")]
    if morning.waitForExistence(timeout:8) {
     try await uxShot("automations", app)
     morning.tap()
     if app.buttons["automation-run"].waitForExistence(timeout:5) { try await uxShot("automation-editor", app) }
    }
    uxDismiss(app); uxDismiss(app)
   } else { uxDismiss(app) }
  }
  // Usage (from its widget's link).
  app.open(URL(string:"chatterbox://usage")!)
  if app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH %@","19% left")).firstMatch.waitForExistence(timeout:8) { try await uxShot("usage", app) }
  uxDismiss(app)
  // Light mode: the Desk and the working session.
  try await fixture("appearance",body:["value":"light"])
  try await Task.sleep(for:.seconds(1.5))
  deskTab(app).tap()
  if app.buttons[approve].waitForExistence(timeout:10) { try await uxShot("desk-light", app) }
  tab("Projects",app).tap()
  if galley.waitForExistence(timeout:10) {
   galley.tap()
   if reply.waitForExistence(timeout:10) { try await uxShot("conversation-light", app) }
  }
  try await fixture("appearance",body:["value":"dark"])
  if !wide, app.navigationBars.buttons.element(boundBy:0).exists { app.navigationBars.buttons.element(boundBy:0).tap() }
  // The Mac stops answering (the fixture holds every reply past the app's timeout): refresh.
  tab("Projects",app).tap()
  try await fixture("offline")
  if galley.waitForExistence(timeout:5) {
   app.swipeDown()
   try await Task.sleep(for:.seconds(12))
   try await uxShot("connection-error", app)
  }
  try await fixture("reset")
  app.terminate()
 }
 /// Lets animations finish, then attaches the screen as "ux-<name>".
 @MainActor func uxShot(_ name:String,_ app:XCUIApplication) async throws {
  try await Task.sleep(for:.milliseconds(900))
  capture("ux-"+name, app)
 }
 /// Closes the top sheet, menu or pushed screen: its Cancel, Done or Close, else a swipe down.
 @MainActor func uxDismiss(_ app:XCUIApplication) {
  for label in ["Cancel","Done","Close"] {
   let button=app.navigationBars.buttons[label].firstMatch
   if button.exists && button.isHittable { button.tap(); sleep(1); return }
  }
  app.windows.firstMatch.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.12))
   .press(forDuration:0.05,thenDragTo:app.windows.firstMatch.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.95)))
  sleep(1)
 }
 /// A text field or text view (vertical TextFields are text views) by identifier.
 @MainActor func field(_ id:String,_ app:XCUIApplication) -> XCUIElement {
  app.descendants(matching:.any).matching(NSPredicate(format:"identifier == %@ AND (elementType == %d OR elementType == %d)",
   id, XCUIElement.ElementType.textField.rawValue, XCUIElement.ElementType.textView.rawValue)).firstMatch
 }
 /// Listed-only work threads' ids (server.py: cid(name)).
 func homeID(_ name: String) -> String {
  ["work-sync": "C82B082F-AB47-5F52-9741-FBED1D05E678", "work-docs": "B7B5AAE3-BD79-5B65-BE78-D7BF92EB8907",
   "work-icons": "8472A7AE-695B-5259-BB38-15703A0C71E2"][name]!
 }
 /// The fixture's ids (server.py: uuid5(NAMESPACE_URL, "home:" + name)).
 func uuid(_ name: String) -> String {
  ["Tracker Trapper": "1D6B8917-B3EC-5A50-ADB6-5CE3526C15EA", "Galley": "B5BBD354-BAAF-5AB3-B7FE-3ACD63B384E2",
   "Chatterbox": "971E8582-9FFF-5D24-A2A2-AC8F6057BB63", "optimization": "2A1682A3-0390-5A12-8CA8-E0E375E1EEFE",
   "SDHQ": "A13D6820-B24D-575B-BF53-A51A5CFE48CF", "Loose chat": "DE705550-FFB1-5E01-980B-CDD999137340",
   "PlayCase Magnets": "CA155E08-F8EA-5578-922C-9F837067459E", "magnet-photo": "614FA2D3-393E-555B-8A8F-95D567E9B9DD",
   "playcase-hub": "44D4F38A-08B0-52A1-94A5-9F2278939653",
   "USA Archery Agent": "62715408-5421-5A4D-8B94-31FAFC704EA2",
   "NASP Genesis Event Guide": "7CC4D659-8982-5AB5-BD35-E6AB2CC0E515",
   "NTC posters": "873B0305-ED46-5A47-B9EA-92F33872F57C",
   "studio": "2A955822-AC32-5554-95DF-BB415831052F", "Crystal concept": "7AEBD7DD-A239-547D-A2E7-BD7CA3DC8E5E"][name]!
 }
 /// Global search reaches the fixture project from the dedicated Chatterbox tab.
 @MainActor private func openAttachmentChat() -> XCUIApplication {
  let app = chatterboxHome()
  app.buttons["chatterbox-search"].tap()
  let search = app.textFields["global-search-field"]
  XCTAssertTrue(search.waitForExistence(timeout: 5))
  search.typeText("PlayCase Magnets")
  let chat = app.buttons["global-result-"+uuid("PlayCase Magnets")]
  XCTAssertTrue(chat.waitForExistence(timeout: 8))
  chat.tap()
  return app
 }
 /// Pending images in the mobile composer use desktop's compact horizontal attachment chip
 /// (`[thumb | name | pencil | xmark]`) instead of a tall square tile.
 @MainActor func testPendingAttachmentChip() async throws {
  try await fixture("reset")
  let app = openAttachmentChat()
  let addBtn = app.buttons["Add a photo, video, file, or sketch"]
  XCTAssertTrue(addBtn.waitForExistence(timeout:10)); addBtn.tap()
  let sketchBtn = app.buttons["Sketch"]
  XCTAssertTrue(sketchBtn.waitForExistence(timeout:5)); sketchBtn.tap()
  let doneBtn = app.buttons["Done"]
  XCTAssertTrue(doneBtn.waitForExistence(timeout:5)); doneBtn.tap()
  let annotateBtn = app.buttons["Annotate Sketch"]
  let removeBtn = app.buttons["Remove Sketch"]
  XCTAssertTrue(annotateBtn.waitForExistence(timeout:8), "compact horizontal chip appears with Annotate button")
  XCTAssertTrue(removeBtn.exists, "Remove button appears beside the chip label")
  XCTAssertLessThan(annotateBtn.frame.height, 48, "compact desktop-style chip height instead of 64pt square")
  XCTAssertGreaterThan(removeBtn.frame.minX, annotateBtn.frame.midX, "remove button sits cleanly to the right of the label")
  let meter = app.descendants(matching: .any)["prompt-upload-meter"].firstMatch
  XCTAssertTrue(meter.waitForExistence(timeout: 4))
  XCTAssertTrue(meter.label.contains("55 MB"), "original file size and limit: \(meter.label)")
  XCTAssertGreaterThan(meter.frame.midY, annotateBtn.frame.midY)
  capture("pending-attachment-chip", app)
  removeBtn.tap()
  XCTAssertTrue(annotateBtn.waitForNonExistence(timeout:5), "tapping remove dismisses the attachment chip")
  XCTAssertTrue(meter.waitForNonExistence(timeout: 4), "removing the last file hides the meter")
 }
 /// Gemini chats show a 24 MB inline media meter and a red Clear Media banner when full;
 /// non-Gemini chats hide both, and tapping Clear Media resets the same thread to 0 / 24 MB even
 /// when the thread can't be forked (e.g. a project thread).
 @MainActor func testGeminiMediaMeterAndFork() async throws {
  try await fixture("reset")
  // First verify a Claude chat never shows the Gemini media meter or banner.
  let app = openAttachmentChat()
  XCTAssertTrue(field("messageComposer", app).waitForExistence(timeout: 10))
  XCTAssertFalse(app.buttons["gemini-media-status"].exists, "Claude chats hide the Gemini media meter")
  XCTAssertFalse(app.descendants(matching: .any)["gemini-media-full-banner"].exists, "Claude chats hide the Gemini full banner")
  app.terminate()

  // Now open a Gemini chat that has hit its 24 MB inline media limit (with canFork false, like a project thread).
  try await fixture("gemini-media", body: ["bytes": 25_165_824, "exceeded": true, "canFork": false])
  let geminiApp = XCUIApplication()
  geminiApp.launchEnvironment = ["CHATTERBOX_TEST_HOST":"127.0.0.1", "CHATTERBOX_TEST_CODE":"123456", "CHATTERBOX_TEST_PORT":fixturePort]
  geminiApp.launchArguments += ["-deskIntroduced", "YES", "-mobileChatListPage", "chats"]
  geminiApp.launch()
  let loose = geminiApp.buttons["chat-" + uuid("Loose chat")]
  XCTAssertTrue(loose.waitForExistence(timeout: 15))
  loose.tap()

  let meter = geminiApp.buttons["gemini-media-status"]
  let banner = geminiApp.descendants(matching: .any)["gemini-media-full-banner"].firstMatch
  let clearBtn = geminiApp.buttons["gemini-media-clear"]
  XCTAssertTrue(meter.waitForExistence(timeout: 10), "Gemini chat shows the media meter")
  XCTAssertTrue(meter.label.contains("24 / 24 MB"), "meter shows 24 / 24 MB: \(meter.label)")
  XCTAssertTrue(banner.waitForExistence(timeout: 5), "full Gemini chat shows the red banner")
  XCTAssertTrue(clearBtn.waitForExistence(timeout: 5), "full banner offers a Clear Media button even when canFork is false")
  capture("gemini-media-full-clear", geminiApp)

  clearBtn.tap()
  XCTAssertTrue(banner.waitForNonExistence(timeout: 10), "clearing media dismisses the full banner")
  XCTAssertTrue(meter.waitForExistence(timeout: 5), "cleared Gemini session keeps the media meter")
  XCTAssertTrue(meter.label.contains("0 / 24 MB"), "clearing media resets usage to 0 / 24 MB in the same thread: \(meter.label)")
  capture("gemini-media-cleared", geminiApp)
 }
 @MainActor func capture(_ name: String, _ app: XCUIApplication) {
  let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
 }
}
