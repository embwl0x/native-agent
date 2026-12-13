import Foundation
// Blueprint: | `AgentJobFlights.swift` | Live job tasks, runner cancellation ownership, the waits held on a job's flight landing, and an ended line reopened only when nothing flies it. |

actor AgentJobFlights {
    static let shared = AgentJobFlights()
    private struct Key: Hashable, Sendable {
        let root: URL
        let id: String
    }

    private var flights: [Key: (runner: (any JobRunner)?, task: Task<Void, Never>)] = [:]
    private var waits: [UUID: (keys: Set<Key>, landed: AsyncStream<String>.Continuation)] = [:]

    enum Reopening: Sendable { case flew, flying, refused }

    func fly(_ id: String, dataRoot: URL, runner: (any JobRunner)?, _ body: @escaping @Sendable () async -> Void) {
        launch(Key(root: dataRoot.standardizedFileURL, id: id), runner: runner, body)
    }

    func reopen(_ id: String, dataRoot: URL, _ open: @Sendable () throws -> AgentJob?,
                _ body: @escaping @Sendable (AgentJob) async -> Void) throws -> Reopening {
        let key = Key(root: dataRoot.standardizedFileURL, id: id)
        guard flights[key] == nil else { return .flying }
        guard let job = try open() else { return .refused }
        launch(key, runner: nil) { await body(job) }
        return .flew
    }

    private func launch(_ key: Key, runner: (any JobRunner)?, _ body: @escaping @Sendable () async -> Void) {
        flights[key] = (runner, Task.detached(priority: .utility) {
            await body()
            await self.land(key)
        })
    }

    func take(_ id: String, dataRoot: URL) -> (runner: (any JobRunner)?, task: Task<Void, Never>)? {
        flights.removeValue(forKey: Key(root: dataRoot.standardizedFileURL, id: id))
    }

    func listen(_ wait: UUID, to ids: [String], dataRoot: URL, landed: AsyncStream<String>.Continuation) -> [String] {
        let root = dataRoot.standardizedFileURL
        let flying = ids.filter { flights[Key(root: root, id: $0)] != nil }
        if flying.isEmpty { landed.finish() } else { waits[wait] = (Set(flying.map { Key(root: root, id: $0) }), landed) }
        return flying
    }

    func leave(_ wait: UUID) {
        waits.removeValue(forKey: wait)?.landed.finish()
    }

    private func land(_ key: Key) {
        flights.removeValue(forKey: key)
        for (wait, held) in waits where held.keys.contains(key) {
            held.landed.yield(key.id)
            let left = held.keys.subtracting([key])
            if left.isEmpty {
                waits.removeValue(forKey: wait)
                held.landed.finish()
            } else { waits[wait] = (left, held.landed) }
        }
    }
}
