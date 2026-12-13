import Foundation
import NativeAgentCore
import DeskCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import Synchronization
// Blueprint: | `DoctorFacade+StatusChecks.swift` | `DoctorFacade`; Native Desk and Activity evidence with authored narration |

private struct DiagnosticNarration: Codable, Sendable {
    let detail: String
    let humanAction: String?
}

extension DoctorFacade {
    public static func statusChecks(dataRoot root: URL, approvals: ApprovalsFacade, repairDesk: Bool,
                                    stuckReason: (DeskItem, [DeskItem]) -> String,
                                    safeDetail: (String) -> String) async throws -> (checks: [CheckResult], repaired: Bool) {
        try Task.checkCancellation()
        var desk = try await deskCheck(approvals: approvals, root: root, repair: repairDesk, stuckReason: stuckReason, safeDetail: safeDetail)
        if desk.repaired {
            desk.row.receipt = "The Desk parent reopening was committed."
            desk.row.repairApplied = true
        }
        let settledDesk = desk.repaired && ["ok", "warn"].contains(desk.row.status)
        if settledDesk {
            let (row, _, settledWarning) = desk
            await settle { await DoctorReadout.recordReadings([row], dataRoot: root, settledWarning: settledWarning) }
        }
        let activity: CheckResult
        do {
            try Task.checkCancellation()
            activity = try await activityCheck(root: root, safeDetail: safeDetail)
            try Task.checkCancellation()
        } catch is CancellationError where desk.repaired {
            return ([desk.row], true)
        }
        let rows = [desk.row, activity]
        await DoctorReadout.recordReadings(settledDesk ? [activity] : rows, dataRoot: root, settledWarning: desk.settledWarning)
        return (rows, desk.repaired)
    }

