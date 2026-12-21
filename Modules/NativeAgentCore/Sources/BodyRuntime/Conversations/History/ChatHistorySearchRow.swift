import Foundation
import NativeAgentShared
// Blueprint: | `ChatHistorySearchRow.swift` | Persisted transcript row indexed for history search |

struct ChatHistorySearchRow: Sendable {
    var valid: Bool
    var identity: String
    var role: String?
    var runId: String?
    var messageId: String?
    var timestamp: String?
    var rawContent: String?
    var content: String
    var searchable: String
    var instant: Date?
    var author: String?
    var route: String?
    var peer: String?
    var tool: String?
    var displayPrefix: String
    var shape = 0
    var mechanical = false
    var attribution: MessageAttribution?

    var isToolRow: Bool { role?.lowercased() == "tool" }
}
