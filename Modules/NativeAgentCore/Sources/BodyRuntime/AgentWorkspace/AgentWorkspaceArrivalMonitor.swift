import Foundation
import Synchronization
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `AgentWorkspaceArrivalMonitor.swift` | Observe exact source invalidations for workspace arrivals |

final class AgentWorkspaceArrivalMonitor: Sendable {
    private let state = Mutex((dirty: Set(["agents", "human", "bots"]), watcher: Optional<FileChangeWatcher>.none))
    init(dataRoot: URL) {
        let paths = ["agents": AgentConversationStore.relativePath, "human": "chat/sessions.json",
                 "bots": "bots/shelf-index.json"]
            .mapValues { dataRoot.appendingPathComponent($0) }
        let watcher = FileChangeWatcher(paths: Array(paths.values)) { [weak self] path in
            self?.invalidate(Set(paths.filter { $0.value.standardizedFileURL == path.standardizedFileURL }.keys))
        }
        state.withLock { $0.watcher = watcher }
    }
    func invalidate(_ sources: Set<String> = ["agents", "human", "bots"]) {
        state.withLock { $0.dirty.formUnion(sources) }
    }
    func takeChanged() -> Set<String> {
        state.withLock { state in defer { state.dirty = [] }; return state.dirty }
    }
}
