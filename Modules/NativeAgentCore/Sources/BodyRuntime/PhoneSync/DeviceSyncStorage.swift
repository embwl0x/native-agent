import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `DeviceSyncStorage.swift` | Serial phone storage work. |

actor DeviceSyncStorage {
    func perform<T: Sendable>(_ work: @Sendable () throws -> T) rethrows -> T { try work() }
}
