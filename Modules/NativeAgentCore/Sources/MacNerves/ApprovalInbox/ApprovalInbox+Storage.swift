import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `ApprovalInbox+Storage.swift` | ApprovalInbox checked approval row storage and decision writes |
extension ApprovalInbox {
    public static let storedApprovalCap = 300
    private nonisolated static let checkedApprovals = StampedMemo<URL, (rows: [JSONValue], records: [ApprovalRecord])>(capacity: 4)
    nonisolated static func cappedEvictingTerminalRows(
        _ items: [JSONValue],
        cap: Int,
        now: Date,
        lifeID: String
    ) throws -> [JSONValue] {
        var overflow = items.count - cap
        guard overflow > 0 else { return items }
        var dropped = Set<Int>()
        for index in stride(from: items.count - 1, through: 0, by: -1) {
            guard overflow > 0 else { break }
            guard let saved = ApprovalRecord(json: items[index]), saved.state.isTerminal else { continue }
            let record = Self.readRecord(saved, lifeID: lifeID)
            if record.approvalDecision == .approved, record.executedAction == nil {
                continue
            }
            if Self.hasChatReportingObligation(record), let saved = record.chatContinuation {
                guard case .object(let state) = saved,
                      state["done"] == .bool(true) else { continue }
            }
            if continuationIsPending(record, now: now) {
                continue
            }
            dropped.insert(index)
            overflow -= 1
        }
        guard overflow == 0 else {
            throw ApprovalInboxError.queueFull(pending: items.count - dropped.count, cap: cap)
        }
        return items.enumerated()
            .filter { !dropped.contains($0.offset) }
            .map(\.element)
    }
    public nonisolated static func loadApprovalRowsChecked(at path: URL) throws -> [JSONValue] {
        try loadApprovalsChecked(at: path).rows
    }
    nonisolated static func loadApprovalsChecked(at path: URL) throws -> (rows: [JSONValue], records: [ApprovalRecord]) {
        try checkedApprovals.value(for: path, stamps: { [SnapshotTailOpLog.fileStamp(path)] }) {
            try readApprovalsChecked(at: path)
        }
    }
    private nonisolated static func readApprovalsChecked(at path: URL) throws -> (rows: [JSONValue], records: [ApprovalRecord]) {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: path.path) else { return ([], []) }
        let data: Data
        do {
            data = try Data(contentsOf: path)
        } catch {
            throw ApprovalInboxError.unavailable(
                underlying: "approval store unreadable: \(error.localizedDescription)"
            )
        }
        return try decodeApprovals(data)
    }

    nonisolated static func decodeApprovals(_ data: Data) throws -> (rows: [JSONValue], records: [ApprovalRecord]) {
        let raw: JSONValue
        do {
            raw = try JSONValue.parse(data)
        } catch {
            throw ApprovalInboxError.malformedResponse(
                "approval store contains malformed JSON: \(error.localizedDescription)"
            )
        }
        guard case .array(let items) = raw else {
            throw ApprovalInboxError.malformedResponse(
                "approval store is not a JSON array"
            )
        }
        return (items, try validatedApprovalRecords(items))
    }
    public nonisolated static func validateApprovalRows(_ items: [JSONValue]) throws {
        _ = try validatedApprovalRecords(items)
    }
    private nonisolated static func validatedApprovalRecords(_ items: [JSONValue]) throws -> [ApprovalRecord] {
        var ids = Set<String>()
        return try items.enumerated().map { index, item in
            guard let record = ApprovalRecord(json: item) else {
                throw ApprovalInboxError.malformedResponse(
                    "approval store row \(index) is not a valid approval record"
                )
            }
            guard ids.insert(record.id).inserted else {
                throw ApprovalInboxError.malformedResponse(
                    "approval store contains duplicate id \(record.id)"
                )
            }
            if record.status == "pending" {
                guard record.localOnly == !record.remoteResolvable else {
                    throw ApprovalInboxError.malformedResponse("pending approval row \(index) has conflicting authority fields")
                }
                if Self.hardLocalOnlyActions.contains(record.action),
                   (record.remoteResolvable || !record.localOnly) {
                    throw ApprovalInboxError.malformedResponse("pending approval row \(index) widens a local-only action")
                }
            }
            return record
        }
    }
    nonisolated static func validateResolutionAuthority(
        _ provenance: ApprovalResolutionProvenance,
        row: [String: JSONValue],
        id: String, parts: @escaping AppActionBinding.PartLookup
    ) throws {
        guard let record = ApprovalRecord(json: .object(row)) else {
            throw ApprovalInboxError.malformedResponse("approval row is malformed")
        }
        guard !provenance.decidedBy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ApprovalInboxError.resolutionNotAuthorized(
                id: id, reason: "decision provenance has no actor"
            )
        }
        if case .userMessage = provenance,
           try PermissionLaw.humanDecides(action: record.action, payload: record.payload, turn: nil, parts: parts) {
            throw ApprovalInboxError.resolutionNotAuthorized(id: id, reason: "Permanent deletion requires the user's tap.")
        }
        let transport = provenance.transport
        if case .telegram = transport, record.requiresExecutableReview {
            throw ApprovalInboxError.resolutionNotAuthorized(
                id: id, reason: "Review and approve the exact code on the Mac or paired phone; Telegram cannot show the whole review."
            )
        }
        if case .signedIOS(let clientID, _) = transport {
            guard !clientID.isEmpty else {
                throw ApprovalInboxError.resolutionNotAuthorized(
                    id: id, reason: "signed iOS provenance has no client identity"
                )
            }
            guard !record.isAgentsOwnDecision else {
                throw ApprovalInboxError.resolutionNotAuthorized(
                    id: id, reason: "The agent decides its own studio canon."
                )
            }
            return
        }
        if case .telegram(let chatID, let userID) = transport, !chatID.isEmpty, chatID == userID,
           case .object(let card)? = row["chatCard"], card["telegramChatId"] == .string(chatID) {
            guard !record.isAgentsOwnDecision else {
                throw ApprovalInboxError.resolutionNotAuthorized(
                    id: id, reason: "The agent decides its own studio canon."
                )
            }
            return
        }
        if provenance.isRemote {
            guard record.remoteResolvable, !record.localOnly else {
                throw ApprovalInboxError.resolutionNotAuthorized(
                    id: id, reason: "approval is local-only"
                )
            }
        }
        guard case .telegram(let chatID, let userID) = transport else { return }
        guard !chatID.isEmpty, !userID.isEmpty else {
            throw ApprovalInboxError.resolutionNotAuthorized(
                id: id, reason: "Telegram transport identity is incomplete"
            )
        }
        guard case .object(let payload) = record.payload,
              case .object(let telegram)? = payload["telegram"],
              telegram["chatId"] == .string(chatID),
              case .object(let origin)? = payload["origin"],
              origin["userId"] == .string(userID) else {
            throw ApprovalInboxError.resolutionNotAuthorized(
                id: id, reason: "Telegram transport identity does not match approval origin"
            )
        }
    }
    nonisolated static func strip(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    nonisolated static func codepointPrefix(_ value: String, _ n: Int) -> String {
        let scalars = value.unicodeScalars
        if scalars.count <= n { return value }
        return String(String.UnicodeScalarView(scalars.prefix(n)))
    }
    nonisolated static func pyStr(_ value: JSONValue?, fallback: String) -> String {
        guard let value else { return fallback }
        switch value {
        case .null: return fallback
        case .string(let s): return s
        case .bool(let b): return b ? "True" : "False"
        case .int(let i): return String(i)
        case .double(let d): return String(d)
        case .array, .object: return ""
        }
    }
}
