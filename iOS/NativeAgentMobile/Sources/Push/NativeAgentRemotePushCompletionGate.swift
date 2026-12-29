import UIKit
import Synchronization
// Blueprint: | `NativeAgentRemotePushCompletionGate.swift` | Once-only remote push completion and applied data |

@MainActor
final class NativeAgentRemotePushCompletionGate {
    private var completed = false
    private nonisolated let appliedData = Mutex(false)
    private let completionHandler: (UIBackgroundFetchResult) -> Void

    init(_ completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        self.completionHandler = completionHandler
    }

    nonisolated func noteAppliedData() { appliedData.withLock { $0 = true } }

    func complete(_ result: UIBackgroundFetchResult) {
        guard !completed else { return }
        completed = true
        completionHandler(appliedData.withLock { $0 } ? .newData : result)
    }
}
