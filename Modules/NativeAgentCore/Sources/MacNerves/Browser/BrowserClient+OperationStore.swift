import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
import Synchronization
// Blueprint: | `BrowserClient+OperationStore.swift` | Browser run transition admission, commit and stranded-run recovery |

extension BrowserClient {
    enum RunState: Equatable, Sendable {
        case running, waitingApproval, cancelPending
        case terminal(BrowserOperationTerminalState)
        static let cancelPendingToken = "cancel_pending"

        init?(_ row: [String: JSONValue]?) {
            guard let status = row?["status"]?.stringValue else { return nil }
            switch status {
            case BrowserOperationInitialState.running.rawValue: self = .running
            case BrowserOperationInitialState.waitingApproval.rawValue: self = .waitingApproval
            case Self.cancelPendingToken: self = .cancelPending
            default:
                guard let terminal = BrowserOperationTerminalState(rawValue: status) else { return nil }
                self = .terminal(terminal)
            }
        }

        var isTerminal: Bool { if case .terminal = self { true } else { false } }
        var canCancel: Bool { self == .running || self == .waitingApproval }
    }

    private enum Recovery: Sendable { case ready, unavailable(String) }
    private static let recovery = Mutex<[URL: Recovery]>([:])

    public var recoveryIssue: String? {
        switch Self.recovery.withLock({ $0[runsPath.standardizedFileURL] }) {
        case .ready: return nil
        case .unavailable(let cause): return BrowserOperationStoreError.recoveryUnavailable(cause).localizedDescription
        case nil: return BrowserOperationStoreError.recoveryUnavailable("Startup recovery has not completed").localizedDescription
        }
    }

    private static func recoveryRefusal(_ message: String) -> ToolFailureError {
        ToolFailureError(message, effects: .none, owner: "browser_operation_recovery",
            code: "browser_operation_recovery_unavailable", status: .refused,
            instruction: """
                Preserve and repair the named browser run or projection feed, reconcile unknown effects by observing the existing page \
                without reopening its URL, then restart NativeAgent.
                """, recovery: .repair)
    }

    @concurrent public func canonicalRunIssues() async throws -> [String] {
        let snapshot = try await Self.readCanonicalSnapshot(at: runsPath)
        return snapshot.failures.keys.sorted().compactMap { snapshot.failures[$0] }
    }

    @concurrent func requireRunningForDispatch(id: String) async throws {
        let run = try await Self.canonicalRun(id: id.trimmingCharacters(in: .whitespacesAndNewlines), at: runsPath)
        switch RunState(run?.objectValue) {
        case .running?: return
        case .cancelPending?, .terminal(.canceled)?, .terminal(.denied)?: throw CancellationError()
        default: throw BrowserOperationStoreError.invalidTransition
        }
    }

    public static func browserRequestDigest(for start: BrowserOperationStart) -> String {
        CausalTransitionEvidence.opaqueIdentity([
            "browser.open_url",
            start.url,
            start.domain.lowercased(),
            start.initialState.rawValue,
            "visible",
            start.approvalId ?? "no-approval",
            start.captureSource ? "source" : "no-source",
            start.captureScreenshot ? "screenshot" : "no-screenshot",
            String(start.deadlineSeconds ?? 0),
        ].joined(separator: "|"))
    }

    @concurrent public func executeBrowserOperation(
        _ command: BrowserOperationCommand
    ) async throws -> BrowserOperationCommandResult {
        let result: BrowserOperationCommandResult
        switch command {
        case .start(let request):
            return try await commitStart(request)
        case .complete(let completion):
            result = try await commitCompletion(completion)
        case .cancel(let requestedID):
            result = try await commitCancel(requestedID: requestedID)
        case .recoverStrandedRunning:
            do {
                let recovered = try await recoverStrandedRunning()
                try await projectPendingBrowserReceipts()
                let snapshot = try await Self.readCanonicalSnapshot(at: runsPath)
                if let issue = snapshot.admissionIssue {
                    throw PersistenceCoreError.ioFailure(issue)
                }
                Self.recovery.withLock { $0[runsPath.standardizedFileURL] = .ready }
                return recovered
            } catch {
                Self.recovery.withLock { $0[runsPath.standardizedFileURL] = .unavailable(error.localizedDescription) }
                throw error
            }
        }
        do {
            try await projectPendingBrowserReceipts()
        } catch {
            if case .complete = command, let run = result.run {
                throw BrowserCompletionProjectionError(run: run, underlyingError: error)
            }
            if case .cancel = command, result.didTransition, let run = result.run {
                throw BrowserCancellationProjectionError(run: run, underlyingError: error)
            }
            throw error
        }
        return result
    }

