// Blueprint: | `DeviceSyncRecovery.swift` | Recovery cancellation and applied-data observation |

public struct DeviceSyncRecovery: Sendable {
    public let didApplyData: (@Sendable () -> Void)?

    public init(didApplyData: (@Sendable () -> Void)? = nil) {
        self.didApplyData = didApplyData
    }

    public var isActive: Bool { !Task.isCancelled }
}

