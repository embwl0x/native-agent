import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `LoopTickAccounting.swift` | Per-tick accounting for progress, beats and failure |

/// Release execution ownership only after both body exit and caller cadence/backoff accounting settle.
actor LoopTickAccounting {
    private var recorded = false
    private var release: (@Sendable () async -> Void)?

    func releaseAfterRecording(_ action: @escaping @Sendable () async -> Void) async {
        if recorded {
            await action()
        } else {
            release = action
        }
    }

    func didRecord() async {
        recorded = true
        let action = release
        release = nil
        await action?()
    }
}
