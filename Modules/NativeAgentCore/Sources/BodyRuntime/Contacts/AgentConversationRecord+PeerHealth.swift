import Foundation
import PersistenceCore
// Blueprint: | `AgentConversationRecord+PeerHealth.swift` | Peer-health projection from recorded exchange and receipt evidence. |

extension AgentConversationRecord {
    struct ExchangeHealthInput: Sendable, Equatable {
        let id: String
        let hasReply: Bool
        let sentAt: Date
        let settledAt: Date?
    }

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
        let exchanges: [ExchangeHealthInput]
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
                exchanges: (row.exchanges ?? []).map {
                    ExchangeHealthInput(id: $0.id, hasReply: $0.reply != nil, sentAt: $0.sentAt, settledAt: $0.settledAt)
                }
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
