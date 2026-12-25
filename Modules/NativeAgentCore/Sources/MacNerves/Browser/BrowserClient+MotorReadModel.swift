import NativeAgentCore
import Foundation
import PersistenceCore
// Blueprint: | `BrowserClient+MotorReadModel.swift` | `BrowserClient.motorActionReadModel`: canonical payload-free projection |

public enum BrowserMotorReadModelError: Error, Sendable, Equatable {
    case invalidRunsDocument
    case invalidMatchingRun
    case invalidTimestamp
}

extension BrowserClient: MotorActionReadModelProviding {
    @concurrent public func motorActionReadModel(actionId: String) async throws -> MotorActionReadModel? {
        let runID = actionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !runID.isEmpty else { return nil }
        let snapshot: CanonicalRuns
        do {
            snapshot = try await Self.readCanonicalSnapshot(at: runsPath)
        } catch {
            throw BrowserMotorReadModelError.invalidRunsDocument
        }
        guard let run = try snapshot.run(id: runID)?.objectValue else { return nil }
        guard let persistedStatus = run["status"]?.stringValue, let state = RunState(run) else {
            throw BrowserMotorReadModelError.invalidMatchingRun
        }
        let phase: MotorActionPhase
        let verification: MotorVerificationState
        let expectedEvidence: String?
        switch state {
        case .running, .cancelPending:
            phase = .running
            verification = .pending
            expectedEvidence = "browser_navigation_terminal"
        case .waitingApproval:
            phase = .awaitingApproval
            verification = .notStarted
            expectedEvidence = "approval_resolution"
        case .terminal(.succeeded):
            phase = .succeeded
            verification = run["opened"] == .bool(true) ? .satisfied : .notRequired
            expectedEvidence = nil
        case .terminal(.failed):
            phase = .failed
            verification = .failed
            expectedEvidence = nil
        case .terminal(.canceled), .terminal(.denied):
            phase = .cancelled
            verification = .notRequired
            expectedEvidence = nil
        }

        let opaqueID = CausalTransitionEvidence.opaqueIdentity(runID)
        return MotorActionReadModel(
            domain: "browser",
            actionIdentity: opaqueID,
            phase: phase,
            domainState: persistedStatus,
            verification: verification,
            expectedNextEvidence: expectedEvidence,
            updatedAt: try canonicalMotorTimestamp(run: run, status: persistedStatus)
        )
    }

    private func canonicalMotorTimestamp(run: [String: JSONValue], status: String) throws -> String {
        let key: String
        switch status {
        case "canceled", RunState.cancelPendingToken:
            key = "canceledAt"
        case "denied":
            key = "deniedAt"
        case "succeeded", "failed":
            key = "completedAt"
        default:
            key = "updatedAt"
        }
        guard let value = run[key]?.stringValue, Self.isBoundedISOTimestamp(value) else {
            throw BrowserMotorReadModelError.invalidTimestamp
        }
        return value
    }

    private static func isBoundedISOTimestamp(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= 64 else { return false }
        return value.utf8.allSatisfy { byte in
            (byte >= 48 && byte <= 57)
                || byte == 84
                || byte == 90
                || byte == 43
                || byte == 45
                || byte == 58
                || byte == 46
        }
    }
}