    private func commitStart(
        _ request: BrowserOperationStart
    ) async throws -> BrowserOperationCommandResult {
        let identity = request.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !identity.isEmpty, identity.utf8.count <= 200 else {
            throw BrowserOperationStoreError.invalidIdentity
        }
        guard let parsed = try? BrowserActionRoutes.ValidBrowserURL(request.url) else {
            throw BrowserOperationStoreError.invalidURL
        }
        let domain = request.domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !domain.isEmpty, domain.utf8.count <= 253, domain == parsed.domain else {
            throw BrowserOperationStoreError.invalidDomain
        }
        if let deadline = request.deadlineSeconds, !(1...86_400).contains(deadline) {
            throw BrowserOperationStoreError.invalidDeadline
        }
        let digest = Self.browserRequestDigest(for: request)
        let timestamp = NativeTimestampFormat.sixDigitUTCOffset(now())

        return try await withCanonicalRunsLock {
            if let issue = self.recoveryIssue { throw Self.recoveryRefusal(issue) }
            let snapshot = try await Self.readCanonicalSnapshot(at: self.runsPath)
            if let issue = snapshot.admissionIssue {
                throw Self.recoveryRefusal(BrowserOperationStoreError.recoveryUnavailable(issue).localizedDescription)
            }
            var rows = snapshot.rows
            if let index = rows.firstIndex(where: { $0.objectValue?["id"]?.stringValue == identity }) {
                try snapshot.requireValid(index)
                guard rows[index].objectValue?["requestDigest"]?.stringValue == digest else {
                    throw BrowserOperationStoreError.conflictingIdempotencyKey
                }
                return BrowserOperationCommandResult(run: try Self.externalRun(rows[index]), didTransition: false)
            }

            var row: [String: JSONValue] = [
                "id": .string(identity),
                "url": .string(request.url),
                "domain": .string(domain),
                "status": .string(request.initialState.rawValue),
                "dryRun": .bool(false),
                "visible": .bool(true),
                "opened": .bool(false),
                "approvalId": request.approvalId.map(JSONValue.string) ?? .null,
                "sourceReceipt": request.captureSource
                    ? .object(["url": .string(request.url), "captureSource": .bool(true)])
                    : .null,
                "screenshotReceipt": .null,
                "createdAt": .string(timestamp),
                "updatedAt": .string(timestamp),
                "requestDigest": .string(digest),
                "verificationStatus": .string(
                    request.initialState == .running ? "pending" : "not_required"
                ),
            ]
            if let seconds = request.deadlineSeconds, request.initialState == .running {
                row["deadlineSeconds"] = .int(Int64(seconds))
                row["deadlineAt"] = .string(NativeTimestampFormat.sixDigitUTCOffset(now().addingTimeInterval(TimeInterval(seconds))))
            }
            let canonical = JSONValue.object(row)
            rows.append(canonical)
            rows = try Self.prunedCanonicalRuns(rows, preserving: snapshot)
            try self.writeCanonicalRuns(rows, preserving: snapshot)
            return BrowserOperationCommandResult(run: try Self.externalRun(canonical), didTransition: true)
        }
    }

    private func commitCompletion(
        _ completion: BrowserOperationCompletion
    ) async throws -> BrowserOperationCommandResult {
        guard !completion.requestDigest.isEmpty else {
            throw BrowserOperationStoreError.invalidRequestDigest
        }
        let timestamp = NativeTimestampFormat.sixDigitUTCOffset(now())
        return try await withCanonicalRunsLock {
            let snapshot = try await Self.readCanonicalSnapshot(at: self.runsPath)
            var rows = snapshot.rows
            guard let index = rows.firstIndex(where: { $0.objectValue?["id"]?.stringValue == completion.id }),
                  case .object(var row) = rows[index] else {
                if let issue = snapshot.admissionIssue { throw PersistenceCoreError.ioFailure(issue) }
                throw BrowserOperationStoreError.runNotFound
            }
            try snapshot.requireValid(index)
            guard rows[index].objectValue?["requestDigest"]?.stringValue == completion.requestDigest else {
                throw BrowserOperationStoreError.conflictingIdempotencyKey
            }
            guard let current = RunState(row) else { throw BrowserOperationStoreError.invalidTransition }
            if current.isTerminal {
                return BrowserOperationCommandResult(run: try Self.externalRun(rows[index]), didTransition: false)
            }
            let state: BrowserOperationTerminalState = current == .cancelPending ? .canceled : completion.state
            row["status"] = .string(state.rawValue)
            row["opened"] = .bool(completion.opened)
            row["sourceReceipt"] = completion.sourceReceipt
            row["screenshotReceipt"] = completion.screenshotReceipt
            if case .object(let receipt) = completion.sourceReceipt,
               receipt["outcomeKind"] == .string("outcome_unknown") {
                row["outcomeKind"] = .string("outcome_unknown")
                if !completion.opened { row["opened"] = .null }
            }
            row["updatedAt"] = .string(timestamp)
            row["completedAt"] = .string(timestamp)
            row["verificationStatus"] = .string(
                state == .succeeded && completion.opened ? "satisfied"
                    : state == .failed ? "failed" : "not_required"
            )
            if state == .canceled {
                row["canceledAt"] = .string(timestamp)
            } else if completion.state == .denied {
                row["deniedAt"] = .string(timestamp)
            }
            row.removeValue(forKey: "deadlineAt")
            try Self.stageProjection(on: &row, status: state.rawValue, at: timestamp)
            rows[index] = .object(row)
            try self.writeCanonicalRuns(rows, preserving: snapshot)
            return BrowserOperationCommandResult(run: try Self.externalRun(rows[index]), didTransition: true)
        }
    }

