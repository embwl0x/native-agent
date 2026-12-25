import Foundation
import PersistenceCore
// Blueprint: | `AgentConversationRecord+PeerHealth.swift` | Peer-health projection from recorded exchange and receipt evidence. |

extension AgentConversationRecord {
    var lastReplyAt: Date? {
        (exchanges ?? []).lazy.filter(\.replied).map { $0.settledAt ?? $0.sentAt }.max()
    }

    var currentSettledAt: Date? { exchanges?.last { $0.id == operationID }?.settledAt }

    struct PeerHealthInput: Sendable, Equatable {
        let id: String
        let agent: String
        let phase: String
        let stop: AgentConversationStop?
        let operationID: String
        let updatedAt: Date
        let sendFailed: Bool
        let sendEvidence: [String: JSONValue]
        let awaitingApproval: Bool
        let lastReplyAt: Date?
        let currentSettledAt: Date?
    }

    static func peerHealthDigest(_ rows: [AgentConversationRecord]) -> [PeerHealthInput] {
        rows.compactMap { row in
            guard row.agent.hasPrefix("peer:") else { return nil }
            return PeerHealthInput(
                id: row.id,
                agent: row.agent,
                phase: row.phase,
                stop: row.stop,
                operationID: row.operationID,
                updatedAt: row.updatedAt,
                sendFailed: row.sendFailed,
                sendEvidence: row.sendEvidence,
                awaitingApproval: AgentConversationSession.awaitingApproval(row),
                lastReplyAt: row.lastReplyAt,
                currentSettledAt: row.currentSettledAt
            )
        }.sorted { ($0.agent, $0.id) < ($1.agent, $1.id) }
    }
}

extension AgentConversationRecord {
    func receiptField(_ key: String) -> JSONValue? {
        guard case .object(let fields)? = receipt else { return nil }
        return fields[key]
    }
}
