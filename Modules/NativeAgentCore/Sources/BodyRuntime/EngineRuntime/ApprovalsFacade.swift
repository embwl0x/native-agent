import Foundation
import MacNerves
import NativeAgentShared
import PersistenceCore
import MindCore
import NativeAgentCore
import DeskCore
// Blueprint: | `ApprovalsFacade.swift` | Publish checked approval reads and compare and settle decisions |

public actor ApprovalsFacade {
    public nonisolated let dataRoot: URL
    private let counts: CountsFeedProjection
    private var records: [ApprovalRecord] = []
    private var refreshErrorText: String?
    private var hasLoadedSnapshot = false
    private let latest = LatestRead()
    private var observers: [UUID: AsyncStream<Void>.Continuation] = [:]
    private var resolutionTasks: [String: Task<ApprovalRecord, Error>] = [:]
    private var resolutionDecisions: [String: String] = [:]

    public init(dataRoot: URL, counts: CountsFeedProjection) {
        self.dataRoot = dataRoot
        self.counts = counts
    }

    deinit {
        for continuation in observers.values { continuation.finish() }
    }

    nonisolated private var inbox: SwiftNativeApprovalInbox {
        SwiftNativeApprovalInbox(root: dataRoot)
    }

    public func list() async throws -> [ApprovalRecord] {
        var changed = false
        let result: Result<[ApprovalRecord], Error> = await latest.read({
            do { return .success(try await inbox.list(filter: .all)) }
            catch { return .failure(error) }
        }, publish: { result in
            switch result {
            case .success(let loaded):
                let rowsChanged = records != loaded
                changed = rowsChanged || !hasLoadedSnapshot || refreshErrorText != nil
                if rowsChanged { records = loaded }
                hasLoadedSnapshot = true
                refreshErrorText = nil
            case .failure(let error):
                let detail = ApprovalLoadFailurePresentation.banner(error: error, retainedApprovalCount: records.count)
                changed = refreshErrorText != detail
                refreshErrorText = detail
            }
        })
        await publishFace()
        if changed { signalChange() }
        return try result.get()
    }

    public func refresh() async {
        do { _ = try await list() }
        catch { /* The checked read publishes its cause beside retained rows. */ }
    }

    struct Snapshot: Sendable {
        let records: [ApprovalRecord]
        let status: String?
    }

    func snapshot() -> Snapshot {
        Snapshot(records: records,
                 status: refreshErrorText.map(NativeAppSecretRedactor.redactText) ?? (hasLoadedSnapshot ? nil : "Checking approvals…"))
    }

    public func changes() -> AsyncStream<Void> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        observers[id] = continuation
        continuation.yield()
        continuation.onTermination = { [weak self] _ in Task { await self?.removeObserver(id) } }
        return stream
    }

    private func removeObserver(_ id: UUID) { observers.removeValue(forKey: id) }

    private func signalChange() {
        for continuation in observers.values { continuation.yield() }
    }

    private func publishFace() async {
        let value = ApprovalsFace(
            waitingCount: hasLoadedSnapshot ? WorkOverviewRead.waitingApprovals(records).count : nil,
            error: refreshErrorText.map(NativeAppSecretRedactor.redactText)
        )
        await counts.updateApprovals(value)
    }

    public func resolveApproval(
        id: String, decision: String, coordinator: ApprovalExecution, turn: Turn
    ) async throws -> ApprovalRecord {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else {
            throw NSError(domain: "NativeAgentApproval", code: 400, userInfo: [
                NSLocalizedDescriptionKey: "The approval request has no identifier."
            ])
        }
        let normalizedDecision = decision.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let task = resolutionTasks[trimmedID] {
            // Only the same decision can join an executor already in flight.
            if let inFlight = resolutionDecisions[trimmedID], inFlight != normalizedDecision {
                throw NSError(domain: "NativeAgentApproval", code: 409, userInfo: [
                    NSLocalizedDescriptionKey:
                        "This request is already being \(inFlight). That decision was not sent."
                ])
            }
            return try await task.value
        }
        let task = Task<ApprovalRecord, Error> {
            let resolved = try await coordinator.resolveApproval(id: trimmedID, decision: decision, turn: turn)
            let changed = !records.contains(resolved)
            latest.write {
                if let index = records.firstIndex(where: { $0.id == resolved.id }) {
                    if records[index] != resolved { records[index] = resolved }
                } else {
                    records.insert(resolved, at: 0)
                }
            }
            await publishFace()
            if changed { signalChange() }
            return resolved
        }
        resolutionTasks[trimmedID] = task
        resolutionDecisions[trimmedID] = normalizedDecision
        defer {
            resolutionTasks.removeValue(forKey: trimmedID)
            resolutionDecisions.removeValue(forKey: trimmedID)
        }
        return try await task.value
    }
}
