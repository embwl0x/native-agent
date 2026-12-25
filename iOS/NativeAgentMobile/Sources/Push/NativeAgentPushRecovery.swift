import UIKit
import NativeAgentShared
// Blueprint: | `NativeAgentPushRecovery.swift` | Background execution, push recovery and settlement |

@MainActor
final class NativeAgentPushRecovery {
    private let application: UIApplication
    private let completion: NativeAgentRemotePushCompletionGate
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var task: Task<Void, Never>?

    init(application: UIApplication, completion: NativeAgentRemotePushCompletionGate) {
        self.application = application
        self.completion = completion
    }

    func start(userInfo: [AnyHashable: Any]) {
        backgroundTask = application.beginBackgroundTask(
            withName: "NativeAgent push recovery", expirationHandler: Self.expirationHandler(for: self))
        guard backgroundTask != .invalid else {
            completion.complete(.noData)
            return
        }
        task = Task {
            let recovery = DeviceSyncRecovery(didApplyData: { [completion] in
                Task { @MainActor in completion.noteAppliedData() }
            })
            PushReceiptLedger.record(userInfo: userInfo)
            PhoneSenses.shared.wake()
            if recovery.isActive, await iCloudBridge.shared.drainIfDeviceSyncPush(userInfo, recovery: recovery) {
                completion.noteAppliedData()
            }
            PhoneGlanceFacts.shared.publish()
            if recovery.isActive { await ChatStore.shared.sendWhatWasShared() }
            completion.complete(.noData)
            endBackgroundExecution()
            task = nil
        }
    }

    private func expire() {
        task?.cancel()
        completion.complete(.noData)
        endBackgroundExecution()
    }

    private nonisolated static func expirationHandler(for owner: NativeAgentPushRecovery) -> @Sendable () -> Void {
        { [weak owner] in Task { @MainActor in owner?.expire() } }
    }

    private func endBackgroundExecution() {
        guard backgroundTask != .invalid else { return }
        application.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}
