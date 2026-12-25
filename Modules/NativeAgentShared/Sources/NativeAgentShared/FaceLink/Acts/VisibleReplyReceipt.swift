import Foundation
// Blueprint: | `VisibleReplyReceipt.swift` | Each reader’s visible conversation, replies eligible for sight and input, the painted set when separate, and a reply the reader entered directly |

public struct VisibleReplyReceipt: Codable, Sendable, Equatable {
    public var reader: UUID
    public var session: String
    public var messages: Set<String>
    public var visible: Bool
    public var ended: Set<String>?
    public var painted: Set<String>?
    public var entered: String?
    public init(reader: UUID, session: String, messages: Set<String>, visible: Bool) {
        self.reader = reader
        self.session = session
        self.messages = messages
        self.visible = visible
    }
}
