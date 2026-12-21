import Foundation
// Blueprint: | `AgentJobFlights.swift` | Live tasks, cancellation, scoped Codex observations and pickup deadlines, waiters and exclusive reopening. |

actor AgentJobFlights {
    static let shared = AgentJobFlights()
    private struct Key: Hashable, Sendable {
        let root: URL
        let id: String
    }

    private struct Flight {
        let runner: (any JobRunner)?
        let task: Task<Void, Never>
        var observation: (source: CodexSessions.Source, refresh: @Sendable () -> Void)?
        var pickupBy: Date?
    }
    private var flights: [Key: Flight] = [:]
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
        flights[key] = Flight(runner: runner, task: Task.detached(priority: .utility) {
            await body()
            await self.land(key)
        })
    }

    func take(_ id: String, dataRoot: URL) -> (runner: (any JobRunner)?, task: Task<Void, Never>)? {
        guard let flight = flights.removeValue(forKey: Key(root: dataRoot.standardizedFileURL, id: id)) else { return nil }
        return (flight.runner, flight.task)
    }

    func observeCodex(_ id: String, source: CodexSessions.Source, pickupBy: Date?, refresh: @escaping @Sendable () -> Void) {
        let key = Key(root: source.root.standardizedFileURL, id: id)
        guard flights[key] != nil, !Task.isCancelled else { return }
        flights[key]?.observation = (source, refresh)
        flights[key]?.pickupBy = pickupBy
        if pickupBy != nil { DelegationOutcomeLoop.WorkRemaining(root: source.root).post() }
    }

    func refreshCodex(_ id: String, source: CodexSessions.Source) {
        guard let watch = flights[Key(root: source.root.standardizedFileURL, id: id)]?.observation,
              watch.source == source else { return }
        watch.refresh()
    }

    func pickedUp(_ id: String, root: URL) {
        flights[Key(root: root.standardizedFileURL, id: id)]?.pickupBy = nil
    }

    func nextPickup(in root: URL) -> Date? {
        let path = root.standardizedFileURL
        return flights.compactMap { $0.key.root == path ? $0.value.pickupBy : nil }.min()
    }

    func checkPickups(in root: URL, now: Date) {
        let path = root.standardizedFileURL
        for (key, flight) in flights where key.root == path {
            guard let due = flight.pickupBy, due <= now else { continue }
            flights[key]?.pickupBy = nil
            flight.observation?.refresh()
        }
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
