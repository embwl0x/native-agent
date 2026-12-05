import Foundation
import NativeAgentCore
import PersistenceCore
import MacNerves
import NativeAgentShared
import SenseCore
// Blueprint: | `AgentContactTasks+BridgeLifecycle.swift` | Ordered bridge activation, approval and receipt observation, and worker refresh. |

extension AgentContactTasks {
    /// Listener transitions are ordered even when their actor hops arrive out of order. Stop retires passive resources; accepted turns keep their record-owned
    /// worker and settle normally. Explicit cancel is separate.
    public nonisolated func setBridgeAdmission(_ active: Bool, revision: UInt64) {
        bridgeAdmission.set(active, revision: revision)
    }
    public func setBridgeActive(_ active: Bool, revision: UInt64) {
        guard revision > bridgeRevision else { return }
        bridgeRevision = revision
        accepting = active
        lifecycle = UUID()
        approvalRefreshPending = false
        approvalObservation?.cancel()
        approvalRefresh?.cancel()
        receiptObservation?.cancel(); receiptObservation = nil
        for delivery in pushDeliveries.values { delivery.worker.cancel() }
        pushConfigs.removeAll()
        if active {
            scheduleApprovalRefresh()
            for record in records.values { restoreCallbacks(record.task) }
            if let saved = try? retainedTasksAwaitingRecovery() {
                for task in saved where task.owesCallbacks && records[task.id] == nil {
                    restoreCallbacks(task)
                }
            }
        } else {
            for id in Array(records.keys) {
                records[id]?.subscribers.values.forEach { $0.finish() }
                records[id]?.waiters.values.forEach {
                    $0.result = .failure(CancellationError())
                    $0.done.resume()
                }
                records[id]?.subscribers.removeAll()
                records[id]?.waiters.removeAll()
            }
        }
    }
    func scheduleApprovalRefresh() {
        guard bridgeIsActive,
              records.values.contains(where: { !$0.task.state.terminal }) else { return }
        if approvalRefresh != nil {
            approvalRefreshPending = true
            return
        }
        approvalRefreshPending = false
        let generation = lifecycle
        approvalRefresh = Task {
            defer {
                approvalRefresh = nil
                // An inbox read can suspend after a running worker was skipped. Keep its settlement wake, as well as a retiring observer's wake.
                if bridgeIsActive, approvalRefreshPending || lifecycle != generation || approvalObservation == nil {
                    scheduleApprovalRefresh()
                }
            }
            await observeApprovals()
            guard lifecycle == generation, !Task.isCancelled else { return }
            await refreshApprovals()
        }
    }
    func observeApprovals() async {
        guard bridgeIsActive, approvalObservation == nil else { return }
        let generation = lifecycle
        let receipts = AgentContactReceiptObservation()
        receiptObservation = receipts
        approvalObservation = Task { [weak self] in
            await withTaskGroup(of: Void.self) { group in
                group.addTask { [weak self] in
                    let events = await ApprovalLifecycleBus.shared.events()
                    guard !Task.isCancelled else { return }
                    await self?.refreshApprovals(generation: generation)
                    for await event in events where event.phase == .resolved {
                        guard !Task.isCancelled else { return }
                        await self?.refreshApprovals(generation: generation)
                    }
                }
                group.addTask { [weak self] in
                    for await _ in receipts.events {
                        guard !Task.isCancelled else { return }
                        await self?.refreshApprovals(generation: generation)
                    }
                }
            }
            await self?.approvalObservationFinished()
        }
    }
    private func approvalObservationFinished() {
        approvalObservation = nil
        if bridgeIsActive { scheduleApprovalRefresh() }
    }
    private func refreshApprovals(generation: UUID? = nil) async {
        let generation = generation ?? lifecycle
        guard bridgeIsActive, lifecycle == generation, !Task.isCancelled else { return }
        for id in Array(records.keys) {
            guard let record = records[id], !record.task.state.terminal,
                  record.worker == nil, record.task.approvalIDs?.isEmpty == false else { continue }
            var approvals: [ApprovalRecord] = []
            for approvalID in record.task.approvalIDs ?? [] {
                guard let approval = try? await inbox.get(approvalID) else { break }
                guard bridgeIsActive, lifecycle == generation, !Task.isCancelled else { return }
                approvals.append(approval)
            }
            guard approvals.count == record.task.approvalIDs?.count,
                  approvals.allSatisfy({ $0.status == "resolved" }),
                  records[id]?.task.state.terminal == false else { continue }
            if approvals.contains(where: { $0.decision != "approved" }) {
                finish(id, outcome: .init(state: .canceled, parts: [], detail: "The user declined or canceled the permission card"))
            } else if approvals.allSatisfy({ $0.executedAction != nil }) {
                let succeeded = approvals.allSatisfy { approval in
                    guard case .object(let receipt) = approval.executedAction else { return false }
                    if case .string(let resultClass) = receipt["resultClass"] { return resultClass == "succeeded" }
                    let reply = ToolResult(approval.executedAction!)
                    return reply.outcome == .succeeded
                }
                finish(id, outcome: .init(state: succeeded ? .completed : .failed,
                    parts: approvals.compactMap { $0.detail.map(AgentContactPart.text) },
                    detail: succeeded ? "Approved work finished" : "Approved work did not confirm success"))
            } else {
                progress(id, .working)
            }
        }
    }
}

/// Canonical replay writes its receipt before emitting chatTurnCompleted.
final class AgentContactReceiptObservation: Sendable {
    let token: NotificationCenter.ObservationToken
    let events: AsyncStream<Void>
    private let feed: AsyncStream<Void>.Continuation
    init() {
        let pair = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        events = pair.stream
        feed = pair.continuation
        token = NotificationCenter.default.addObserver(for: ChatTurnCompleted.self) { _ in pair.continuation.yield(()) }
    }
    func cancel() { NotificationCenter.default.removeObserver(token); feed.finish() }
    deinit { cancel() }
}
