import Foundation
// Blueprint: | `SignedPeerEvidence.swift` | Carry signed peer contact evidence and clamp receipt time |

/// A shared iCloud status cannot establish device identity because any account installation can rewrite it.
/// Keep this derived observation separate from transport queues and message ledgers.
public struct SignedPeerEvidence: Codable, Equatable, Sendable {
    public enum Channel: String, Codable, Sendable {
        case chat
        case inboxAction = "inbox_action"
    }

    public var eventID: String
    public var channel: Channel
    public var peerCreatedAt: Date
    public var observedAt: Date
    /// Clamp phone event time to Mac receipt time so draining an old backlog cannot make the phone seem freshly present.
    public var contactAt: Date { min(peerCreatedAt, observedAt) }
}
