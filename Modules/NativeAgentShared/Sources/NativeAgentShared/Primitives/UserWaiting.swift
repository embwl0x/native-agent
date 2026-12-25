import Synchronization
// Blueprint: | `UserWaiting.swift` | `UserWaiting`: the one owner of whether a user is waiting on a turn; `Serving` and `LongWork` name whom long work serves, and upkeep gives way until nobody waits or the user needs that same work |

public enum Serving: Sendable { case user, asked, upkeep }

public enum LongWork: Hashable, Sendable { case copies, phoneCleanup, memoryReading }

public final class UserWaiting: Sendable {
    public static let shared = UserWaiting()

    private struct State {
        var users: Set<String> = []
        var needed: [LongWork: Int] = [:]
        var held: [LongWork: ScopedWaiter] = [:]

        mutating func waiter(for work: LongWork) -> ScopedWaiter? {
            guard !users.isEmpty, needed[work] == nil else { return nil }
            if let waiter = held[work] { return waiter }
            let waiter = ScopedWaiter()
            held[work] = waiter
            return waiter
        }
    }

    private let state = Mutex(State())

    public init() {}

    public func begin(_ run: String, serving: Serving) {
        guard serving == .user else { return }
        state.withLock { _ = $0.users.insert(run) }
    }

    public func end(_ run: String) {
        let released = state.withLock { state -> [ScopedWaiter] in
            guard state.users.remove(run) != nil, state.users.isEmpty else { return [] }
            defer { state.held = [:] }
            return Array(state.held.values)
        }
        for waiter in released { waiter.resume() }
    }

    public func need(_ work: LongWork, serving: Serving) {
        guard serving != .upkeep else { return }
        state.withLock { state in
            state.needed[work, default: 0] += 1
            return state.held.removeValue(forKey: work)
        }?.resume()
    }

    public func needMet(_ work: LongWork, serving: Serving) {
        guard serving != .upkeep else { return }
        state.withLock { state in
            let left = (state.needed[work] ?? 0) - 1
            state.needed[work] = left > 0 ? left : nil
        }
    }

    public func giveWay(_ work: LongWork, serving: Serving) async throws {
        guard serving == .upkeep else { return }
        try Task.checkCancellation()
        while let waiter = state.withLock({ $0.waiter(for: work) }) {
            await waiter.park()
            try Task.checkCancellation()
        }
    }
}
