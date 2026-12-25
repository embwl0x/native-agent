import NativeAgentCore
import NativeAgentShared
import Synchronization
// Blueprint: | `Standing.swift` | `Standing`: one value per key, held between uses and brought up to now by whoever needs it. One bringing runs at a time and an arrival joins it: a waiter who is stopped leaves at once, the work runs on for the others and its failure is told to them all. Values are weighed as they are now, so what a value takes on later counts; the least recently used go first when the held weight is over its bound, and a value over it alone is not kept; asked for memory, everything not being brought or in hand goes at once (`rest`) |

final class Standing<Value: Sendable>: Sendable {
    private typealias Bringing = Task<Value?, any Error>

    private struct Held {
        var value: Value?
        var bringing: Bringing?
        var revision: UInt64
        var used: UInt64
    }

    private struct State {
        var held: [String: Held] = [:]
        var count: UInt64 = 0

        mutating func tick() -> UInt64 {
            count += 1
            return count
        }
    }

    private let state = Mutex(State())
    private let maximumWeight: Int
    private let weight: @Sendable (Value) -> Int

    init(maximumWeight: Int, weight: @escaping @Sendable (Value) -> Int) {
        self.maximumWeight = maximumWeight
        self.weight = weight
    }

    func held(_ key: String) -> Value? {
        state.withLock { $0.held[key]?.value }
    }

    func letGo(_ key: String) {
        let released = state.withLock { $0.held.removeValue(forKey: key) }
        withExtendedLifetime(released) {}
    }

    func rest(sparing inHand: (_ key: String) -> Bool) -> Int {
        let released = state.withLock { state -> [Held] in
            state.held.filter { $0.value.bringing == nil && !inHand($0.key) }.keys.compactMap { state.held.removeValue(forKey: $0) }
        }
        return released.reduce(0) { $0 + ($1.value.map(weight) ?? 0) }
    }

    func weigh() {
        let released = state.withLock { lighten(&$0) }
        withExtendedLifetime(released) {}
    }

    func now(_ key: String, keeping: Bool = true, isNow: (Value) -> Bool,
             next: @escaping @Sendable (_ held: Value?, _ keeping: Bool) throws -> Value?) async throws -> (value: Value?, brought: Bool) {
        while true {
            let seen = self.seen(key)
            if let value = seen?.value, isNow(value) { return (value, false) }
            guard seen != nil || keeping else { return (try await Self.wait(for: Bringing { try next(nil, false) }), true) }
            let step = state.withLock { state -> (bringing: Bringing, own: Bool)? in
                guard state.held[key]?.revision == seen?.revision else { return nil }
                if let bringing = seen?.bringing { return (bringing, false) }
                let revision = state.tick(), held = seen?.value
                let bringing = Bringing { [self] in try bring(key, revision, from: held, next: next) }
                state.held[key] = Held(value: held, bringing: bringing, revision: revision, used: revision)
                return (bringing, true)
            }
            guard let step else { continue }
            let value = try await Self.wait(for: step.bringing)
            if step.own { return (value, true) }
            if let value, isNow(value) { return (value, false) }
        }
    }

    func nowInPlace(_ key: String, isNow: (Value) -> Bool, next: (_ held: Value?, _ keeping: Bool) throws -> Value?) throws -> Value? {
        let seen = self.seen(key)
        if let value = seen?.value, isNow(value) { return value }
        let revision = state.withLock { state -> UInt64? in
            guard state.held[key]?.revision == seen?.revision, seen?.bringing == nil else { return nil }
            let revision = state.tick()
            state.held[key] = Held(value: seen?.value, revision: revision, used: revision)
            return revision
        }
        guard let revision else { return try next(seen?.value, false) }
        return try bring(key, revision, from: seen?.value, next: next)
    }

    private func seen(_ key: String) -> Held? {
        state.withLock { state in
            let used = state.tick()
            state.held[key]?.used = used
            return state.held[key]
        }
    }

    private static func wait(for bringing: Bringing) async throws -> Value? {
        let done = ScopedWaiter()
        Task {
            _ = await bringing.result
            done.resume()
        }
        await done.park()
        try Task.checkCancellation()
        return try await bringing.value
    }

    private func bring(_ key: String, _ revision: UInt64, from held: Value?,
                       next: (_ held: Value?, _ keeping: Bool) throws -> Value?) throws -> Value? {
        do {
            let value = try next(held, true)
            settle(key, revision, on: value)
            return value
        } catch {
            settle(key, revision, on: held)
            throw error
        }
    }

    private func settle(_ key: String, _ revision: UInt64, on value: Value?) {
        let released = state.withLock { state -> [Held] in
            guard var own = state.held[key], own.revision == revision else { return [] }
            guard let value, weight(value) <= maximumWeight else { return [state.held.removeValue(forKey: key)].compactMap { $0 } }
            let before = own
            own.value = value
            own.bringing = nil
            own.revision = state.tick()
            state.held[key] = own
            return [before] + lighten(&state, sparing: key)
        }
        withExtendedLifetime(released) {}
    }

    private func lighten(_ state: inout State, sparing key: String? = nil) -> [Held] {
        func weight(_ held: Held) -> Int { held.value.map(self.weight) ?? 0 }
        var released: [Held] = [], total = state.held.values.reduce(0) { $0 + weight($1) }
        guard total > maximumWeight else { return released }
        for entry in state.held.sorted(by: { $0.value.used < $1.value.used })
        where total > maximumWeight && entry.key != key && entry.value.bringing == nil {
            total -= weight(entry.value)
            released.append(entry.value)
            state.held[entry.key] = nil
        }
        return released
    }
}
