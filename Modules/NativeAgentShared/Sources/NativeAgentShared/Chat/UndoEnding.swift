// Blueprint: | `UndoEnding.swift` | `UndoEnding`: how taking one change back ended, kept on the change's own saved row by its receipt: the undo that did it, whose it was, when, and whether it took or could not be confirmed |

public struct UndoEnding: Codable, Hashable, Sendable {
    public enum Outcome: String, Codable, Sendable { case takenBack = "taken_back", alreadyBack = "already_back", unknown }

    public static let key = "undone"

    public let undo: String
    public let by: String
    public let at: String
    public let outcome: Outcome
    public let destination: String?

    public init(undo: String, by: String, at: String, outcome: Outcome, destination: String? = nil) {
        self.destination = destination
        (self.undo, self.by, self.at, self.outcome) = (undo, by, at, outcome)
    }

    public var said: String {
        switch outcome {
        case .takenBack: "Taken back"
        case .alreadyBack: "Already back"
        case .unknown: "I couldn't confirm that this was taken back"
        }
    }
}
