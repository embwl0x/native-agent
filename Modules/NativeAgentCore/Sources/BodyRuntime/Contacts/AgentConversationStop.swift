import Foundation
// Blueprint: | `AgentConversationStop.swift` | Retain the state and time of a stopped contact send |

public struct AgentConversationStop: Codable, Sendable, Equatable {
    enum Outcome: String, Sendable {
        case stopping
        case stopped
        case released
        case cannotStop = "cannot_stop"
    }

    public var state: String
    public var operationID: String
    public var at: Date
    public var detail: String

    var outcome: Outcome? { Outcome(rawValue: state) }

    var title: String {
        switch outcome {
        case .stopping: "Stopping…"
        case .stopped: "Stopped"
        case .released: "Wait released"
        case .cannotStop: "Cannot stop"
        case nil: "Stop outcome unavailable"
        }
    }

    init(outcome: Outcome, operationID: String, at: Date, detail: String) {
        self.state = outcome.rawValue
        self.operationID = operationID
        self.at = at
        self.detail = detail
    }
}
