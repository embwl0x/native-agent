import MindCore
import Foundation
import NativeAgentCore
import SenseCore
import PersistenceCore
import ProviderRouting
// Blueprint: | `TurnAdmission.swift` | Order per-session turns and release or hand off their waiting arrivals |

/// Serialize turns per session so replies cannot interleave; durable enqueue and completion deduplication retain their own owners.
public actor TurnAdmission {
    public static let shared = TurnAdmission()

    public struct Steered: Sendable, Equatable {
        public let sessionID: String
        public let turnID: String
        public let runID: String
        public let requestID: String?
    }

    public enum Admitted<Value> {
        case ran(Value)
        /// The reading turn's reply answers it, so the door that sent it delivers nothing.
        case steered(Steered)
    }

    public init() {}

    private struct Waiter {
        let id: UUID
        let runID: String?
        let done: ScopedWaiter
    }
    private var active: [String: UUID] = [:]
    private var waiting: [String: [Waiter]] = [:]
    private var capacityWaiters: [UUID: ScopedWaiter] = [:]
    /// Admit restored runs in their recorded order before any newer session work.
    private var backlog: [String: [String]] = [:]
    /// Hold new named-session turns until launch recovery inventories accepted backlog, so new work cannot pass earlier input.
    private var restoring = true
    private var restorationFailure: String?
    private var sessionRestorationFailures: [String: String] = [:]
    private var heldWhileRestoring: [UUID: ScopedWaiter] = [:]
    private var executingRoots: [UUID: String] = [:]
    private var residentTransitions: Set<String> = []
    private var heldForResidentTransition: [String: [UUID: ScopedWaiter]] = [:]
    private var pendingResidentRefreshes: [String: (URL, @MainActor @Sendable () async -> Void)] = [:]
    private var inFlightObserver: NotificationCenter.ObservationToken?

    /// Publication and reload are one transition, excluded from every door's
    /// executing turn. Stop registrations also cover turns still entering admission.
    /// A busy root retains the latest request until the real owners release it.
    public func refreshResidentWhenIdle(
        dataRoot: URL, operation: @escaping @MainActor @Sendable () async -> Void
    ) async {
        if inFlightObserver == nil {
            inFlightObserver = NotificationCenter.default.addObserver(of: nil,
                for: ChatCancelFlag.InFlightDidChange.self) { [weak self] _ in
                await self?.drainResidentRefreshes()
            }
        }
        pendingResidentRefreshes[ChatTurnSteering.rootKey(dataRoot)] = (dataRoot, operation)
        await drainResidentRefreshes()
    }

    private func drainResidentRefreshes() async {
        for root in pendingResidentRefreshes.keys.sorted() {
            while !residentTransitions.contains(root),
                  !executingRoots.values.contains(root),
                  let (dataRoot, operation) = pendingResidentRefreshes[root],
                  ChatCancelFlag.inFlightTurns(dataRoot: dataRoot).isEmpty {
                // Close admission synchronously after checking idle so no turn can enter between them.
                residentTransitions.insert(root)
                pendingResidentRefreshes.removeValue(forKey: root)
                await operation()
                residentTransitions.remove(root)
                let held = heldForResidentTransition.removeValue(forKey: root) ?? [:]
                for waiter in held.values { waiter.resume() }
            }
        }
    }

    private func enterRoot(_ root: String, id: UUID) async throws {
        while residentTransitions.contains(root) {
            let waiter = ScopedWaiter()
            heldForResidentTransition[root, default: [:]][id] = waiter
            await waiter.park()
            heldForResidentTransition[root]?[id] = nil
            try Task.checkCancellation()
        }
        try Task.checkCancellation()
        executingRoots[id] = root
    }

    private func leaveRoot(id: UUID) async {
        executingRoots.removeValue(forKey: id)
        await drainResidentRefreshes()
    }

    public struct Full: LocalizedError {
        public var errorDescription: String? { "This chat has too many waiting turns. No new turn was started." }
    }
    public struct RestorationUnavailable: LocalizedError {
        public let detail: String
        public var errorDescription: String? { detail }
    }

    /// New chats need only root admission; durable arrivals wait for capacity while unsaved full-queue requests refuse.
    public func run<T>(dataRoot: URL, sessionID: String?, arrival: TurnArrival, runID: String? = nil, waitForCapacity: Bool = false,
                       isolation: isolated (any Actor)? = #isolation,
                       turn: Turn, operation: (Turn) async throws -> T) async throws -> Admitted<T> {
        // An arrival in any conversation but the agent's own stream is something owed: attention wakes for it.
        if sessionID != Attention.stream { Attention.arrived() }
        var turn = turn
        turn.providerRecovery = ProviderRecovery()
        if arrival.row == .hidden {
            turn.rows.hiddenInput = TurnCheckpoint.HiddenInput(
                origin: try turn.origin.map { try JSONValue.fromEncodable($0) }, attachments: arrival.attachments,
                completion: try turn.rows.codexCompletion.map { try JSONValue.fromEncodable($0) },
                queryUserMessage: turn.queryUserMessage, threadKind: turn.rows.threadKind, ownedSessionID: turn.rows.ownedSessionID,
                questionRunID: turn.rows.questionRunID, verifiedSessionID: turn.verifiedSessionID)
        } else { turn.rows.hiddenInput = nil }
        switch try await admit(dataRoot: dataRoot, sessionID: sessionID, runID: runID, waitForCapacity: waitForCapacity, arrival: arrival, turn: turn) {
        case .steered(let reading): return .steered(reading)
        case .held(let place): return .ran(try await execute(consume place, operation: operation))
        }
    }

    /// Work that never joins another turn (a regenerate, a restored run, the agent's wake, a helper's loop) waits only for its own place.
    public func runAlone<T>(dataRoot: URL, sessionID: String?, runID: String? = nil,
                            isolation: isolated (any Actor)? = #isolation,
                            turn: Turn, operation: (Turn) async throws -> T) async throws -> T {
        switch try await admit(dataRoot: dataRoot, sessionID: sessionID, runID: runID, waitForCapacity: false, arrival: nil, turn: turn) {
        case .held(let place): return try await execute(consume place, operation: operation)
        case .steered: preconditionFailure("A turn without an arrival cannot offer one to steering")
        }
    }

    private struct HeldPlace: ~Copyable, Sendable {
        let id: UUID
        let dataRoot: URL
        let sessionID: String?
        let turn: Turn
    }
    private enum Admission: ~Copyable, Sendable {
        case held(HeldPlace), steered(Steered)
    }

    private func admit(dataRoot: URL, sessionID: String?, runID: String?, waitForCapacity: Bool,
                       arrival: TurnArrival?, turn: Turn) async throws -> Admission {
        let id = UUID()
        let place = HeldPlace(id: id, dataRoot: dataRoot, sessionID: sessionID, turn: turn)
        guard let sessionID else { return .held(consume place) }
        let stop = ChatCancelFlag.registeredStop(dataRoot: dataRoot, sessionId: sessionID, runId: turn.run)
        defer { if let runID { withdraw(sessionID: sessionID, runID: runID) } }
        do {
            if ChatCancelFlag.isRaised(stop) { throw CancellationError() }
            if let reading = try await SwiftNativeTurnEngine.untilStopped(stop, {
                try await self.acquire(sessionID, id: id, runID: runID, waitForCapacity: waitForCapacity,
                                       arrival: arrival, turn: turn, dataRoot: dataRoot)
            }) { return .steered(reading) }
            return .held(consume place)
        } catch {
            if case ChatTurnSteering.Withdrawal.withdrawn = error { throw CancellationError() }
            if arrival != nil, let runID, error is CancellationError {
                let restored = restoring || backlog[sessionID]?.contains(runID) == true
                let verdict = await ChatTurnSteering.shared.withdraw(sessionId: sessionID, run: runID, restored: restored, reader: active[sessionID])
                if case .taken(let receipt) = verdict { return .steered(receipt) }
            }
            throw error
        }
    }

    private func execute<T>(_ place: consuming HeldPlace, isolation: isolated (any Actor)? = #isolation,
                            operation: (Turn) async throws -> T) async throws -> T {
        let (id, sessionID, dataRoot, turn) = (place.id, place.sessionID, place.dataRoot, place.turn)
        let root = ChatTurnSteering.rootKey(dataRoot)
        let stop = sessionID.flatMap { ChatCancelFlag.registeredStop(dataRoot: dataRoot, sessionId: $0, runId: turn.run) }
        return try await withSettledScope(consume place, isolation: isolation, work: { held in
            if ChatCancelFlag.isRaised(stop) { throw CancellationError() }
            try await SwiftNativeTurnEngine.untilStopped(stop) { try await self.enterRoot(root, id: id) }
            try Task.checkCancellation()
            if ChatCancelFlag.isRaised(stop) { throw CancellationError() }
            return try await operation(sessionID == nil ? held.turn : held.turn.with(\.admissionToken, id))
        }, disposition: { _ in () }, release: { [self] (held: consuming HeldPlace, _: Void) in
            if let sessionID = held.sessionID {
                await ChatTurnSteering.shared.closeTurn(sessionId: sessionID, token: held.id)
                await release(sessionID, id: held.id)
            }
            await leaveRoot(id: held.id)
        }, observed: { _ in }).value
    }

    /// Restore queued and interrupted runs oldest first before admitting new work.
    public func restore(sessionID: String, runs: [String]) {
        sessionRestorationFailures[sessionID] = nil
        let known = backlog[sessionID] ?? []
        let added = known + runs.filter { !known.contains($0) }
        backlog[sessionID] = added.isEmpty ? nil : added
    }

    public func restorationComplete() {
        restoring = false
        restorationFailure = nil
        let held = heldWhileRestoring.values
        heldWhileRestoring.removeAll()
        for continuation in held { continuation.resume() }
    }

    /// Failure is an explicit refusal, never an endless restoration wait.
    /// A conversation read failure affects only that conversation; a failed
    /// task-store read prevents proving any contact backlog complete.
    public func restorationFailed(_ detail: String, sessionID: String? = nil) {
        if let sessionID { sessionRestorationFailures[sessionID] = detail }
        else { restorationFailure = detail }
        let held = heldWhileRestoring.values
        heldWhileRestoring.removeAll()
        for continuation in held { continuation.resume() }
    }

    public func withdraw(sessionID: String, runID: String) {
        guard var runs = backlog[sessionID], let index = runs.firstIndex(of: runID) else { return }
        runs.remove(at: index)
        backlog[sessionID] = runs.isEmpty ? nil : runs
        admitNext(sessionID)
    }

    private func admissible(_ key: String, runID: String?) -> Bool {
        guard let head = backlog[key]?.first else { return true }
        return head == runID
    }

    private func admitted(_ key: String, runID: String?) {
        guard let runID, backlog[key]?.first == runID else { return }
        backlog[key]?.removeFirst()
        if backlog[key]?.isEmpty == true { backlog.removeValue(forKey: key) }
    }

    private func acquire(_ key: String, id: UUID, runID: String?, waitForCapacity: Bool,
                         arrival: TurnArrival?, turn: Turn, dataRoot: URL) async throws -> Steered? {
        try Task.checkCancellation()
        if let detail = sessionRestorationFailures[key] { throw RestorationUnavailable(detail: detail) }
        while restoring, !(runID.map { backlog[key]?.contains($0) == true } ?? false) {
            if let detail = restorationFailure { throw RestorationUnavailable(detail: detail) }
            if let detail = sessionRestorationFailures[key] { throw RestorationUnavailable(detail: detail) }
            let done = ScopedWaiter()
            heldWhileRestoring[id] = done
            await done.park()
            heldWhileRestoring.removeValue(forKey: id)
            try Task.checkCancellation()
        }
        if let detail = sessionRestorationFailures[key] { throw RestorationUnavailable(detail: detail) }
        try Task.checkCancellation()
        // A restored run keeps its recorded place; only a live arrival rides the agent's open turn.
        let rides = runID.map { backlog[key]?.contains($0) != true } ?? true
        while true {
            if arrival != nil, let runID, let steered = ChatTurnSteering.shared.takeAnswer(sessionId: key, run: runID) {
                return steered
            }
            if active[key] == nil, admissible(key, runID: runID) { break }
            let hasCapacity = (waiting[key]?.count ?? 0) < 8 && waiting.values.reduce(0, { $0 + $1.count }) < 32
            guard hasCapacity || waitForCapacity else { throw Full() }
            // Registration and the capacity check share this actor. A release
            // cannot slip between them; cancellation also wakes the subscriber.
            let done = ScopedWaiter()
            if hasCapacity {
                waiting[key, default: []].append(Waiter(id: id, runID: runID, done: done))
                let steering = ChatTurnSteering.shared
                let reading = rides ? arrival : nil
                if reading != nil { steering.beginPreparation(done, in: key) }
                let verdict: ChatTurnSteering.Withdrawal = await withTaskGroup(of: Void.self) { group in
                    if let reading {
                        group.addTask { await steering.prepare(reading, turn: turn, dataRoot: dataRoot, waiter: done, in: key) }
                    }
                    await done.park()
                    group.cancelAll()
                    guard arrival != nil else { return .withdrawn }
                    return await steering.withdraw(sessionId: key, run: turn.run, waiter: done, restored: !rides && Task.isCancelled, reader: active[key])
                }
                if case .taken(let steered) = verdict {
                    if active[key] == id { release(key, id: id) } else { leaveLine(key, id: id) }
                    return steered
                }
                // A handoff owns the slot even if Stop raced it; run's
                // cancellation check then releases that admitted slot.
                if active[key] == id { return nil }
                leaveLine(key, id: id)
                throw ChatTurnSteering.Withdrawal.withdrawn
            }
            capacityWaiters[id] = done
            await done.park()
            capacityWaiters.removeValue(forKey: id)
            try Task.checkCancellation()
        }
        active[key] = id
        admitted(key, runID: runID)
        return nil
    }

    private func leaveLine(_ key: String, id: UUID) {
        guard let index = waiting[key]?.firstIndex(where: { $0.id == id }) else { return }
        waiting[key]?.remove(at: index)
        if waiting[key]?.isEmpty == true { waiting[key] = nil }
        signalCapacity()
    }

    private func release(_ key: String, id: UUID) {
        guard active[key] == id else { return }
        defer { signalCapacity() }
        active.removeValue(forKey: key)
        admitNext(key)
    }

    /// Wait for a restored head to arrive before admitting later work; otherwise choose the oldest idle-session waiter.
    private func admitNext(_ key: String) {
        guard active[key] == nil, var queue = waiting[key], !queue.isEmpty else { return }
        let index: Int
        if let head = backlog[key]?.first {
            guard let found = queue.firstIndex(where: { $0.runID == head }) else { return }
            index = found
        } else { index = 0 }
        let next = queue.remove(at: index)
        ChatTurnSteering.shared.leavePreparation(next.done, in: key)
        waiting[key] = queue.isEmpty ? nil : queue
        active[key] = next.id
        admitted(key, runID: next.runID)
        next.done.resume()
    }

    private func signalCapacity() {
        let subscribers = capacityWaiters.values
        capacityWaiters.removeAll()
        for continuation in subscribers { continuation.resume() }
    }
}

extension TurnAdmission.Admitted: Sendable where Value: Sendable {}