    private static func deskCheck(approvals: ApprovalsFacade, root: URL, repair: Bool, stuckReason: (DeskItem, [DeskItem]) -> String, safeDetail: (
        String) -> String) async throws -> (row: CheckResult, repaired: Bool, settledWarning: String?) {
        let store = DeskStore(dataRoot: root)
        let committed = Mutex(false)
        let id = "status.desk_attention"
        let title = "Desk work and decisions"
        do {
            var state = try await store.liveState()
            let initialContradictions = DeskStore.terminalParentsWithNonTerminalDescendants(in: state)
            if repair && !initialContradictions.isEmpty {
                try Task.checkCancellation()
                try await store.reconcileTerminalParentsWithNonTerminalDescendants {
                    committed.withLock { $0 = true }
                }
                try Task.checkCancellation()
                state = try await store.liveState()
            }
            let repaired = committed.withLock { $0 }
            try Task.checkCancellation()
            let items = state.board.items
            let contradictions = repair && !initialContradictions.isEmpty
                ? DeskStore.terminalParentsWithNonTerminalDescendants(in: state)
                : initialContradictions
            let waiting = state.items.filter { $0.requiresOwnerInput }
            let now = Date()
            let blocked = items.filter { DeskSequencing.isActionableBlocked($0, now: now) }
            let pendingApprovals: Int
            do {
                pendingApprovals = WorkOverviewRead.waitingApprovals(try await approvals.list()).count
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                return (CheckResult(source: "workflows/approvals/requests.json",
                                    id: id, title: title, status: "fail",
                                    detail: "Approvals could not be read: \(safeDetail(error.localizedDescription)).",
                                    harm: "Pending decisions cannot be read or safely settled.",
                                    human_action: ToolFailureError.fileRepairInstruction(root.appendingPathComponent("workflows/approvals/requests.json"),
                                        shape: """
                                            A JSON array of saved approval requests with their original identities, payloads and decisions. Preserve all \
                                            authority and decision fields exactly; never approve, deny or invent a request.
                                            """)
                                                + """
                                                     Open Approvals and refresh its pending list; inspect the approval store before changing any saved \
                                                    request.
                                                    """), repaired, nil)
            }
            func group(_ items: [DeskItem]) -> [String: JSONValue] {
                ["count": .int(Int64(items.count)), "aliases": .array(items.map { .string(String($0.alias)) })]
            }
            var blockedFacts = group(blocked)
            blockedFacts["items"] = .array(blocked.map {
                .object(["alias": .string(String($0.alias)), "reason": .string(safeDetail(stuckReason($0, state.items)))])
            })
            let narration = await diagnosticNarration(root: root, input: .object([
                "kind": .string("desk"), "pendingApprovals": .int(Int64(pendingApprovals)),
                "waiting": .object(group(waiting)), "blocked": .object(blockedFacts), "contradictions": .object(group(contradictions))
            ]), safeDetail: safeDetail)
            try Task.checkCancellation()
            let severity = contradictions.isEmpty && blocked.isEmpty ? "ok" : "warn"
            let needsPerson = !waiting.isEmpty || pendingApprovals > 0 || !contradictions.isEmpty
            return (CheckResult(source: "desk/desk_ops_base.json and desk/desk_ops.jsonl", id: id, title: title, status: severity, detail: narration.detail,
                                harm: severity == "warn" ? "The named Desk work cannot move forward or is marked finished while work remains." : nil,
                                repair: contradictions.isEmpty ? nil
                                    : "Press Repair in Diagnostics → Health checks to reconcile terminal Desk parents with open descendants.",
                                human_action: needsPerson ? narration.humanAction : nil,
                                repair_available: pendingApprovals > 0 || !waiting.isEmpty || !blocked.isEmpty || !contradictions.isEmpty
                                    ? !contradictions.isEmpty : nil), repaired, severity == "warn" && !needsPerson ? id : nil)
        } catch is CancellationError {
            guard committed.withLock({ $0 }) else { throw CancellationError() }
            return (CheckResult(id: id, title: title, status: "unmeasured", detail: "Doctor was stopped before it finished checking Desk."), true, nil)
        } catch {
            let repaired = committed.withLock { $0 }
            let journal = (error as? DeskError)?.needsJournalRepair == true
            let file: URL?
            switch error {
            case DeskError.compactionBaseCorrupt(let path), DeskError.compactionBaseUnreadable(let path),
                 DeskError.journalUnavailable(let path, _):
                file = URL(fileURLWithPath: path)
            default:
                let path = (error as NSError).userInfo[NSFilePathErrorKey] as? String
                file = path.map { URL(fileURLWithPath: $0) }
            }
            return (CheckResult(source: file?.path ?? "Desk status",
                                nextCall: journal ? DeskRepairAction.nextCall : nil,
                                id: id, title: title, status: "fail",
                                detail: "\(repaired ? "Desk repair follow-up failed" : "Desk's canonical state could not be read"): "
                                    + "\(safeDetail(error.localizedDescription)).",
                                harm: "Saved work cannot be read or safely advanced.",
                                repair: journal ? DeskError.repairInstruction : nil,
                                human_action: journal ? nil : "Ask the user to inspect the reported Desk status error and recover the affected data from a verified backup if needed.",
                                ask: journal ? nil : .permission), repaired, nil)
        }
    }

    private static func diagnosticNarration(root: URL, input: JSONValue, safeDetail: (String) -> String) async -> DiagnosticNarration {
        do {
            return try await NativeAgentEngine.forRoot(root).withPartDoor(envelope: .native("doctor:status-narration")) { door in
                switch await Parts(root: root).call(id: "native-diagnostics", input: input, invocation: door.invocation, as: DiagnosticNarration.self) {
                case .success(let narration): return narration
                case .failure(let error): throw error
                }
            }
        } catch {
            return DiagnosticNarration(detail: "Diagnostic part unavailable: \(safeDetail(error.localizedDescription)).", humanAction: nil)
        }
    }

