import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `ApprovalInbox+Continuations.swift` | ApprovalInbox continuation claims, recovery and settlement |
extension ApprovalInbox {
    package static let unknownContinuationOutcome = "outcome_unknown"

    public func annotateChatContinuation(
        _ id: String, done: Bool, settlement: String? = nil, reason: String? = nil
    ) async throws -> Bool {
        let now = Date()
        return try await updateChatContinuation(id) { record, state in
            if done {
                guard state["done"] != .bool(true) else { return false }
                state["done"] = .bool(true)
                if let settlement { state["settlement"] = .string(settlement) }
                if let reason { state["reason"] = .string(reason) }
                return true
            }
            guard Self.continuationIsPending(record, now: now),
                  state["done"] == nil, state["started"] == nil else { return false }
            state["started"] = .string(NativeTimestampFormat.fractionalUTCOffset(now))
            state["reason"] = nil
            return true
        }
    }

    package func releaseUnadmittedChatContinuation(_ id: String, reason: String) async throws {
        _ = try await updateChatContinuation(id) { record, state in
            guard Self.continuationClaimIsOpen(record) else { return false }
            state["started"] = nil
            state["reason"] = .string(reason)
            return true
        }
    }

    package nonisolated static func continuationClaimIsOpen(_ record: ApprovalRecord) -> Bool {
        guard case .object(let state)? = record.chatContinuation else { return false }
        return state["started"] != nil && state["done"] != .bool(true)
    }

    package nonisolated static func continuationOutcomeIsUnknown(_ record: ApprovalRecord) -> Bool {
        record.chatContinuation?.objectValue?["settlement"] == .string(unknownContinuationOutcome)
    }
    public nonisolated static func continuationIsPending(_ record: ApprovalRecord, now: Date = Date()) -> Bool {
        guard record.status == "resolved", record.decision != nil,
              hasChatReportingObligation(record) else { return false }
        if let saved = record.chatContinuation {
            guard case .object(let state) = saved,
                  state["started"] == nil, state["done"] == nil else { return false }
        }
        guard let date = record.resolvedAt.flatMap(NativeTimestampFormat.parseISO8601) else { return false }
        return now.timeIntervalSince(date) >= 0
    }
    nonisolated static func hasChatReportingObligation(_ record: ApprovalRecord) -> Bool {
        if case .object(let state)? = record.chatContinuation,
           state["started"] != nil { return true }
        guard case .object(let payload) = record.payload else { return false }
        let origin: [String: JSONValue] = if case .object(let value)? = payload["origin"] { value } else { [:] }
        func readSession(_ value: JSONValue?) -> String? {
            guard case .string(let id)? = value else { return nil }
            return NativeAgentChatSessionID.normalizedPathComponent(id)
        }
        guard let session = readSession(origin["sessionId"]) else { return false }
        if payload["surface"] == .string("connector_action"), session.hasPrefix("ephemeral:connector_action:") { return false }
        return payload["kind"] == .string("chat_tool_approval")
            || payload["kind"] == .string("agent_acp_live_approval")
    }
    public func markChatCard(_ id: String, _ fields: [String: JSONValue]) async throws {
        try await DurableFiles.withFileLock(approvalsPath) { [approvalsPath] in
            var items = try Self.loadApprovalRowsChecked(at: approvalsPath)
            guard let index = items.firstIndex(where: {
                guard case .object(let object) = $0 else { return false }
                return object["id"] == .string(id)
            }), case .object(var object) = items[index] else { return }
            var card: [String: JSONValue] = [:]
            if case .object(let saved)? = object["chatCard"] { card = saved }
            object["chatCard"] = .object(card.merging(fields) { _, new in new })
            items[index] = .object(object)
            try await DurableFiles.writeJSON(.array(items), to: approvalsPath)
        }
    }
    private func updateChatContinuation(
        _ id: String,
        update: @escaping @Sendable (ApprovalRecord, inout [String: JSONValue]) -> Bool
    ) async throws -> Bool {
        let lifeID = try DataRootLife.current(in: root)
        return try await DurableFiles.withFileLock(approvalsPath) { [approvalsPath] in
            var items = try Self.loadApprovalRowsChecked(at: approvalsPath)
            guard let index = items.firstIndex(where: {
                guard case .object(let object) = $0 else { return false }
                return object["id"] == .string(id)
            }), case .object(var object) = items[index],
                let record = ApprovalRecord(json: items[index]) else {
                throw ApprovalInboxError.notFound(id)
            }
            guard record.status == "resolved", record.decision != nil else { return false }
            var state: [String: JSONValue] = [:]
            if let saved = object["chatContinuation"] {
                guard case .object(let value) = saved else { return false }
                state = value
            }
            if let reason = DataRootLife.stopReason(for: state["lifeID"], currentLife: lifeID),
               state["done"] != .bool(true) {
                object["chatContinuation"] = .object(Self.stoppedContinuation(state, reason: reason))
                items[index] = .object(object)
                try await DurableFiles.writeJSON(.array(items), to: approvalsPath)
                return false
            }
            guard update(record, &state) else { return false }
            object["chatContinuation"] = .object(state)
            items[index] = .object(object)
            try await DurableFiles.writeJSON(.array(items), to: approvalsPath)
            return true
        }
    }
    nonisolated func readContinuations(_ records: [ApprovalRecord]) throws -> [ApprovalRecord] {
        let lifeID = try DataRootLife.current(in: root)
        return records.map { Self.readRecord($0, lifeID: lifeID) }
    }
    nonisolated static func readRecord(_ original: ApprovalRecord, lifeID: String) -> ApprovalRecord {
        var record = original
        if record.status == "resolved" {
            let state: [String: JSONValue] = if case .object(let saved)? = record.chatContinuation { saved } else { [:] }
            if let reason = DataRootLife.stopReason(for: state["lifeID"], currentLife: lifeID) {
                record.chatContinuation = .object(Self.stoppedContinuation(state, reason: reason))
                if record.decision == "approved", record.executedAction == nil {
                    record.executedAction = .object(["status": .string("stopped"), "reason": .string(reason)])
                }
            } else {
                record.chatContinuation = .object(state)
            }
        }
        return record
    }
    private nonisolated static func stoppedContinuation(_ original: [String: JSONValue], reason: String) -> [String: JSONValue] {
        guard original["done"] != .bool(true) else { return original }
        var state = original
        state["done"] = .bool(true)
        state["status"] = .string("stopped")
        state["reason"] = .string(reason)
        return state
    }
}
