@testable import ChatterboxTestEngine
import Foundation

/// Two chats of this Mac's Chatterbox project, for tests that switch between them: the copies
/// scripts/lib/project-chat-fixture.py made, or sample ones on a Mac that has none.
@MainActor func projectChats(_ model: AppModel) -> [ChatSession] {
    let folder = NSHomeDirectory() + "/Vibes/Chatterbox"
    var chats = model.sessions.filter { $0.record.projectFolder == folder }
    while chats.count < 2 {
        var record = ConversationRecord(model: "default", effort: "", personality: .neutral)
        record.title = "Sample project chat \(chats.count + 1)"
        record.projectFolder = folder
        let long = String(repeating: "A long line that has to wrap inside its column. ", count: 12)
        record.items = (1...40).flatMap { n in [
            DisplayItem(kind: .user, text: "Question \(n): \(long)"),
            DisplayItem(kind: .assistant, text: "**Answer \(n).** \(long)\n\n```swift\nlet wide = \"\(String(repeating: "x", count: 180))\"\n```\n\n| Column | Value |\n| --- | --- |\n| Row \(n) | \(long) |"),
        ] }
        chats.append(model.insertSession(record))
    }
    return chats
}
