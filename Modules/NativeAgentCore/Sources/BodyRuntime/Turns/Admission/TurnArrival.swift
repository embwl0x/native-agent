import NativeAgentShared
// Blueprint: | `TurnArrival.swift` | Carry a door's words, attachments and row disposition, the turn that set going what came back (`setGoingBy`), whether the question needs its own answer, and whether it opens a turn with nothing said before (`fresh`), which no running turn can read |

public struct TurnArrival: Sendable {
    public enum Row: Sendable, Equatable {
        case shown
        case hidden
        case saved
    }
    public let words: String
    public let attachments: [MultimodalAttachment]
    public let surface: String
    public let row: Row
    var registered: ScopedWaiter?
    var needsOwnAnswer = false
    let cardAnswer: Bool
    let setGoingBy: String?
    let fresh: Bool

    public init(words: String, attachments: [MultimodalAttachment] = [], surface: String, row: Row, cardAnswer: Bool = false,
                setGoingBy: String? = nil, fresh: Bool = false) {
        self.words = words
        self.attachments = attachments
        self.surface = surface
        self.row = row
        self.cardAnswer = cardAnswer
        self.setGoingBy = setGoingBy
        self.fresh = fresh
    }
}
