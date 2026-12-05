import Foundation
// Blueprint: | `AgentConversationStop.swift` | Retain the state and time of a stopped contact send |

public struct AgentConversationStop: Codable, Sendable, Equatable {
    public var state: String
    public var operationID: String
    public var at: Date
    public var detail: String
    package init(state: String,
                 operationID: String,
                 at: Date,
                 detail: String) {
        self.state = state
        self.operationID = operationID
        self.at = at
        self.detail = detail
    }

}
