import Foundation
// Blueprint: | `ChatHistorySearchRow.swift` | Persisted transcript row indexed for history search |

struct ChatHistorySearchRow: Sendable {
    var valid: Bool
    var identity: String
    /// As stored: continuity excerpts match it exactly, the scan lowercases it.
    var role: String?
    var runId: String?
    var messageId: String?
    var timestamp: String?
    var rawContent: String?
    var content: String
    var searchable: String
    var folded: String
    var instant: Date?
    var author: String?
    var route: String?
    var peer: String?
    var tool: String?
    var displayPrefix: String
    var shape = 0
    /// Use the canonical mechanical-row stamp so card copies, failures, notices and summaries stay out of conversation recall.
    var mechanical = false

    var isToolRow: Bool { role?.lowercased() == "tool" }
}
