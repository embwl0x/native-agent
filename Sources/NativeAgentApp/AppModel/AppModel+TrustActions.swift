import Foundation
import AppKit
import BodyRuntime
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import MacNerves
import WidgetKit
import AppIntents
import Observation
import SwiftUI
import MindCore
import ProviderRouting
import SenseCore
// Blueprint: | `AppModel+TrustActions.swift` | `AppModel`: Trust policy, backups, approval resolution and Mac control commands |

enum BackupCreationOutcome {
    case created(BackupRecord, String)
    case failed(String)
}

@MainActor
extension AppModel {

    @MainActor
    func saveChromeControlEnabled(_ enabled: Bool) async {
        do {
            let savedPolicy = try await TrustPolicyActions(dataRoot: engine.dataRoot).saveChromeControlEnabled(enabled)
            applySavedTrustPolicy(
                savedPolicy,
                status: enabled ? "Chrome control enabled" : "Chrome control disabled"
            )
            await engine.chrome.reconcilePolicy(context: .init(dataRoot: engine.dataRoot))
        } catch {
            recordTrustActionFailure(UserFacingError.message(error, action: "save Chrome control"), cause: error)
        }
    }

    @MainActor
    func saveKillSwitchEnabled(_ enabled: Bool) async -> Bool {
        do {
            let savedPolicy = try await TrustPolicyActions(dataRoot: engine.dataRoot).saveKillSwitchEnabled(enabled)
            applySavedTrustPolicy(savedPolicy, status: enabled ? "Everything paused" : "Pause lifted")
            return true
        } catch {
            recordTrustActionFailure(UserFacingError.message(error, action: "save Pause everything"), cause: error)
            return false
        }
    }

    @MainActor
    func applySavedTrustPolicy(_ policy: TrustPolicy, status: String? = nil) {
        engine.trust.publishPolicy(policy)
        if let status {
            statusText = status
        }
    }

    func recordTrustActionFailure(_ message: String, cause: Error? = nil) {
        statusText = message
        statusCause = cause?.localizedDescription
    }

    @MainActor
    @discardableResult
    func createBackup(reason: String) async -> BackupCreationOutcome {
        let receipt: String
        let result: BackupCreationOutcome
        var cause: String?
        do {
            let backup = try await TrustBackupPersistence.createBackup(
                reason: reason, dataRoot: firstRunDataRoot
            )
            receipt = "Backup created at \(backup.createdAt): \(backup.reason)"
            result = .created(backup, receipt)
        } catch {
            receipt = UserFacingError.message(error, action: "make a backup")
            result = .failed(receipt)
            cause = error.localizedDescription
        }
        await refreshBackupList(preserving: receipt, cause: cause)
        return result
    }

    @MainActor
    @discardableResult
    func restoreBackup(_ backup: BackupRecord) async -> TrustCenterActionOutcome {
        let receipt: String
        let outcome: TrustCenterActionOutcome
        var cause: String?
        do {
            let result = try await TrustBackupPersistence.restoreBackup(
                id: backup.id, dataRoot: firstRunDataRoot
            )
            if result.requiresRestart {
                var spawnFailure: Error?
                AppRelaunch.relaunchApp(terminate: AppDelegate.terminateFromRunLoop, onSpawnFailure: { spawnFailure = $0 })
                if let spawnFailure {
                    ModuleLog.app("[relaunch] failed to spawn relaunch helper for %@: %@", Bundle.main.bundlePath, "\(spawnFailure)")
                    let message = """
                        Backup \(backup.id) is validated and staged, but NativeAgent could not restart itself: \(spawnFailure.localizedDescription) The \
                        staged restore installs when NativeAgent next opens: quit NativeAgent and open it again. Do not restore it again.
                        """
                    statusText = message
                    statusCause = spawnFailure.localizedDescription
                    return .stagedWithoutRestart(message)
                }
                let message = """
                    Restore validated and staged. NativeAgent is restarting to install the backup and carry only readable current requests and consumption \
                    evidence. A turn in progress when the backup was taken is restored as stopped; nothing from the backup runs on its own.
                    """
                statusText = message
                return .saved(message)
            }
            let scopes = TrustBackupPersistence.scopeNames(for: result.restored)
            let restoredDescription = scopes.isEmpty ? "no matching data scopes" : scopes.joined(separator: ", ")
            receipt = """
                Restore completed at \(result.restoredAt): \"\(backup.reason)\" from \(backup.createdAt). Safety backup created first. Restored: \
                \(restoredDescription).
                """
            outcome = .saved(receipt)
        } catch {
            receipt = "Restore failed for \"\(backup.reason)\" from \(backup.createdAt). "
                + UserFacingError.cause(error, action: "restore that backup")
            cause = error.localizedDescription
            outcome = .failed(receipt)
        }
        await refreshBackupList(preserving: receipt, cause: cause)
        return outcome
    }

    @MainActor
    private func refreshBackupList(preserving receipt: String, cause: String? = nil) async {
        do {
            try await engine.trust.refreshBackups()
            statusText = receipt
            statusCause = cause
        } catch {
            statusText = "\(receipt) " + UserFacingError.message(error, action: "refresh the backup list")
            statusCause = [cause, error.localizedDescription].compactMap { $0 }.joined(separator: "; ")
        }
    }

    func resolveApproval(id: String, decision: String) async throws -> ApprovalRecord {
        try await engine.approvals.resolveApproval(
            id: id, decision: decision,
            coordinator: .app(), turn: ApprovalResolutionProvenance.local(decidedBy: "mac_ui").resolvingTurn(dataRoot: engine.dataRoot)
        )
    }


    func saveMacControlPolicy(
        _ policy: MacControlPolicyWireSnapshot,
        comparedTo baseline: MacControlPolicyWireSnapshot,
        guardedByLockedPolicy: (@Sendable ([String: JSONValue]) throws -> Void)? = nil
    ) async throws -> TrustPolicy {
        try await TrustPolicyActions(dataRoot: engine.dataRoot)
            .saveMacControlPolicy(policy, comparedTo: baseline, guardedByLockedPolicy: guardedByLockedPolicy)
    }

    func macControlNotify(title: String, message: String) async throws -> Bool {
        let turn = TurnRequest(message: "", sessionID: nil, surface: "native_actions",
            envelope: TurnEnvelope.personOnMac("mac_ui:mac_control.notify", surface: "native_actions")).turn(dataRoot: engine.dataRoot)
        return try await engine.trust.notify(
            title: title, message: message,
            notificationCenterAdapter: MacNotificationPosting(turn: turn), turn: turn
        )
    }


}
