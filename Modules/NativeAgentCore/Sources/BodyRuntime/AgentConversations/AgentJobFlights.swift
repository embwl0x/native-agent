import Foundation
// Blueprint: | `AgentJobFlights.swift` | Live job tasks and runner cancellation ownership. |

/// The live runs of this app: the stop reaches the consuming task and the door that serves it. The agent's own line has no door: ending its stream stops its
/// turn.
actor AgentJobFlights {
    static let shared = AgentJobFlights()
    private struct Key: Hashable, Sendable {
        let root: URL
        let id: String
    }

    private var flights: [Key: (runner: (any JobRunner)?, task: Task<Void, Never>)] = [:]

    func fly(_ id: String, dataRoot: URL, runner: (any JobRunner)?, _ body: @escaping @Sendable () async -> Void) {
        let key = Key(root: dataRoot.standardizedFileURL, id: id)
        flights[key] = (runner, Task.detached(priority: .utility) {
            await body()
            await self.land(key)
        })
    }

    func take(_ id: String, dataRoot: URL) -> (runner: (any JobRunner)?, task: Task<Void, Never>)? {
        flights.removeValue(forKey: Key(root: dataRoot.standardizedFileURL, id: id))
    }

    private func land(_ key: Key) { flights.removeValue(forKey: key) }
}