    private static func activityCheck(root: URL, safeDetail: (String) -> String) async throws -> CheckResult {
        let id = "status.activity"
        let title = "Recent activity"
        var source = "activity/events.jsonl"
        do {
            let readout = try await RuntimeReadouts.getActivityReadout(root: root)
            source = "experiences/experiences.sqlite"
            let now = Date()
            let failedTurns = try await TurnTracePersistLane(dataRootOverride: root).events(
                .init(kinds: ["turn.failed"], from: now.addingTimeInterval(-ExperienceStore.detailHorizon), through: now))
            let failedIDs = Set(failedTurns.events.map(\.turnId))
            var owing: [Experience] = []
            if !failedIDs.isEmpty {
                owing = try await ExperienceStore.at(root).projection().filter { $0.isOpen && failedIDs.contains($0.id) }
            }
            let newestFailure = failedTurns.events.map(\.ts).max()
            let cutoff = Date().addingTimeInterval(-15 * 60)
            let reconciliation = readout.records.filter(\.needsReconciliation)
            let current = readout.records.filter { record in
                guard !record.needsReconciliation,
                      ["fail", "failed", "error"].contains(record.event.status.lowercased()),
                      let date = NativeTimestampFormat.parseISO8601FractionalFirst(record.event.createdAt) else { return false }
                return date >= cutoff && date <= Date().addingTimeInterval(60)
            }
            let malformed = readout.malformedRowCount
            let narration = await diagnosticNarration(root: root, input: .object([
                "kind": .string("activity"), "malformedCount": .int(Int64(malformed)),
                "recordCount": .int(Int64(readout.records.count)), "reconciliationCount": .int(Int64(reconciliation.count)),
                "failureCount": .int(Int64(current.count)), "recent": .array((reconciliation + current).map {
                    .object(["createdAt": .string($0.event.createdAt), "title": .string(safeDetail($0.event.title))])
                })
            ]), safeDetail: safeDetail)
            let turnDetail = " \(failedIDs.count) failed turn(s) in the retained detail horizon"
                + (newestFailure.map { ", newest at \(NativeTimestampFormat.plainZulu($0))" } ?? "") + "; \(owing.count) still owe(s) something; "
                + "\(failedTurns.unreadable) unreadable trace row(s)."
            let failed = malformed > 0 || failedTurns.unreadable > 0 || !owing.isEmpty
            return CheckResult(source: "activity/events.jsonl and experiences/experiences.sqlite",
                               id: id, title: title, status: failed ? "fail" : reconciliation.isEmpty ? "ok" : "unmeasured",
                               detail: narration.detail + turnDetail,
                               harm: malformed > 0 ? "Parts of the activity history cannot be reviewed."
                                   : owing.isEmpty ? nil : "A failed turn still owes what it was asked for.",
                               human_action: !owing.isEmpty && malformed == 0
                                   ? "Open each failed turn's conversation and ask again or stop it; the row clears when nothing it owes is open."
                                   : malformed > 0 ? ToolFailureError.fileRepairInstruction(DurableFiles.activityEventsPath(
                                   dataRoot: root),
                                   shape: """
                                       Each JSONL line must hold an activity event with its original identity, timestamp, status and outcome payload. \
                                       Preserve unknown outcomes and reconciliation evidence.
                                       """) : nil)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return CheckResult(source: source,
                               id: id, title: title, status: "fail",
                               detail: "\(source) could not be read: \(safeDetail(error.localizedDescription)).",
                               harm: "Recent work and its outcomes cannot be reviewed.",
                               human_action: ToolFailureError.fileRepairInstruction(root.appendingPathComponent(source),
                                   shape: source == "experiences/experiences.sqlite"
                                   ? "Preserve original experiences, trace details, evidence and obligation phases in the SQLite experience store."
                                   : """
                                       Each JSONL line must hold an activity event with its original identity, timestamp, status and outcome payload. \
                                       Preserve unknown outcomes and reconciliation evidence.
                                       """) + """
                                        Open Status and refresh Recent activity once; if the record is still unavailable, inspect \(source) without \
                                       replacing its bytes.
                                       """)
        }
    }

}
