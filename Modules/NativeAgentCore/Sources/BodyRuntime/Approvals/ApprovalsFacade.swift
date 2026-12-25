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
    private var records: [ApprovalRecord] = []
    private var refreshErrorText: String?
    private var hasLoadedSnapshot = false
    private let latest = LatestRead()
    private var observers: [UUID: AsyncStream<Void>.Continuation] = [:]
    private var resolutions: [String: (decision: String, task: Task<ApprovalRecord, Error>)] = [:]

    public init(dataRoot: URL) { self.dataRoot = dataRoot }

    deinit {
        for continuation in observers.values { continuation.finish() }
    }

    nonisolated private var inbox: ApprovalInbox {
        ApprovalInbox(root: dataRoot)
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
        if changed { signalChange() }
        return try result.get()
    }

    struct Snapshot: Sendable, Equatable {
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
        if let (inFlight, task) = resolutions[trimmedID] {
            if inFlight != normalizedDecision {
                throw NSError(domain: "NativeAgentApproval", code: 409, userInfo: [
                    NSLocalizedDescriptionKey:
                        "This request is already being \(inFlight). That decision was not sent."
                ])
            }
            return try await task.value
        }
        let task = Task<ApprovalRecord, Error> {
            let resolved = try await coordinator.resolveApproval(id: trimmedID, decision: decision, turn: turn)
            let index = records.firstIndex { $0.id == resolved.id }
            let changed = index.map { records[$0] != resolved } ?? true
            latest.write {
                if let index {
                    if changed { records[index] = resolved }
                } else {
                    records.insert(resolved, at: 0)
                }
            }
            if changed { signalChange() }
            return resolved
        }
        resolutions[trimmedID] = (normalizedDecision, task)
        defer { resolutions[trimmedID] = nil }
        return try await task.value
    }
}
