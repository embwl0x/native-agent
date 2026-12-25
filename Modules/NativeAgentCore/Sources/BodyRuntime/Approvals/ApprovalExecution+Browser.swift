import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import MacNerves
// Blueprint: | `ApprovalExecution+Browser.swift` | Retain returned browser outcomes until receipted. |

extension ApprovalExecution {
    func executeResolvedBrowserRun(from rec: ApprovalRecord) async throws {
        guard rec.action == "browser.open_url", rec.state == .resolved,
              let decision = rec.approvalDecision else { return }
        let owners = ApprovalExecutionOwners.shared
        guard owners.acquire(root: dataRoot, approvalID: rec.id) else {
            throw BrowserError.busy
        }
        var settlementOwnsRelease = false
        defer { if !settlementOwnsRelease { owners.release(root: dataRoot, approvalID: rec.id) } }
        if let retained = owners.settlement(root: dataRoot, approvalID: rec.id) {
            settlementOwnsRelease = true
            _ = try await settleApprovalExecution(rec.id, dataRoot: dataRoot, settlement: retained).get()
            if retained.action.objectValue?["error"] != nil { throw BrowserError.badRequest(retained.detail) }
            return
        }
        try? await ApprovalInbox(root: dataRoot).markRunning(rec.id)
        let settlement: ApprovalExecutionOwners.Settlement
        var executionFailure: (any Error)?
        do {
            let run: JSONValue
            let request = try BrowserActionRoutes.browserApprovalPayload(rec)
            let runsPath = BrowserClient.defaultClient(dataRoot: dataRoot).runsPath
            if let terminal = try await BrowserClient.terminalRun(id: request.runID, at: runsPath) {
                run = terminal
                await effects.observeBrowserMotorAction(runID: request.runID, dataRoot: dataRoot)
            } else {
                switch decision {
                case .approved:
                    run = try await effects.executeApprovedBrowserRun(from: rec)
                case .denied, .canceled:
                    run = try await effects.finishRejectedBrowserRun(from: rec)
                }
            }
            let status = try JSONRow(run).string("status")
            settlement = .init(action: run, detail: "Browser navigation \(status)")
        } catch let error as BrowserCompletionProjectionError {
            executionFailure = error
            let status = try JSONRow(error.run).string("status")
            settlement = .init(action: error.run,
                detail: "Browser navigation \(status); receipt projection unavailable: \(error.underlyingError.localizedDescription)")
        } catch {
            executionFailure = error
            settlement = .init(action: .object([
                "action": .string(rec.action), "status": .string("failed"),
                "error": .string(error.localizedDescription),
            ]), detail: "Browser navigation FAILED: \(error.localizedDescription)")
        }
        settlementOwnsRelease = true
        let saved = await settleApprovalExecution(rec.id, dataRoot: dataRoot, settlement: settlement)
        do { _ = try saved.get() }
        catch {
            throw NSError(domain: "NativeAgentBrowserApproval", code: 500, userInfo: [
                NSLocalizedDescriptionKey: """
                    \(settlement.detail). Approval annotation unavailable: \(error.localizedDescription). The execution outcome is retained for \
                    receipt-only repair.
                    """
            ])
        }
        if let executionFailure { throw executionFailure }
    }
}
