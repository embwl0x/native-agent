import NativeAgentShared
import Foundation
import NativeAgentCore
import PersistenceCore
import MacNerves
import MindCore
import SenseCore
import os
import CryptoKit
// Blueprint: | `AgentConversationDelivery.swift` | Delivery states and exact contact acceptance evidence beyond the retained exchange window |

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
}

public enum AgentConversationDelivery: String, Sendable {
    case sending, waiting, delivered, read, answered, failed, notDelivered
    case unanswered

    public static func of(_ row: AgentConversationRecord) -> Self {
        if row.phase == "sending" { return .sending }
        if row.sendFailed { return .failed }
        if row.sendStatus == "held" { return .waiting }
        if case .object(let receipt)? = row.receipt, receipt["sent"] == .bool(false) { return .notDelivered }
        if let exchange = row.exchanges?.last(where: { $0.id == row.operationID }) {
            if row.phase == "ready", exchange.reply != nil { return .answered }
            if deliveredAt(exchange, in: row) != nil || exchange.recipientEvidence != nil { return .delivered }
        }
        return .waiting
    }

    static func deliveredAt(_ exchange: AgentConversationExchange, in row: AgentConversationRecord) -> String? {
        if let at = exchange.deliveredAt {
            return ISO8601DateFormatter().string(from: at)
        }
        guard exchange.status == "delivered", let at = exchange.settledAt,
              let acceptance = row.settledObligations?[exchange.id]?["accept"], acceptance.phase == .accepted,
              acceptance.evidence == .init(source: "agents/conversations", id: row.id) else { return nil }
        if exchange.id == row.operationID, let saved = row.sendEvidence["delivered_at"]?.nonblankString { return saved }
        return ISO8601DateFormatter().string(from: at)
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
        if row.exchanges?.last(where: { $0.id == row.operationID })?.reply != nil { return true }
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
    public var returnsHistory = true
    public var consumesAnswer = true
    public var dryRun = false
    public var liveTarget: AgentConversationLiveTarget?
    package var helperDoor: HelperContact.Door?

    public init() {}

    public var internalRead: Self {
        var operation = self
        operation.isInternalRead = true
        return operation
    }

    public var withoutHistory: Self {
        var operation = self
        operation.returnsHistory = false
        return operation
    }

    public var withoutConsuming: Self {
        var operation = self
        operation.consumesAnswer = false
        return operation
    }

    public func live(_ target: AgentConversationLiveTarget) -> Self {
        var operation = self
        operation.liveTarget = target
        return operation
    }
}
