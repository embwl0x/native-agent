import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `AgentJobFlights.swift` | Every live attempt, boarded before it starts: its halt, who waits on its stop, the drain at quit, scoped Codex observations and pickup deadlines, waiters, exclusive reopening and a working job that nothing attends. |

actor AgentJobFlights {
    static let shared = AgentJobFlights()
    private struct Key: Hashable, Sendable {
        let root: URL
        let id: String
    }

    private struct Flight {
        var halt: (@Sendable (JobHalt) -> Void)?
        var asked: [JobHalt] = []
        var stopping = 0
        var answered = ScopedWaiter()
        let landed = ScopedWaiter()
        var observation: (source: CodexSessions.Source, refresh: @Sendable () -> Void)?
        var pickupBy: Date?
    }
    private var flights: [Key: Flight] = [:]
    private var landed: Set<Key> = []
    private var changingWatch: Set<Key> = []
    private var leaving: Set<URL> = []
    enum Change: Sendable { case job, gap(String), user, elapsed }
    private var waits: [UUID: (keys: Set<Key>, landed: AsyncStream<Change>.Continuation)] = [:]

    enum Reopening: Sendable { case flew, flying, refused }

    func board(_ id: String, dataRoot: URL) -> Bool { board(Key(root: dataRoot.standardizedFileURL, id: id)) }

    private func board(_ key: Key) -> Bool {
        guard flights[key] == nil else { return false }
        landed.remove(key)
        flights[key] = Flight(asked: leaving.contains(key.root) ? [.quit] : [])
        Fault.moved(.contacts)
        return true
    }

    func steer(_ id: String, dataRoot: URL, _ halt: @escaping @Sendable (JobHalt) -> Void) {
        steer(Key(root: dataRoot.standardizedFileURL, id: id), halt)
    }

    private func steer(_ key: Key, _ halt: @escaping @Sendable (JobHalt) -> Void) {
        guard flights[key] != nil else { return }
        flights[key]?.halt = halt
        for asked in flights[key]?.asked ?? [] { halt(asked) }
    }

    func fly(_ id: String, dataRoot: URL, halt: (@Sendable (JobHalt) -> Void)?, _ body: @escaping @Sendable () async -> Void) {
        launch(Key(root: dataRoot.standardizedFileURL, id: id), halt: halt, body)
    }

    func watch(_ id: String, dataRoot: URL, replacing: (@Sendable () throws -> Void)?,
               _ body: @escaping @Sendable () async -> Void) async throws -> Bool {
        let key = Key(root: dataRoot.standardizedFileURL, id: id)
        guard changingWatch.insert(key).inserted else { return false }
        defer { changingWatch.remove(key) }
        if replacing != nil, let flight = flights[key] {
            ask(.quit, key)
            await flight.landed.park()
        }
        guard flights[key] == nil else { return false }
        try replacing?()
        launch(key, halt: nil, body)
        return true
    }

    func reopen(_ id: String, dataRoot: URL, _ open: @Sendable () throws -> AgentJob?,
                _ body: @escaping @Sendable (AgentJob) async -> Void) throws -> Reopening {
        let key = Key(root: dataRoot.standardizedFileURL, id: id)
        guard flights[key] == nil else { return .flying }
        guard let job = try open() else { return .refused }
        launch(key, halt: { _ in }) { await body(job) }
        return .flew
    }

    private func launch(_ key: Key, halt: (@Sendable (JobHalt) -> Void)?, _ body: @escaping @Sendable () async -> Void) {
        _ = board(key)
        let task = Task.detached(priority: .utility) {
            await body()
            await self.land(key)
        }
        steer(key, halt ?? { _ in task.cancel() })
    }

    func unattended(_ job: AgentJob, dataRoot: URL) -> Bool {
        let key = Key(root: dataRoot.standardizedFileURL, id: job.id)
        return job.state == .working && job.attempt?.sight == nil && flights[key] == nil && (landed.contains(key) || job.startedAt < AbandonedTurnReconciler.processEpoch)
    }

    func unboard(_ id: String, dataRoot: URL) { land(Key(root: dataRoot.standardizedFileURL, id: id)) }

    private func ask(_ halt: JobHalt, _ key: Key) {
        guard let flight = flights[key] else { return }
        flights[key]?.asked.append(halt)
        flight.halt?(halt)
    }

    func stop(_ id: String, dataRoot: URL, how: JobHalt, waiting: Bool = true) async -> Bool {
        let key = Key(root: dataRoot.standardizedFileURL, id: id)
        guard let flight = flights[key] else { return false }
        ask(how, key)
        guard waiting else { return true }
        flights[key]?.stopping += 1
        await flight.answered.park()
        if flights[key]?.landed === flight.landed { flights[key]?.stopping -= 1 }
        return true
    }

    func landing(_ id: String, dataRoot: URL) async {
        await flights[Key(root: dataRoot.standardizedFileURL, id: id)]?.landed.park()
    }

    func unconfirmed(_ id: String, dataRoot: URL) {
        let key = Key(root: dataRoot.standardizedFileURL, id: id)
        flights[key]?.answered.resume()
        flights[key]?.answered = ScopedWaiter()
    }

    func isStopping(_ id: String, dataRoot: URL) -> Bool {
        (flights[Key(root: dataRoot.standardizedFileURL, id: id)]?.stopping ?? 0) > 0
    }

    func isLeaving(_ dataRoot: URL) -> Bool { leaving.contains(dataRoot.standardizedFileURL) }

    func leave(_ dataRoot: URL) async {
        let root = dataRoot.standardizedFileURL
        leaving.insert(root)
        for key in flights.keys where key.root == root { ask(.quit, key) }
        while let flight = flights.first(where: { $0.key.root == root })?.value { await flight.landed.park() }
    }

    func observeCodex(_ id: String, source: CodexSessions.Source, pickupBy: Date?, refresh: @escaping @Sendable () -> Void) {
        let key = Key(root: source.root.standardizedFileURL, id: id)
        guard flights[key] != nil, !Task.isCancelled else { return }
        flights[key]?.observation = (source, refresh)
        flights[key]?.pickupBy = pickupBy
        if pickupBy != nil { ReplyRecovery.PickupChanged(root: source.root).post() }
    }

    func refreshCodex(_ id: String, source: CodexSessions.Source) -> Bool {
        guard let watch = flights[Key(root: source.root.standardizedFileURL, id: id)]?.observation,
              watch.source == source else { return false }
        watch.refresh()
        return true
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

    func listen(_ wait: UUID, to ids: [String], dataRoot: URL, landed: AsyncStream<Change>.Continuation) {
        let root = dataRoot.standardizedFileURL
        waits[wait] = (Set(ids.map { Key(root: root, id: $0) }), landed)
        landed.yield(.job)
    }

    func flying(_ wait: UUID) -> Set<String> {
        guard let held = waits[wait] else { return [] }
        return Set(held.keys.compactMap { flights[$0] == nil ? nil : $0.id })
    }

    func changed(_ id: String, dataRoot: URL, change: Change = .job) {
        let key = Key(root: dataRoot.standardizedFileURL, id: id)
        for held in waits.values where held.keys.contains(key) { held.landed.yield(change) }
    }

    func leave(_ wait: UUID) {
        waits.removeValue(forKey: wait)?.landed.finish()
    }

    private func land(_ key: Key) {
        guard let flight = flights.removeValue(forKey: key) else { return }
        landed.insert(key)
        Fault.moved(.contacts)
        flight.answered.resume()
        flight.landed.resume()
        changed(key.id, dataRoot: key.root)
    }
}
