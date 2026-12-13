// Blueprint: | `DeskActionOutcome.swift` | Success and wording for a Desk action |

public struct DeskActionOutcome: Equatable, Sendable {
    public let ok: Bool
    public let message: String

    public init(ok: Bool, message: String) { self.ok = ok; self.message = message }
}
