// Blueprint: | `ChatSessionNavigation.swift` | Session selection, sidebar order and reading anchors |

public struct ChatSessionNavigation: Codable, Sendable, Equatable {
    public struct Row: Codable, Sendable, Equatable {
        public let session: ChatSession
        public let isPinned: Bool
        public let isAnchor: Bool
        public init(session: ChatSession, isPinned: Bool, isAnchor: Bool) {
            self.session = session; self.isPinned = isPinned; self.isAnchor = isAnchor
        }
    }
    public let rows: [Row]
    public let pinnedSessionIDs: [String]
    public let anchor: ConversationAnchorPin?
    public init(rows: [Row], pinnedSessionIDs: [String], anchor: ConversationAnchorPin?) {
        self.rows = rows; self.pinnedSessionIDs = pinnedSessionIDs; self.anchor = anchor
    }
}
