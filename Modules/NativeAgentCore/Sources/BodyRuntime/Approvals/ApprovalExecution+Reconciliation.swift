import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
import MindCore
import MacNerves
import DeskCore
import ProviderRouting
// Blueprint: | `ApprovalExecution+Reconciliation.swift` | Approval execution reconciliation and Desk settlement |
extension ApprovalExecution {
    public static func settleDeskWaits(dataRoot: URL) async {
        guard !Task.isCancelled else { return }
        do {
            let approvals = try await ApprovalInbox(root: dataRoot).list(filter: ApprovalFilter())
            guard !Task.isCancelled else { return }
            try await settle {
                _ = try await DeskStore(dataRoot: dataRoot).settleWaits { item in
                    let tokens = [item.blockedReason, item.waitingOn].compactMap { $0?.lowercased() }
                        .flatMap { $0.split { !$0.isHexDigit && $0 != "-" } }.filter { $0.count >= 8 }
                    let named = approvals.filter { row in tokens.contains { row.id.lowercased().hasPrefix($0) } }
                    guard named.count == 1, let row = ApprovalInbox.standing(named[0].id, in: approvals),
                          let decision = row.decision else { return nil }
                    let line = (row.takenBack ? "Taken back unanswered" : "Decided: \(decision)" + (row.decidedBy.map { " by \($0)" } ?? ""))
                        + (row.resolvedAt.map { " on \($0.prefix(10))" } ?? "")
                    return ("\(line) (approval \(row.id)).", decision == "approved" ? .todo : .blocked,
                            decision == "approved" ? nil : "\(line) — needs a new plan")
                }
            }
        } catch {
            nativeLog("[deskApprovalWait] Desk waits on decided approvals were not settled: \(error)")
        }
    }
    public static func settleDeskWaitsOnEveryResolve(dataRoot: URL) async {
        let events = await ApprovalLifecycleBus.shared.events()
        await settleDeskWaits(dataRoot: dataRoot)
        for await event in events where event.phase == .resolved {
            guard !Task.isCancelled else { return }
            await settleDeskWaits(dataRoot: dataRoot)
        }
    }
    public struct ApprovalExecutor {
        let action: String
        let execute: (ApprovalRecord) async throws -> Void
        public init(action: String, execute: @escaping (ApprovalRecord) async throws -> Void) {
            self.action = action
            self.execute = execute
        }
    }
    struct Recovery: Sendable {
        let folded: Int
        let ended: Int
        let open: Int

        var summary: String { "\(ended) new endings, \(open) still open, \(folded) requests folded" }
    }

    func reconcileUnappliedApprovalExecutions(dataRoot: URL, records: [ApprovalRecord]) async throws -> Recovery {
        let inbox = ApprovalInbox(root: dataRoot)
        let folded: Int
        do { folded = try await inbox.keepNewestAskings() + inbox.takeBackEndedAskers() }
        catch is CancellationError { throw CancellationError() }
        catch { throw ToolFailureError("Could not fold approval requests: " + error.localizedDescription, effects: .unknown) }
        await Self.reconcileUnappliedApprovalExecutions(kinds: approvalExecutors(turn: nil), records: records)
        let retry = await reconcileUnappliedChatToolApprovalExecutions(dataRoot: dataRoot, records: records)
        await reconcileUnappliedConnectorActionApprovals(dataRoot: dataRoot, records: records)
        await settleInterruptedApprovals(dataRoot: dataRoot, records: records)
        return try await checkpointApprovalReconciliation(dataRoot: dataRoot, records: records, retry: retry, folded: folded)
    }

