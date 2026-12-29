import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ApprovalInbox+Askings.swift` | One approval is one asking: a pending one whose asker is gone and that reads the same gives way to the newest in the same write, cancelled as asked again and naming the approval that took its place; one from before this launch that only its own ended run could act on is taken back |

extension ApprovalRecord {
    func reads(as other: ApprovalRecord) -> Bool {
        payload.objectValue?["kind"] == .string("chat_tool_approval") && action == other.action && title == other.title
            && reason == other.reason && payloadPreview == other.payloadPreview && Self.asked(payload) == Self.asked(other.payload)
    }

    var needsItsEndedAsker: Bool {
        guard !state.isTerminal, let fields = payload.objectValue,
              let asked = NativeTimestampFormat.parseISO8601FractionalFirst(createdAt), asked < AbandonedTurnReconciler.processEpoch else { return false }
        return switch fields["kind"]?.stringValue {
        case "agent_acp_live_approval": true
        case "chat_tool_approval": fields["toolName"]?.stringValue.map(AuthoredToolEffects.needsLiveRun) == true
        default: false
        }
    }

    func isAsking(_ other: ApprovalRecord) -> Bool {
        cause == other.cause && payload == other.payload && reads(as: other)
    }
}

extension ApprovalInbox {
    static func answered(_ saved: [String: JSONValue], decision: ApprovalDecision, provenance: ApprovalResolutionProvenance,
                         scope: String?, replacedBy: String? = nil, lifeID: String, now: Date) -> [String: JSONValue] {
        var row = saved
        row["scope"] = scope.map(JSONValue.string)
        row["status"] = .string(ApprovalRecord.State.resolved.rawValue)
        row["decision"] = .string(decision.rawValue)
        row["resolvedAt"] = .string(NativeTimestampFormat.fractionalUTCOffset(now))
        row["decidedBy"] = .string(provenance.decidedBy)
        row["resolutionProvenance"] = provenance.toJSON()
        row["replacedBy"] = replacedBy.map(JSONValue.string)
        var continuation: [String: JSONValue] = ["lifeID": .string(lifeID)]
        row["chatContinuation"] = .object(continuation)
        let read = ApprovalRecord(json: .object(row)), takenBack = read?.takenBack == true
        let reports = replacedBy == nil && !takenBack && read.map(hasChatReportingObligation) != false
        if !reports {
            continuation["done"] = .bool(true)
            continuation["settlement"] = .string(replacedBy != nil ? "asked_again" : takenBack ? "taken_back" : "no_reporting")
            row["chatContinuation"] = .object(continuation)
        }
        return row
    }

    static func giveWay(_ standing: [(index: Int, record: ApprovalRecord)], to newest: inout ApprovalRecord,
                        in rows: inout [JSONValue], lifeID: String, now: Date) async throws -> [ApprovalRecord] {
        var gone: [ApprovalRecord] = []
        for (index, record) in standing where record.reads(as: newest) {
            guard !(await ApprovalLifecycleBus.shared.isHeld(record)), case .object(let row) = rows[index],
                  case .object(let earlier) = record.payload, case .object(var payload) = newest.payload else { continue }
            let settled = JSONValue.object(answered(row, decision: .canceled, provenance: .local(decidedBy: record.asker + ", asking again"),
                                                    scope: nil, replacedBy: newest.id, lifeID: lifeID, now: now))
            guard let gave = ApprovalRecord(json: settled) else {
                throw ApprovalInboxError.malformedResponse("approval \(record.id) could not be read back")
            }
            let heard = payload["origin"]?.objectValue?["answerExperienceID"]
            var waiting = payload["waitingHeards"]?.arrayValue ?? []
            for earlierHeard in (earlier["waitingHeards"]?.arrayValue ?? []) + [earlier["origin"]?.objectValue?["answerExperienceID"] ?? .null]
            where earlierHeard != .null && earlierHeard != heard && !waiting.contains(earlierHeard) { waiting.append(earlierHeard) }
            payload["waitingHeards"] = waiting.isEmpty ? nil : .array(waiting)
            newest.payload = .object(payload)
            rows[index] = settled
            gone.append(gave)
        }
        return gone
    }

    public func keepNewestAskings() async throws -> Int {
        let lifeID = try DataRootLife.current(in: root)
        let gone = try await DurableFiles.withFileLock(approvalsPath) { [approvalsPath] () -> [ApprovalRecord] in
            let saved = try Self.loadApprovalsChecked(at: approvalsPath)
            var rows = saved.rows
            var left: [(index: Int, record: ApprovalRecord)] = saved.records.enumerated()
                .filter { $0.element.status == "pending" }
                .map { (index: $0.offset, record: $0.element) }
            left.sort { ($0.record.createdAt, $0.record.id) > ($1.record.createdAt, $1.record.id) }
            var gone: [ApprovalRecord] = []
            while !left.isEmpty {
                let first = left.removeFirst()
                var newest = first.record
                let replaced = try await Self.giveWay(left, to: &newest, in: &rows, lifeID: lifeID, now: Date())
                guard !replaced.isEmpty, case .object(var row) = rows[first.index] else { continue }
                row["payload"] = newest.payload
                rows[first.index] = .object(row)
                left.removeAll { standing in replaced.contains { $0.id == standing.record.id } }
                gone += replaced
            }
            if !gone.isEmpty { try await DurableFiles.writeJSON(.array(rows), to: approvalsPath) }
            return gone
        }
        await announce(gone)
        return gone.count
    }

    public func takeBackEndedAskers() async throws -> Int {
        let lifeID = try DataRootLife.current(in: root)
        let gone = try await DurableFiles.withFileLock(approvalsPath) { [approvalsPath] () -> [ApprovalRecord] in
            let saved = try Self.loadApprovalsChecked(at: approvalsPath)
            var rows = saved.rows, gone: [ApprovalRecord] = []
            for (index, record) in saved.records.enumerated() where record.needsItsEndedAsker {
                guard !(await ApprovalLifecycleBus.shared.isHeld(record)), case .object(let row) = rows[index] else { continue }
                rows[index] = .object(Self.answered(row, decision: .canceled, provenance: .local(decidedBy: ApprovalRecord.askerIsOver),
                                                    scope: nil, lifeID: lifeID, now: Date()))
                guard let settled = ApprovalRecord(json: rows[index]) else {
                    throw ApprovalInboxError.malformedResponse("approval \(record.id) could not be read back")
                }
                gone.append(settled)
            }
            if !gone.isEmpty { try await DurableFiles.writeJSON(.array(rows), to: approvalsPath) }
            return gone
        }
        await announce(gone)
        return gone.count
    }

    public static func standing(_ id: String, in records: [ApprovalRecord]) -> ApprovalRecord? {
        standing(id) { name in records.first { $0.id == name } }
    }

    package static func standing(_ id: String, lookup: (String) -> ApprovalRecord?) -> ApprovalRecord? {
        guard var record = lookup(id) else { return nil }
        var seen: Set<String> = [id]
        while let next = record.replacedBy, seen.insert(next).inserted, let taken = lookup(next) { record = taken }
        return record
    }
}
