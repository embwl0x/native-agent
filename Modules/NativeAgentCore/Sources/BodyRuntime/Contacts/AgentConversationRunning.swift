import Foundation
import Synchronization
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AgentConversationRunning.swift` | Process-local contact sends, reply watches and settlement handoff. |

final class AgentConversationRunning: Sendable {
    static let shared = AgentConversationRunning()
    private struct SendKey: Hashable {
        let row: String
        let operation: String
    }
    private struct Send {
        var stop: @Sendable () -> Void
        var stopped = false
        var waiters: [CheckedContinuation<Bool, Never>] = []
    }
    private struct Sender {
        var task: Task<Void, Never>?
    }
    private struct State {
        var sends: [SendKey: Send] = [:]
        var conclusions: [String: Task<Void, Never>] = [:]
        var senders: [String: Sender] = [:]
        var routeWatches: Set<String> = []
        var watches: [String: Int] = [:]
        var generation = 0
        var changeWaiter = ScopedWaiter()
    }
    private let state = Mutex(State())

    private init() {}

    func begin(row: String, operation: String, stop: @escaping @Sendable () -> Void) {
        let key = SendKey(row: row, operation: operation)
        let stopped = state.withLock { state in
            state.sends[key, default: Send(stop: stop)].stop = stop
            return state.sends[key]?.stopped == true
        }
        Fault.moved(.contacts)
        if stopped { stop() }
    }

    func end(row: String, operation: String) {
        let waiters = state.withLock { state in
            state.sends.removeValue(forKey: SendKey(row: row, operation: operation))?.waiters ?? []
        }
        waiters.forEach { $0.resume(returning: true) }
        Fault.moved(.contacts)
        changed()
    }

    func conclude(row: String, operation: String, work: @escaping @Sendable () async -> Void) {
        let key = row + ":" + operation
        state.withLock { state in
            guard state.conclusions[key] == nil else { return }
            state.conclusions[key] = Task {
                defer { self.state.withLock { _ = $0.conclusions.removeValue(forKey: key) } }
                await work()
            }
        }
    }

    func live(row: String, operation: String) -> Bool {
        state.withLock { $0.sends[SendKey(row: row, operation: operation)] != nil }
    }

    func stop(row: String, operation: String) async -> Bool {
        await withCheckedContinuation { cancel(row: row, operation: operation, waiter: $0) }
    }

    func stopped(row: String, operation: String) -> Bool {
        state.withLock { $0.sends[SendKey(row: row, operation: operation)]?.stopped == true }
    }

    func cancel(row: String, operation: String, waiter: CheckedContinuation<Bool, Never>? = nil) {
        let key = SendKey(row: row, operation: operation)
        let stop = state.withLock { state -> (@Sendable () -> Void)? in
            guard state.sends[key] != nil else { return nil }
            state.sends[key]?.stopped = true
            if let waiter { state.sends[key]?.waiters.append(waiter) }
            return state.sends[key]?.stop
        }
        if let stop { stop() } else { waiter?.resume(returning: false) }
    }

    func beginWatch(_ key: String) {
        state.withLock { _ = $0.routeWatches.insert(key) }
        Fault.moved(.contacts)
    }
    func endWatch(_ key: String) {
        state.withLock { _ = $0.routeWatches.remove(key) }
        Fault.moved(.contacts)
        changed()
    }
    func routeWatching(row: String, operation: String) -> Bool {
        state.withLock { $0.routeWatches.contains(row + ":" + operation) }
    }

    func adopt(_ item: String) -> Bool {
        let adopted = state.withLock { state in
            guard state.senders[item] == nil else { return false }
            state.senders[item] = Sender()
            return true
        }
        if adopted { Fault.moved(.contacts) }
        return adopted
    }
    func launch(_ item: String, work: @escaping @Sendable () async -> Void) {
        state.withLock { state in
            guard state.senders[item] != nil, state.senders[item]?.task == nil else { return }
            state.senders[item]?.task = Task { await work() }
        }
    }
    func release(_ item: String) {
        guard state.withLock({ $0.senders.removeValue(forKey: item) != nil }) else { return }
        Fault.moved(.contacts)
    }
    func waiting(_ item: String) -> Bool { state.withLock { $0.senders[item] != nil } }

    func watch(_ row: String) { state.withLock { $0.watches[row, default: 0] += 1 } }
    func unwatch(_ row: String) {
        state.withLock { state in
            guard let count = state.watches[row] else { return }
            state.watches[row] = count > 1 ? count - 1 : nil
        }
        changed()
    }
    func watched(_ row: String) -> Bool { state.withLock { $0.watches[row] != nil } }


    var seen: Int { state.withLock { $0.generation } }

    func changed() {
        let woken = state.withLock { state in
            state.generation &+= 1
            defer { state.changeWaiter = ScopedWaiter() }
            return state.changeWaiter
        }
        woken.resume()
    }

    func change(after seen: Int, until deadline: Date? = nil) async {
        guard let waiter = state.withLock({ $0.generation == seen ? $0.changeWaiter : nil }) else { return }
        guard let deadline else { await waiter.park(); return }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await waiter.park() }
            group.addTask {
                do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
                catch { return }
            }
            await group.next()
            group.cancelAll()
        }
    }
}
