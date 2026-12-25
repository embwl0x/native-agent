import Foundation
import Synchronization
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `ApprovalExecutionOwners.swift` | Shared approval execution claims and retained outcome settlement for coordinator and resident drain; the claim is let go when the work ends, and work that did not finish or a result that could not be saved says so on its card |
public final class ApprovalExecutionOwners: Sendable {
    public struct Settlement: Sendable {
        public let action: JSONValue
        public let detail: String
        public var result: JSONValue? = nil
        public init(action: JSONValue, detail: String, result: JSONValue? = nil) {
            self.action = action; self.detail = detail; self.result = result
        }
    }
    private struct Key: Hashable {
        let root: String
        let approvalID: String
    }
    public static let shared = ApprovalExecutionOwners()
    public static let continuations = ApprovalExecutionOwners()
    private struct State {
        var active: Set<Key> = []
        var retained: [Key: Settlement] = [:]
    }
    private let state = Mutex(State())
    public func settlement(root: URL, approvalID: String) -> Settlement? {
        let key = Key(root: root.resolvingSymlinksInPath().standardizedFileURL.path, approvalID: approvalID)
        return state.withLock { $0.retained[key] }
    }
    public func retain(_ settlement: Settlement?, root: URL, approvalID: String) {
        let key = Key(root: root.resolvingSymlinksInPath().standardizedFileURL.path, approvalID: approvalID)
        state.withLock { $0.retained[key] = settlement }
        Fault.moved(.turns)
    }
    public func acquire(root: URL, approvalID: String) -> Bool {
        let key = Key(root: root.resolvingSymlinksInPath().standardizedFileURL.path, approvalID: approvalID)
        return state.withLock { $0.active.insert(key).inserted }
    }
    public func acquireRetained(root: URL, approvalID: String) throws -> Settlement? {
        let key = Key(root: root.resolvingSymlinksInPath().standardizedFileURL.path, approvalID: approvalID)
        return try state.withLock { state in
            guard let settlement = state.retained[key] else { return nil }
            guard state.active.insert(key).inserted else {
                throw NSError(domain: "NativeAgentApprovals", code: 409, userInfo: [
                    NSLocalizedDescriptionKey: "The execution receipt is still being saved. Retry the same decision after that save finishes."
                ])
            }
            return settlement
        }
    }
    public func holds(root: URL, approvalID: String) -> Bool {
        let key = Key(root: root.resolvingSymlinksInPath().standardizedFileURL.path, approvalID: approvalID)
        return state.withLock { $0.active.contains(key) }
    }
    public func release(root: URL, approvalID: String) {
        let key = Key(root: root.resolvingSymlinksInPath().standardizedFileURL.path, approvalID: approvalID)
        _ = state.withLock { $0.active.remove(key) }
    }

    @concurrent public static func settleExecution(_ id: String, inbox: ApprovalInbox,
        settlement: Settlement) async -> Result<ApprovalRecord, Error> {
        let dataRoot = inbox.root
        return await settle {
            shared.retain(settlement, root: dataRoot, approvalID: id)
            do {
                let record = try await inbox.annotateExecution(
                    id, executedAction: settlement.action, detail: settlement.detail, result: settlement.result)
                shared.retain(nil, root: dataRoot, approvalID: id)
                shared.release(root: dataRoot, approvalID: id)
                return .success(record)
            } catch {
                shared.release(root: dataRoot, approvalID: id)
                await inbox.showCard(id)
                return .failure(error)
            }
        }
    }

    @discardableResult
    public static func perform(_ record: ApprovalRecord, inbox: ApprovalInbox,
        isolation: isolated (any Actor)? = #isolation,
        operation: () async throws -> Settlement?
    ) async -> Bool {
        let dataRoot = inbox.root
        guard shared.acquire(root: dataRoot, approvalID: record.id) else { return false }
        var settlementOwnsRelease = false
        defer { if !settlementOwnsRelease { shared.release(root: dataRoot, approvalID: record.id) } }
        let settlement: Settlement
        if let retained = shared.settlement(root: dataRoot, approvalID: record.id) { settlement = retained }
        else {
            let id = record.id
            do {
                try? await inbox.markRunning(id)
                guard let returned = try await operation() else {
                    await settle { _ = try? await inbox.markRunning(id, running: false) }
                    return false
                }
                settlement = returned
            } catch {
                let words = error is CancellationError ? nil
                    : "It is not finished, and is carried out again when NativeAgent next opens. The cause: " + error.localizedDescription
                await settle {
                    do { try await inbox.markRunning(id, running: false, unfinished: words) }
                    catch { nativeLog("[approvals] %@ did not finish, and its card could not say so: %@", id, error.localizedDescription) }
                }
                return false
            }
        }
        settlementOwnsRelease = true
        if case .success = await settleExecution(record.id, inbox: inbox, settlement: settlement) { return true }
        return false
    }
}
