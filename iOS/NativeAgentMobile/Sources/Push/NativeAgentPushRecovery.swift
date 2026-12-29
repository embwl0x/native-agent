import UIKit
import NativeAgentShared
// Blueprint: | `NativeAgentPushRecovery.swift` | Background execution, push recovery and settlement |

@MainActor
final class NativeAgentPushRecovery {
    private let application: UIApplication
    private let completion: NativeAgentRemotePushCompletionGate
    private var backgroundTask: BackgroundTime?
    private var task: Task<Void, Never>?

    init(application: UIApplication, completion: NativeAgentRemotePushCompletionGate) {
        self.application = application
        self.completion = completion
    }

    func start(userInfo: [AnyHashable: Any]) {
        backgroundTask = BackgroundTime("NativeAgent push recovery", application: application) { [weak self] in self?.expire() }
        guard backgroundTask?.active == true else {
            completion.complete(.noData)
            return
        }
        task = Task {
            let recovery = DeviceSyncRecovery(didApplyData: { [completion] in
                completion.noteAppliedData()
            })
            PushReceiptLedger.record(userInfo: userInfo)
            PhoneSenses.shared.wake()
            guard recovery.isActive else { task = nil; return }
            async let shared: Void = ChatStore.shared.sendWhatWasShared()
            if await iCloudBridge.shared.drainIfDeviceSyncPush(userInfo, recovery: recovery) {
                completion.noteAppliedData()
            }
            guard recovery.isActive else { task = nil; return }
            await PhoneHand.shared.finishLetters()
            _ = await iCloudSyncEngine.shared.mailboxOpening?.result
            guard recovery.isActive else { task = nil; return }
            PhoneGlanceFacts.shared.publish()
            await shared
            completion.complete(.noData)
            backgroundTask?.end()
            task = nil
        }
    }

    private func expire() {
        task?.cancel()
        completion.complete(.noData)
    }
}
