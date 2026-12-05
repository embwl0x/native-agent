import UIKit
// Blueprint: | `NativeAgentRemotePushCompletionGate.swift` | Once-only remote push completion and applied data |

/// UIKit completion belongs to one recovery owner, including OS withdrawal of background execution.
@MainActor
final class NativeAgentRemotePushCompletionGate {
    private var completed = false
    private var appliedData = false
    private let completionHandler: (UIBackgroundFetchResult) -> Void

    init(_ completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        self.completionHandler = completionHandler
    }

    func noteAppliedData() { appliedData = true }

    func complete(_ result: UIBackgroundFetchResult) {
        guard !completed else { return }
        completed = true
        completionHandler(appliedData ? .newData : result)
    }
}
