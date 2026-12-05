import Foundation
// Blueprint: | `VisibleReplyReceipt.swift` | Rendered reply identity and visibility |

public struct VisibleReplyReceipt: Codable, Sendable, Equatable {
    public var reader: UUID
    public var session: String
    public var message: String
    public var turn: String
    public var script: UUID
    public var visible: Bool
    public init(reader: UUID, session: String, message: String, turn: String, script: UUID, visible: Bool) {
        self.reader = reader
        self.session = session
        self.message = message
        self.turn = turn
        self.script = script
        self.visible = visible
    }
}
