import Foundation
import PersistenceCore
import Synchronization
// Blueprint: | `MemoryStore+SelfInMind.swift` | `MemoryStore.selfStorage`: the store that holds the self in mind, one per data root |

extension MemoryStore {
    private static let openedSelfStorage = Mutex<[String: Task<MemoryStorage, any Error>]>([:])

    public static func selfStorage(dataRoot: URL) async throws -> MemoryStorage {
        let key = dataRoot.standardizedFileURL.resolvingSymlinksInPath().path
        let opening = openedSelfStorage.withLock { opened -> Task<MemoryStorage, any Error> in
            if let held = opened[key] { return held }
            let task = Task {
                return try await resolvedStorage(dataRoot: dataRoot)
            }
            opened[key] = task
            return task
        }
        do {
            return try await opening.value
        } catch {
            openedSelfStorage.withLock { opened in
                if opened[key] == opening { opened[key] = nil }
            }
            throw error
        }
    }
}
