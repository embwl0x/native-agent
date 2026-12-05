import Foundation
import MindCore
import PersistenceCore
// Blueprint: | `MemoryV2NativeStackSnapshot+CloudKit.swift` | Memory stack diagnostics with opt-in CloudKit account status. |

extension MemoryV2NativeStackSnapshot {
    public static func load(dataRoot: URL = PersistenceCore.defaultDataRoot()) async -> Self {
        var snap = await read(dataRoot: dataRoot)
        snap.cloudKitAccountStatus = await nativeAgentCloudKitAccountStatus()

        return snap
    }
}
