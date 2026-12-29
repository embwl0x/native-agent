import Synchronization
import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
import os
// Blueprint: | `TurnTraceBus.swift` | Bounded live/disk queues; durable terminals and scoped flush |

public actor TurnTraceBus {
    public static let shared = TurnTraceBus()
    package static let silent = TurnTraceBus()

    public static let defaultBufferCapacity = 512

    public struct Subscription: Sendable {
        public let id: UUID
        public let stream: AsyncStream<TurnTraceEvent>
        init(id: UUID, stream: AsyncStream<TurnTraceEvent>) {
            self.id = id
            self.stream = stream
        }
    }

    private var sinks: [UUID: (Set<String>?, AsyncStream<TurnTraceEvent>.Continuation)] = [:]

    private nonisolated let persistLane: TurnTracePersistLane
    private nonisolated let persistQueue = _FIFO<Queued>(capacity: 4096)
    private nonisolated let flushes = TurnFlushes()

    public init(persistLane: TurnTracePersistLane = TurnTracePersistLane()) {
        self.persistLane = persistLane
    }


    public func subscribe(
        capacity: Int = TurnTraceBus.defaultBufferCapacity, kinds: Set<String>? = nil
    ) -> Subscription {
        let id = UUID()
        let cap = max(1, capacity)
        let (stream, continuation) = AsyncStream<TurnTraceEvent>.makeStream(
            bufferingPolicy: .bufferingNewest(cap)
        )
        sinks[id] = (kinds, continuation)
        continuation.onTermination = { [weak self] _ in
            Task { [weak self] in await self?.removeSink(id) }
        }
        return Subscription(id: id, stream: stream)
    }

    public func unsubscribe(_ id: UUID) {
        removeSink(id)
    }

    private func removeSink(_ id: UUID) {
        sinks.removeValue(forKey: id)?.1.finish()
    }


    private nonisolated static let emissionPump = _FIFO<PendingEmission>(capacity: 4096)

    private struct PendingEmission: Sendable {
        let tracked: TrackedEvent
        let bus: TurnTraceBus
    }

    private struct TrackedEvent: Sendable {
        let event: TurnTraceEvent
        let ticket: UUID
    }

    private enum Queued: Sendable {
        case event(TrackedEvent)
        case detail(JoinedDetail)
    }

    private struct JoinedDetail: Sendable {
        let row: ExperienceStore.Detail
        let store: ExperienceStore
        let written: @Sendable (Result<Void, any Error>) -> Void
    }

    private final class TurnFlushes: Sendable {
        final class Marker: Sendable {
            let id = UUID()
            private struct State {
                var result: Result<Void, Error>?
                var continuation: CheckedContinuation<Void, Error>?
            }
            private let state = Mutex(State())

            func resolve(_ outcome: Result<Void, Error>) {
                let waiter = state.withLock { state -> CheckedContinuation<Void, Error>? in
                    guard state.result == nil else { return nil }
                    state.result = outcome
                    let waiter = state.continuation; state.continuation = nil
                    return waiter
                }
                waiter?.resume(with: outcome)
            }

            func wait() async throws {
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void, Error>) in
                        let ready = state.withLock { state -> Result<Void, Error>? in
                            if let result = state.result { return result }
                            state.continuation = waiter
                            return nil
                        }
                        if let ready { waiter.resume(with: ready) }
                    }
                } onCancel: { self.resolve(.failure(CancellationError())) }
            }
        }
        private struct Waiting {
            let marker: Marker
            var tickets: Set<UUID>
        }
        private struct State {
            var pending: [String: Set<UUID>] = [:]
            var failures: [String: Error] = [:]
            var waiting: [UUID: Waiting] = [:]
        }
        private let state = Mutex(State())

        func begin(_ turn: String) -> UUID {
            state.withLock { state in
                let ticket = UUID()
                state.pending[turn, default: []].insert(ticket)
                return ticket
            }
        }

        func end(_ tracked: TrackedEvent, error: Error? = nil) {
            let completed = state.withLock { state -> [(Marker, Result<Void, Error>)] in
                let turn = tracked.event.turnId, ticket = tracked.ticket
                if let error, state.failures[turn] == nil { state.failures[turn] = error }
                state.pending[turn]?.remove(ticket)
                if state.pending[turn]?.isEmpty == true { state.pending[turn] = nil }
                var completed: [(Marker, Result<Void, Error>)] = []
                for id in Array(state.waiting.keys) {
                    guard var entry = state.waiting[id], entry.tickets.remove(ticket) != nil else { continue }
                    if let error {
                        state.waiting[id] = nil
                        completed.append((entry.marker, .failure(error)))
                    } else if entry.tickets.isEmpty {
                        state.waiting[id] = nil
                        completed.append((entry.marker, .success(())))
                    } else { state.waiting[id] = entry }
                }
                return completed
            }
            for (marker, result) in completed { marker.resolve(result) }
        }

        func capture(_ turn: String) -> Marker {
            let marker = Marker()
            let ready = state.withLock { state -> Result<Void, Error>? in
                if let error = state.failures[turn] { return .failure(error) }
                let tickets = state.pending[turn] ?? []
                guard !tickets.isEmpty else { return .success(()) }
                state.waiting[marker.id] = Waiting(marker: marker, tickets: tickets)
                return nil
            }
            if let ready { marker.resolve(ready) }
            return marker
        }

        func remove(_ marker: Marker) { state.withLock { $0.waiting[marker.id] = nil } }
    }

    private final class _FIFO<Element: Sendable>: Sendable {
        private struct State {
            var queue: [Element] = []
            var head = 0
            var worker: Task<Void, Never>?
            var idleWaiters: [CheckedContinuation<Void, Never>] = []
        }
        private let state = Mutex(State())
        private let capacity: Int
        init(capacity: Int) { self.capacity = capacity }
        @discardableResult
        func enqueue(_ pending: Element, deliver: @escaping @Sendable (Element) async -> Void) -> Bool {
            enqueue(pending, drain: { [self] in
                while let next = self.next() { await deliver(next) }
            })
        }
        @discardableResult
        func enqueue(_ pending: Element, limit: Int, deliverBatch: @escaping @Sendable ([Element]) async -> Void) -> Bool {
            enqueue(pending, drain: { [self] in
                while let batch = self.nextBatch(limit) { await deliverBatch(batch) }
            })
        }

        private func enqueue(_ pending: Element, drain: @escaping @Sendable () async -> Void) -> Bool {
            state.withLock { state in
                guard state.queue.count - state.head < capacity else { return false }
                state.queue.append(pending)
                guard state.worker == nil else { return true }
                state.worker = Task.detached(priority: .utility) { await drain() }
                return true
            }
        }
        func nextBatch(_ limit: Int) -> [Element]? {
            guard let first = next() else { return nil }
            var batch = [first]
            while batch.count < limit, let more = takeIfQueued() { batch.append(more) }
            return batch
        }
        private func takeIfQueued() -> Element? {
            return state.withLock { state in
                guard state.head < state.queue.count else { return nil }
                let value = state.queue[state.head]
                state.head += 1
                return value
            }
        }
        func next() -> Element? {
            var waiters: [CheckedContinuation<Void, Never>] = []
            let next = state.withLock { state -> Element? in
                guard state.head < state.queue.count else {
                    state.queue.removeAll(keepingCapacity: true)
                    state.head = 0
                    state.worker = nil
                    waiters = state.idleWaiters
                    state.idleWaiters.removeAll()
                    return nil
                }
                let value = state.queue[state.head]
                state.head += 1
                if state.head >= 256, state.head * 2 >= state.queue.count {
                    state.queue.removeFirst(state.head)
                    state.head = 0
                }
                return value
            }
            for waiter in waiters { waiter.resume() }
            return next
        }
        func waitUntilIdle() async {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let idle = state.withLock { state in
                    guard state.worker != nil || state.head < state.queue.count else { return true }
                    state.idleWaiters.append(continuation)
                    return false
                }
                if idle { continuation.resume() }
            }
        }
    }

    public nonisolated func drainForProcessExit() async {
        await Self.emissionPump.waitUntilIdle()
        await persistQueue.waitUntilIdle()
    }

    public nonisolated func flush(turnId: String) async throws {
        try Task.checkCancellation()
        let marker = flushes.capture(turnId)
        defer { flushes.remove(marker) }
        try await marker.wait()
        try Task.checkCancellation()
    }

    public nonisolated static func fire(_ event: TurnTraceEvent, on bus: TurnTraceBus = .shared) {
        guard bus !== silent else { return }
        let tracked = TrackedEvent(event: event, ticket: bus.flushes.begin(event.turnId))
        if !emissionPump.enqueue(.init(tracked: tracked, bus: bus), deliver: { pending in
            await pending.bus.deliver(pending.tracked)
        }) {
            bus.flushes.end(tracked, error: ToolFailureError("Trace ingress was full; the turn's evidence is incomplete.", effects: .unknown))
        }
    }

    public nonisolated static func fireFromContext(
        kind: String,
        sessionId: String? = nil,
        surface: String? = nil,
        payload: JSONValue = .object([:]),
        turn: Turn?
    ) {
        guard let turnId = turn?.id ?? TurnTraceContext.turnId else { return }
        let event = TurnTraceEvent(
            turnId: turnId,
            kind: kind,
            sessionId: sessionId ?? turn?.session,
            surface: surface,
            destinationId: TurnTraceContext.destinationId,
            threadId: TurnTraceContext.threadId,
            payload: payload,
            turn: turn
        )
        fire(event, on: TurnTraceContext.bus ?? .shared)
    }

    public func deliver(_ event: TurnTraceEvent) {
        guard self !== Self.silent else { return }
        deliver(TrackedEvent(event: event, ticket: flushes.begin(event.turnId)))
    }

    private func deliver(_ tracked: TrackedEvent) {
        let event = tracked.event
        if event.turnId != "unknown" || event.diagnostic.isEmpty { deliverToSubscribers(event) }
        if !persist(.event(tracked)) {
            flushes.end(tracked, error: ToolFailureError("Trace persistence queue was full; the turn's evidence is incomplete.", effects: .unknown))
        }
    }

    package nonisolated func join(_ row: ExperienceStore.Detail, in dataRoot: URL,
                                  written: @escaping @Sendable (Result<Void, any Error>) -> Void) -> Bool {
        guard self !== Self.silent, row.row.count <= ExperienceStore.maxRowBytes else { return false }
        return persist(.detail(JoinedDetail(row: row, store: .at(dataRoot), written: written)))
    }

    private nonisolated func persist(_ queued: Queued) -> Bool {
        persistQueue.enqueue(queued, limit: 256, deliverBatch: { [persistLane, flushes] batch in
            var events: [TrackedEvent] = [], riding: [JoinedDetail] = [], apart: [JoinedDetail] = []
            let store = persistLane.store
            for next in batch {
                switch next {
                case .event(let tracked): events.append(tracked)
                case .detail(let joined): if joined.store === store { riding.append(joined) } else { apart.append(joined) }
                }
            }
            do {
                try await persistLane.appendBatch(events.map(\.event), with: riding.map(\.row))
                for next in events { flushes.end(next) }
                for next in riding { next.written(.success(())) }
            } catch {
                ModuleLog(category: "TurnTracePersistLane")("append of \(batch.count) rows failed: \(error)", level: .error)
                for next in events { flushes.end(next, error: error) }
                for next in riding { next.written(.failure(error)) }
            }
            for next in apart {
                do {
                    try await next.store.note([next.row])
                    next.written(.success(()))
                } catch { next.written(.failure(error)) }
            }
        })
    }

    public func deliverDurably(_ event: TurnTraceEvent) async throws {
        guard self !== Self.silent else { return }
        if try await persistLane.appendGuarded(event) { deliverToSubscribers(event) }
    }

    public func deliverOnce(_ event: TurnTraceEvent, transitionId: String) async throws {
        guard self !== Self.silent else { return }
        if try await persistLane.appendChecked(event, transitionId: transitionId, durable: true) {
            deliverToSubscribers(event)
        }
    }

    func deliverToSubscribers(_ event: TurnTraceEvent) {
        for (kinds, continuation) in sinks.values where kinds?.contains(event.kind) != false {
            if case .terminated = continuation.yield(event) { continuation.finish() }
        }
    }
}
