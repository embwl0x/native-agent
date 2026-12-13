import Foundation
// Blueprint: | `SignedPeerEvidence.swift` | Carry signed peer contact evidence and clamp receipt time |

public struct SignedPeerEvidence: Codable, Equatable, Sendable {
    public enum Channel: String, Codable, Sendable {
        case chat
        case inboxAction = "inbox_action"
    }

    public var eventID: String
    public var channel: Channel
    public var peerCreatedAt: Date
    public var observedAt: Date
    public var contactAt: Date { min(peerCreatedAt, observedAt) }
}
