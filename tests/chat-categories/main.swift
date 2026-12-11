import Foundation

var passed = 0
var failed = 0

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if condition() {
        passed += 1
        print("PASS: \(message)")
    } else {
        failed += 1
        print("FAIL: \(message)")
    }
}

@MainActor
func run() throws {
    let root = RuntimePaths.data
    let fm = FileManager.default
    let fixedDate = ISO8601DateFormatter().date(from: "2026-12-11T15:00:00Z")!

    // 1. ChatFolders naming, deduplication, and zero CONTEXT.md
    let chatsDir = RuntimePaths.chatsDirectory
    let id1 = UUID()
    let f1 = ChatFolders.createFolder(title: "New chat", firstMessage: "Kitchen paint colors for warm sage cabinets and oak trim", id: id1, date: fixedDate, in: chatsDir)
    check(f1 != nil, "creates folder from first message when title is New chat")
    if let f1 {
        let name = URL(fileURLWithPath: f1).lastPathComponent
        check(name == "2026-12-11-kitchen-paint-colors-for-warm-sage", "uses YYYY-MM-DD + first 6 words slug (\(name))")
        check(fm.fileExists(atPath: f1), "folder exists on disk")
        check(!fm.fileExists(atPath: (f1 as NSString).appendingPathComponent("CONTEXT.md")), "does not create CONTEXT.md in chat folder")
    }
    let f1Dup = ChatFolders.createFolder(title: "New chat", firstMessage: "Kitchen paint colors for warm sage cabinets", id: UUID(), date: fixedDate, in: chatsDir)
    check(f1Dup != nil && f1Dup != f1, "deduplicates colliding folder names")
    if let f1Dup {
        check(URL(fileURLWithPath: f1Dup).lastPathComponent.hasSuffix("-2"), "appends -2 suffix on collision")
    }
    let fNamed = ChatFolders.createFolder(title: "Mom's Birthday Gifts", firstMessage: "ignore me", id: UUID(), date: fixedDate, in: chatsDir)
    check(fNamed.map { URL(fileURLWithPath: $0).lastPathComponent } == "2026-12-11-mom-s-birthday-gifts", "prefers custom title over first message")

    // 2. ChatCategoryConfig persistence & reordering
    var config = ChatCategoryConfig()
    let home = ChatCategory(name: "Home & Life", colorHex: "#34D399", sortOrder: 0)
    let research = ChatCategory(name: "Research", colorHex: "#60A5FA", sortOrder: 1)
    let health = ChatCategory(name: "Health", colorHex: "#F472B6", sortOrder: 2)
    config.categories = [home, research, health]
    try ChatCategories.save(config, to: root)
    let reloaded = ChatCategories.load(from: root)
    check(reloaded == config, "ChatCategories.json save/load round-trips cleanly")

    let moved = config.moveCategory(from: health.id, to: home.id)
    check(moved, "moveCategory returns true")
    check(config.orderedCategories.map(\.name) == ["Health", "Home & Life", "Research"], "moveCategory reorders categories cleanly")
    check(config.orderedCategories.map(\.sortOrder) == [0, 1, 2], "moveCategory renumbers sortOrder contiguously")

    // 3. ChatSession lazy folder creation + zero Hub/Tag prompt injection
    let emptyRecord = ConversationRecord(model: "default", effort: "", personality: .friendly)
    let emptyChat = ChatSession(record: emptyRecord)
    check(emptyChat.isStandaloneChat, "fresh chat is standalone")
    check(emptyChat.record.chatFolder == nil && emptyChat.record.boundFolder == nil, "empty chat has no folder before first message")

    let createdPath = emptyChat.ensureChatFolderIfNeeded(for: "Plan a weekend trip to Finger Lakes", in: chatsDir)
    check(createdPath != nil, "ensureChatFolderIfNeeded creates folder on first message")
    check(emptyChat.record.chatFolder == createdPath, "chatFolder is set on record")
    check(emptyChat.record.boundFolder == createdPath, "boundFolder resolves to chatFolder")
    check(emptyChat.workingFolder == createdPath, "workingFolder resolves to chatFolder")

    // Second call is idempotent and returns the same folder.
    let secondCall = emptyChat.ensureChatFolderIfNeeded(for: "Something totally different", in: chatsDir)
    check(secondCall == createdPath, "ensureChatFolderIfNeeded is idempotent once created")

    // Existing legacy chat with messages does not get reassigned a new folder mid-history.
    var legacyRecord = ConversationRecord(title: "Old chat", model: "default", effort: "", personality: .friendly)
    legacyRecord.items = [DisplayItem(kind: .user, text: "earlier message")]
    let legacyChat = ChatSession(record: legacyRecord)
    check(legacyChat.ensureChatFolderIfNeeded(for: "follow up", in: chatsDir) == nil, "legacy chat with existing messages keeps its original working folder")

    // Prompts for a standalone Chat with chatFolder have zero Hub/ContextTag/Studio injection.
    let prompt = Prompts.fullInstructions(.friendly, backend: .claude, projectFolder: emptyChat.record.boundFolder)
    check(!prompt.contains("# Hub:"), "standalone chat prompt has no Hub block")
    check(!prompt.contains("# Context Tags"), "standalone chat prompt has no Context Tags block")
    check(!prompt.contains("# Studio:"), "standalone chat prompt has no Studio block")

    // 4. AppModel category assignment, drag reorder, folder stability, and category deletion
    let model = AppModel()
    let catA = model.createChatCategory(name: "Personal", colorHex: "#34D399")!
    let catB = model.createChatCategory(name: "Shopping", colorHex: "#60A5FA")!
    let s1 = model.newChat()
    s1.setTitle("Alpha")
    let s1Folder = s1.ensureChatFolderIfNeeded(for: "Alpha topic", in: chatsDir)
    let s2 = model.newChat()
    s2.setTitle("Beta")
    let s3 = model.newChat()
    s3.setTitle("Gamma")

    model.setChatCategory(s1, to: catA.id)
    model.setChatCategory(s2, to: catA.id)
    model.setChatCategory(s3, to: catB.id)
    check(s1.record.chatCategoryID == catA.id, "setChatCategory assigns category ID")
    check(s1.record.chatFolder == s1Folder && fm.fileExists(atPath: s1Folder!), "changing category never moves or alters chatFolder")

    // Reorder within catA: move s2 before s1
    model.reorderChat(s2.id, in: catA.id, before: s1.id, currentGroupIDs: [s1.id, s2.id])
    let orderedA = model.orderedChats([s1, s2], in: catA.id)
    check(orderedA.map(\.id) == [s2.id, s1.id], "reorderChat preserves manual order inside category")

    // Drag s3 across categories into catA before s1
    model.reorderChat(s3.id, in: catA.id, before: s1.id, currentGroupIDs: [s2.id, s1.id])
    check(s3.record.chatCategoryID == catA.id, "cross-category reorder updates chatCategoryID")
    let orderedA2 = model.orderedChats([s1, s2, s3], in: catA.id)
    check(orderedA2.map(\.id) == [s2.id, s3.id, s1.id], "cross-category reorder inserts at exact target slot")

    // Reorder categories
    check(model.moveChatCategory(from: catB.id, to: catA.id), "AppModel.moveChatCategory succeeds")
    let catIDs = model.orderedChatCategories.map(\.id)
    check(catIDs.suffix(2) == [catB.id, catA.id], "AppModel.orderedChatCategories reflects new order")

    // Deleting a category unassigns its chats without deleting them or their folders
    model.deleteChatCategory(catA.id)
    check(s1.record.chatCategoryID == nil && s2.record.chatCategoryID == nil && s3.record.chatCategoryID == nil, "deleteChatCategory moves chats back to Uncategorized")
    check(s1.record.chatFolder == s1Folder && fm.fileExists(atPath: s1Folder!), "deleteChatCategory leaves chat folders intact on disk")

    // 5. Drag payload parsing
    let sampleUUID = UUID()
    check(ChatSidebarDrag.parseCategoryID(from: "chat-category:\(sampleUUID.uuidString)") == sampleUUID, "parses category drag payload")
    check(ChatSidebarDrag.parseChatID(from: "chat-category:\(sampleUUID.uuidString)") == nil, "category payload does not parse as chat")
    check(ChatSidebarDrag.parseChatID(from: "chat-item:\(sampleUUID.uuidString)") == sampleUUID, "parses chat drag payload")
    check(ChatSidebarDrag.parseChatID(from: sampleUUID.uuidString) == sampleUUID, "accepts plain UUID chat drag payload")

    print("\nChat Categories tests: \(passed) passed, \(failed) failed.")
    if failed > 0 { exit(1) }
}

do {
    try MainActor.assumeIsolated {
        try run()
    }
} catch {
    fputs("ERROR: \(error)\n", stderr)
    exit(1)
}
