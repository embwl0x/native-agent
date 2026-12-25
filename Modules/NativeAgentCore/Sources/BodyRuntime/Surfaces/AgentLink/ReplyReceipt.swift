import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ReplyReceipt.swift` | Read delivery standing, destination and origin without loading answers. A former life's outstanding reply is stopped. |

struct ReplyReceipt: Sendable {
    enum Standing: String, CaseIterable, Sendable {
        case delivered, owed, unconfirmed = "sent_unconfirmed", failed = "failed_before_answer", stopped, released = "let_go"
    }

    let door: Asked.Door
    let key: String
    let revision: String?
    let id: String
    let source: String
    let agent: String
    let session: String?
    let standing: Standing
    let updated: String
    let at: Date?
    let restored: Bool

    var owed: Bool { ReplyCompletionLedger.replyIsOwed(standing.rawValue) }
    var identity: String { source + ":" + id }

    init?(_ saved: (door: Asked.Door, row: Asked.Kept), life: String, root: URL) throws {
        let row = saved.row
        guard row.state != Asked.unreadable else { throw Asked.Unreadable(door: saved.door, key: row.key, place: row.facts) }
        let state = try ReplyCompletionLedger.State(row)
        restored = DataRootLife.life(of: state.lifeID) != life && !["delivered", "let_go"].contains(row.state)
        guard let status = restored ? Standing.stopped : Standing(rawValue: row.state) else { return nil }
        standing = status
        door = saved.door
        key = row.key
        revision = row.revision
        id = state.deliveryId
        agent = try state.knownPrincipal(dataRoot: root) ?? "unattributed"
        source = state.source ?? agent
        session = state.answeredIn ?? state.sessionId
        updated = state.updatedAt
        at = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(updated)
    }

    var motor: MotorActionReadModel? {
        let phase: MotorActionPhase
        let verification: MotorVerificationState
        let next: String?
        switch standing {
        case .delivered:
            phase = .succeeded
            verification = .unverified
            next = "Delivery confirms receipt only."
        case .failed:
            phase = .failed
            verification = .failed
            next = "Inspect the failure before trying again."
        case .unconfirmed:
            phase = .unknown
            verification = .unknown
            next = "Check delivery before relying on the reply."
        case .released:
            phase = .cancelled
            verification = .notRequired
            next = nil
        case .owed, .stopped: return nil
        }
        return MotorActionReadModel(domain: "agent_bridge", actionIdentity: key, phase: phase,
            domainState: source + ":" + standing.rawValue, verification: verification, expectedNextEvidence: next, updatedAt: updated)
    }
}
