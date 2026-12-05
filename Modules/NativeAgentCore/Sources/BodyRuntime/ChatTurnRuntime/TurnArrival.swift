import NativeAgentShared
// Blueprint: | `TurnArrival.swift` | Carry a door's words, attachments and row disposition |

public struct TurnArrival: Sendable {
    public enum Row: Sendable, Equatable {
        case shown
        case hidden
        /// The door saved the row before admission; the turn that takes it consumes that row.
        case saved
    }
    public let words: String
    public let attachments: [MultimodalAttachment]
    public let surface: String
    public let row: Row
    let cardAnswer: Bool

    public init(words: String, attachments: [MultimodalAttachment] = [], surface: String, row: Row, cardAnswer: Bool = false) {
        self.words = words
        self.attachments = attachments
        self.surface = surface
        self.row = row
        self.cardAnswer = cardAnswer
    }
}
