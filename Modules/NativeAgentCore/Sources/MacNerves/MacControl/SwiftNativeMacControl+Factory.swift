import Foundation
import PersistenceCore
// Blueprint: | `SwiftNativeMacControl+Factory.swift` | Assemble the native Mac control adapters and stores |

public func makeMacControl(
    policyProvider: (any MacControlPolicyProvider)? = nil,
    auditDataRoot: URL? = nil,
    notificationCenterAdapter: (any NotificationPosting)? = nil
) -> any MacControlClient {
    return SwiftNativeMacControl(
        notificationCenterAdapter: notificationCenterAdapter,
        policyProvider: policyProvider,
        auditDataRoot: auditDataRoot,
        operationStore: auditDataRoot.map { MacControlOperationStore(dataRoot: $0) },
        permissionDataRoot: auditDataRoot ?? defaultDataRoot()
    )
}