    private func commitCancel(requestedID: String?) async throws -> BrowserOperationCommandResult {
        let timestamp = NativeTimestampFormat.sixDigitUTCOffset(now())
        let normalized = requestedID?.trimmingCharacters(in: .whitespacesAndNewlines)
        return try await withCanonicalRunsLock {
            let snapshot = try await Self.readCanonicalSnapshot(at: self.runsPath)
            var rows = snapshot.rows
            if let normalized, !normalized.isEmpty,
               let index = rows.firstIndex(where: { $0.objectValue?["id"]?.stringValue == normalized }) {
                try snapshot.requireValid(index)
            }
            let index = rows.firstIndex { candidate in
                let identityMatches = normalized == nil || normalized?.isEmpty == true
                    || candidate.objectValue?["id"]?.stringValue == normalized
                guard identityMatches else { return false }
                guard !snapshot.isDamaged(candidate) else { return false }
                return RunState(candidate.objectValue)?.canCancel == true
            }
            guard let index, case .object(var row) = rows[index] else {
                if let issue = snapshot.admissionIssue { throw PersistenceCoreError.ioFailure(issue) }
                let notFound: JSONValue = .object([
                    "id": normalized.flatMap { $0.isEmpty ? nil : JSONValue.string($0) } ?? .null,
                    "status": .string("not_found"),
                    "createdAt": .string(timestamp),
                ])
                return BrowserOperationCommandResult(run: notFound, didTransition: false)
            }
            let executing = RunState(row) == .running
            row["status"] = .string(executing ? RunState.cancelPendingToken : BrowserOperationTerminalState.canceled.rawValue)
            row["canceledAt"] = .string(timestamp)
            row["updatedAt"] = .string(timestamp)
            row["verificationStatus"] = .string(executing ? "pending" : "not_required")
            row.removeValue(forKey: "deadlineAt")
            if executing { row["opened"] = .null }
            if !executing {
                row["completedAt"] = .string(timestamp)
                try Self.stageProjection(on: &row, status: "canceled", at: timestamp)
            }
            rows[index] = .object(row)
            try self.writeCanonicalRuns(rows, preserving: snapshot)
            return BrowserOperationCommandResult(run: try Self.externalRun(rows[index]), didTransition: true)
        }
    }

    private func recoverStrandedRunning() async throws -> BrowserOperationCommandResult {
        let currentDate = now()
        let timestamp = NativeTimestampFormat.sixDigitUTCOffset(currentDate)
        return try await withCanonicalRunsLock {
            let snapshot = try await Self.readCanonicalSnapshot(at: self.runsPath)
            var rows = snapshot.rows
            var recovered = 0
            var last: JSONValue?
            for index in rows.indices {
                guard snapshot.failures[index] == nil else { continue }
                let status = RunState(rows[index].objectValue)
                guard status == .running || status == .cancelPending,
                      case .object(var row) = rows[index] else { continue }
                let terminal = (status == .cancelPending ? BrowserOperationTerminalState.canceled : .failed).rawValue
                row["status"] = .string(terminal)
                row["opened"] = .null
                row["errorCode"] = .string("restart_stranded_running")
                row["outcomeKind"] = .string("outcome_unknown")
                row["verificationStatus"] = .string("failed")
                row["completedAt"] = .string(timestamp)
                row["updatedAt"] = .string(timestamp)
                row.removeValue(forKey: "deadlineAt")
                try Self.stageProjection(on: &row, status: terminal, at: timestamp)
                rows[index] = .object(row)
                last = rows[index]
                recovered += 1
            }
            if recovered > 0 {
                try self.writeCanonicalRuns(rows, preserving: snapshot)
            }
            return BrowserOperationCommandResult(
                run: try last.map(Self.externalRun),
                didTransition: recovered > 0,
                recoveredCount: recovered
            )
        }
    }
}
