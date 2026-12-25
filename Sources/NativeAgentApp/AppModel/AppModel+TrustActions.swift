import Foundation
import AppKit
import BodyRuntime
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import MacNerves
import AppIntents
import Observation
import SwiftUI
import MindCore
import ProviderRouting
import SenseCore
// Blueprint: | `AppModel+TrustActions.swift` | `AppModel`: Trust policy, backups, approval resolution and Mac control commands |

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

    func backUpNow() async -> (ok: Bool, words: String, copy: LifeCopy?) {
        do {
            let made = try await engine.copies.make(reason: "asked for")
            statusText = made.words
            return (true, made.words, made.copy)
        } catch {
            let words = UserFacingError.message(error, action: "make a copy of me")
            recordTrustActionFailure(words, cause: error)
            return (false, words, nil)
        }
    }

    func goBack(to id: String) async throws -> (restarting: Bool, words: String) {
        switch try await engine.copies.goBack(to: id) {
        case .preparing(let at):
            let words = "Getting ready to go back to how the agent was \(at.formatted(date: .abbreviated, time: .shortened)). Everything stays as it is until "
                + "a restart; Trust → Your data → Copies of me shows how far it is."
            statusText = words
            return (false, words)
        case .ready(let at):
            var spawnFailure: Error?
            AppRelaunch.relaunchApp(terminate: AppDelegate.terminateFromRunLoop, onSpawnFailure: { spawnFailure = $0 })
            if let spawnFailure {
                ModuleLog.app("[relaunch] failed to spawn relaunch helper for %@: %@", Bundle.main.bundlePath, "\(spawnFailure)")
                throw ToolFailureError("Everything is ready, but NativeAgent could not restart itself: \(spawnFailure.localizedDescription) "
                    + "Quit NativeAgent and open it again to finish.", effects: .none, owner: "backup.restore")
            }
            let words = "Restarting to go back to how the agent was \(at.formatted(date: .abbreviated, time: .shortened))."
            statusText = words
            return (true, words)
        }
    }

    func resolveApproval(_ shown: ShownRequest, decision: String) async throws -> ApprovalRecord {
        try await engine.approvals.resolveApproval(
            id: shown.id, decision: decision,
            coordinator: .app(), turn: ApprovalResolutionProvenance.local(decidedBy: "mac_ui").resolvingTurn(dataRoot: engine.dataRoot)
                .with(\.shownRequest, shown)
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