    private func settleInterruptedApprovals(dataRoot: URL, records: [ApprovalRecord]) async {
        let inbox = ApprovalInbox(root: dataRoot)
        for rec in records where rec.decision == "approved" && rec.executedAction == nil
            && rec.payload.objectValue?["kind"] == .string("agent_acp_live_approval") {
            guard let decided = rec.resolvedAt.flatMap(NativeTimestampFormat.parseISO8601FractionalFirst),
                  decided < AbandonedTurnReconciler.processEpoch else { continue }
            _ = await ApprovalExecutionOwners.perform(rec, inbox: inbox, operation: {
                let live: ApprovalRecord
                do { live = try await inbox.get(rec.id) }
                catch is CancellationError { return nil }
                guard live.executedAction == nil else { return nil }
                return Self.interruptedSettlement(action: rec.action, detail: """
                    No record confirms delivery of the approval before the previous app process ended. Whether the peer acted on the answer is unknown.
                    """)
            })
        }
    }
    static func interruptedSettlement(action: String, op: String = "approval_interrupted", fields: [String: JSONValue] = [:],
                                      detail: String? = nil) -> ApprovalExecutionOwners.Settlement {
        .init(action: .object(fields.merging(["op": .string(op), "action": .string(action), "status": .string("stopped"),
                  "reason": .string("interrupted"), "effects": .string("unknown")]) { _, fixed in fixed }),
              detail: detail ?? "\(action) had started when the app closed after its approval; whether it took effect is unknown. It was not run again.")
    }
    struct ApprovalReconciliationCursor: Codable, Equatable {
        var stamp = ""
        var boundaryIDs: Set<String> = []
        var retry: [String] = []
        static func saved(_ root: URL) -> Kept<Self> {
            Kept.at(root.appendingPathComponent("workflows/approvals/reconciliation-cursor.json"), empty: Self(), form: .json())
        }
    }
    public static func resolvedApprovalsForReconciliation(
        dataRoot: URL
    ) async throws -> [ApprovalRecord] {
        let inbox = ApprovalInbox(root: dataRoot)
        do {
            let cursor = try ApprovalReconciliationCursor.saved(dataRoot).read()
            let rows = try await inbox.list(filter: .resolved)
            let page = rows.filter {
                let stamp = $0.resolvedAt ?? $0.createdAt
                return stamp > cursor.stamp || (stamp == cursor.stamp
                    && !cursor.boundaryIDs.contains($0.id))
            }.sorted {
                ($0.resolvedAt ?? $0.createdAt, $0.id) < ($1.resolvedAt ?? $1.createdAt, $1.id)
            }.prefix(ApprovalInbox.storedApprovalCap)
            let ids = Set(page.map(\.id))
            let retainedIDs = Set(rows.map(\.id))
            let retryIDs = Set(cursor.retry.filter { retainedIDs.contains($0) }
                .prefix(ApprovalInbox.storedApprovalCap))
            return Array(page) + rows.filter { record in
                guard !ids.contains(record.id) else { return false }
                if retryIDs.contains(record.id) { return true }
                guard ApprovalInbox.continuationClaimIsOpen(record) || ApprovalInbox.continuationIsPending(record),
                      let replay = Self.chatToolApprovalReplay(from: record),
                      let session = NativeAgentChatSessionID.normalizedPathComponent(replay.sessionId),
                      !(replay.surface == "connector_action" && session.hasPrefix("ephemeral:connector_action:")) else { return false }
                return true
            }
        } catch {
            if error is CancellationError { throw error }
            nativeLog("[approvalReconcile] scan failed: \(String(describing: error))")
            throw ToolFailureError("Could not scan saved approval decisions: " + error.localizedDescription, effects: .none)
        }
    }
    private func checkpointApprovalReconciliation(
        dataRoot: URL, records: [ApprovalRecord], retry: Set<String>, folded: Int
    ) async throws -> Recovery {
        guard !records.isEmpty else { return Recovery(folded: folded, ended: 0, open: 0) }
        let refreshed: [ApprovalRecord]
        do { refreshed = try await ApprovalInbox(root: dataRoot).list(filter: .resolved) }
        catch is CancellationError { throw CancellationError() }
        catch { throw ToolFailureError("Could not verify approval endings: " + error.localizedDescription, effects: .unknown) }
        let missing = Set(records.filter { $0.executedAction == nil }.map(\.id))
        let ended = Set(refreshed.filter { $0.executedAction != nil }.map(\.id)).intersection(missing)
        let selected = Set(records.map(\.id))
        let domains = approvalExecutors(turn: nil)
        let unresolved = refreshed.filter { record in
            selected.contains(record.id) && ((record.executedAction == nil && (record.decision == "approved"
                || record.action.hasPrefix("connector.action.")
                || domains.contains { executor in ExecutionEventVocabulary.matches(record.action, executor.action) }))
                || retry.contains(record.id))
        }.map(\.id)
        let retainedIDs = Set(refreshed.map(\.id))
        let awaitingEnding = refreshed.filter { record in
            selected.contains(record.id) && record.executedAction == nil && Self.chatToolApprovalReplay(from: record) != nil
        }
        let open = Set(unresolved).union(awaitingEnding.map(\.id))
        let recovery = Recovery(folded: folded, ended: ended.count, open: open.count)
        do {
            try ApprovalReconciliationCursor.saved(dataRoot).edit { cursor in
                cursor.retry.removeAll { selected.contains($0) || !retainedIDs.contains($0) }
                cursor.retry.append(contentsOf: unresolved)
                for row in records {
                    let stamp = row.resolvedAt ?? row.createdAt
                    if stamp > cursor.stamp {
                        cursor.stamp = stamp
                        cursor.boundaryIDs = []
                    }
                    if stamp == cursor.stamp {
                        cursor.boundaryIDs.insert(row.id)
                    }
                }
                cursor.boundaryIDs.formIntersection(retainedIDs)
            }
            return recovery
        } catch is CancellationError { throw CancellationError() }
        catch { throw ToolFailureError("Could not save approval checkpoint (\(recovery.summary)): " + error.localizedDescription, effects: .unknown) }
    }
    static func reconcileUnappliedApprovalExecutions(kinds: [ApprovalExecutor], records: [ApprovalRecord]) async {
        for kind in kinds {
            for rec in records where rec.executedAction == nil
                && ExecutionEventVocabulary.matches(rec.action, kind.action) {
                nativeLog("[approvalReconcile] reconciling unexecuted resolved \(kind.action) "
                    + "\(rec.id) (decision: \(rec.decision ?? "?"))")
                do { try await kind.execute(rec) }
                catch { nativeLog("[approvalReconcile] \(kind.action) failed for \(rec.id): \(error)") }
            }
        }
    }
    public func approvalExecutors(turn: Turn?) -> [ApprovalExecutor] {
        let client = self
        return [
            ApprovalExecutor(
                action: "rem.proposal",
                execute: { await client.applyResolvedREMProposal(from: $0) }),
            ApprovalExecutor(
                action: "browser.open_url",
                execute: { try await self.executeResolvedBrowserRun(from: $0) }),
            ApprovalExecutor(
                action: StudioCanonProposal.approvalAction,
                execute: { await self.applyResolvedStudioCanonProposal(from: $0) }),
            ApprovalExecutor(
                action: ApprovalInbox.skillScriptInstallAction,
                execute: { await self.applyResolvedSkillScriptInstall(from: $0, turn: turn) }),
            ApprovalExecutor(action: MemoryKindBackfill.action,
                execute: { await MemoryApprovalTransactions.applyResolvedKindBackfill(from: $0, dataRoot: self.dataRoot) }),
        ]
    }
}
