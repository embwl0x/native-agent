// Blueprint: | `AgentPeerContactState.swift` | Contact connection state and its user-facing meaning. |

public enum AgentPeerContactState: String, Sendable {
    case listed
    case setUp = "set up"
    case connected
    case unavailable
    case sendOnly = "can send; replies aren't connected"

    public var detail: String {
        switch self {
        case .listed:
            return "Known, nothing set up yet."
        case .setUp:
            return "The entry is written, but no round trip is proven on it yet. Set up is not connected. last_exchange shows any message that crossed it."
        case .connected:
            return "A real message has arrived through this connection, or a message and reply have crossed it."
        case .unavailable:
            return AgentPeerCredentials.unavailableDetail
        case .sendOnly:
            return "Messages go out; there is no route back. A reply arrives, if it arrives, as an ordinary inbound message."
        }
    }
}
