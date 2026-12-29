import NativeAgentShared
import Foundation
import NativeAgentCore
import PersistenceCore
import MacNerves
import MindCore
import SenseCore
import os
import CryptoKit
// Blueprint: | `AgentConversationDelivery.swift` | What settles a contact send's obligations, and exact contact acceptance evidence |

extension AgentConversationRecord {
    public var awaitsReply: Bool { expectsReply != false }

    var heldAcceptance: Experience.Obligation {
        var accepted = Experience.Obligation(to: "agent:" + agent)
        accepted.phase = .accepted
        accepted.evidence = .init(source: "agents/conversations", id: self.id)
        return accepted
    }

    func acceptedHeldSend(_ id: String) -> Bool {
        agent.hasPrefix("peer:") && settledObligations?[id]?["accept"] == heldAcceptance
    }

    var heldIsAwaited: Bool {
        guard takenName == true, let conversationID, agent.hasPrefix("peer:") else { return true }
        return (try? ContactCaller(conversation: conversationID, peer: String(agent.dropFirst(5)))?.isLive()) ?? true
    }

    func holds(_ id: String, _ selector: String, _ value: JSONValue) -> Bool {
        if id == operationID, readInput?[selector] == value { return true }
        let kept = exchanges?.last { $0.id == id }
        let named: [String?] = switch selector {
        case "conversation_id": [conversationID, kept?.protocolConversationID]
        case "message_id": [kept?.messageID]
        case "task_id": [kept?.taskID]
        default: []
        }
        return named.contains { $0.map(JSONValue.string) == value }
    }

    func reachedAt(_ id: String) -> Date? {
        let exchange = exchanges?.last { $0.id == id }
        if let at = exchange?.deliveredAt ?? heldDeliveredAt?[id] { return at }
        guard let exchange, exchange.status == "delivered", acceptedHeldSend(id) else { return nil }
        return exchange.settledAt
    }
}

public enum AgentConversationDelivery: String, Sendable {
    case sending, waiting, delivered, answered, failed, notDelivered

    public static func of(_ row: AgentConversationRecord, standing: AgentMessageStanding?) -> Self {
        if standing?.answer == .came { return .answered }
        if row.phase == "sending" { return .sending }
        if AgentConversationSession.mayHaveReached(row.sendEvidence) {
            return standing?.heard == true ? .delivered : .waiting
        }
        if row.sendFailed { return .failed }
        if standing?.heard == true { return .delivered }
        if row.sendStatus != "held", case .object(let receipt)? = row.receipt, receipt["sent"] == .bool(false) { return .notDelivered }
        return .waiting
    }

    static func deliveredAt(_ exchange: AgentConversationExchange, in row: AgentConversationRecord) -> String? {
        if let at = exchange.deliveredAt {
            return NativeTimestampFormat.plainZulu(at)
        }
        guard exchange.status == "delivered", let at = exchange.settledAt,
              let acceptance = row.settledObligations?[exchange.id]?["accept"], acceptance.phase == .accepted,
              acceptance.evidence == .init(source: "agents/conversations", id: row.id) else { return nil }
        if exchange.id == row.operationID, let saved = row.sendEvidence["delivered_at"]?.nonblankString { return saved }
        return NativeTimestampFormat.plainZulu(at)
    }

    package static func answersLive(peer: AgentPeerContact?) -> Bool {
        guard let peer, peer.ability == nil else { return false }
        switch peer.transport {
        case .acp, .nativeAgent, .a2a: return true
        case .mcpHost: return !ChatGPTDotIPCTransport.owns(peer)
        default: return false
        }
    }

    public static func accepted(_ row: AgentConversationRecord) -> Bool {
        if row.phase != "sending", row.sendFailed { return false }
        if row.exchanges?.last(where: { $0.id == row.operationID })?.replied == true { return true }
        let value = row.sendEvidence
        if let message = row.readInput?["message_id"], case .array(let ids)? = value["accepted_message_ids"], ids.contains(message),
           case .string(let state)? = value["run_status"] ?? value["status"] ?? value["state"],
           ["running", "working", "completed", "succeeded", "done", "answered", "replied"].contains(state) { return true }
        return value["read"] == .bool(true) || value["accepted"] == .bool(true)
            || ["reply", "answer"].contains { if case .string(let text)? = value[$0] { !text.isEmpty } else { false } }
    }

}

public struct AgentConversationContext: Sendable {
    public var isInternalRead = false
    public var consumesAnswer = true
    public var dryRun = false
    public var liveTarget: AgentConversationLiveTarget?
    package var readsSend: String?
    package var helperDoor: HelperContact.Door?

    public init() {}

    public var internalRead: Self {
        var operation = self
        operation.isInternalRead = true
        return operation
    }

    public var withoutConsuming: Self {
        var operation = self
        operation.consumesAnswer = false
        return operation
    }

    package func reading(_ send: String) -> Self {
        var operation = self
        operation.readsSend = send
        return operation
    }

    public func live(_ target: AgentConversationLiveTarget) -> Self {
        var operation = self
        operation.liveTarget = target
        return operation
    }
}
