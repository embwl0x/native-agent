import NativeAgentCore
// Blueprint: | `Turn+Causes.swift` | The experiences a turn answers to: the happenings that woke it or the message it hears an answer to. What it hears is born with them |

private enum TurnCausesPart: TurnPart { static let unset: [String] = [] }

extension Turn {
    var causes: [String] {
        get { self[TurnCausesPart.self] }
        set { self[TurnCausesPart.self] = newValue }
    }
}
