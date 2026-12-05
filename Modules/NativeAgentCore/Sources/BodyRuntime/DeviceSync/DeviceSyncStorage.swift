import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `DeviceSyncStorage.swift` | Serial phone storage work and retained outcome-read state. |

actor DeviceSyncStorage {
    var nonOutcomeRevisions: [URL: SnapshotTailOpLog.FileStamp] = [:]
    var owedOutcomesCache: (directory: URL, stamp: SnapshotTailOpLog.FileStamp, messages: [BridgeMessage])?

    func perform<T: Sendable>(_ work: @Sendable () throws -> T) rethrows -> T { try work() }
}
