import MacNerves
import NativeAgentCore
import Synchronization
// Blueprint: | `DesktopLane.swift` | Desktop ticket ownership, user priority and safe keyboard handover. |

package final class DesktopLane: Sendable {
    static let shared = DesktopLane()

    static func askedByUser(_ turn: Turn) -> Bool { turn.askedByUser }
    static var personHere: Bool { MacPersonInput.presence()?.here != false }

    enum Admission {
        case admitted(Ticket)
        case busy
        case superseded
        case cancelled
    }

    package final class Ticket: Sendable {
        let person: Bool
        fileprivate enum Yield { case released, typing(ScopedWaiter), cancelled }
        private struct State {
            var keys = false
            var typed = false
            var yieldAsked = false
            var yielded = false
            var released = false
            var cancel: (@Sendable () -> Void)?
            var waiters: [ScopedWaiter] = []
        }
        private let state = Mutex(State())
        init(person: Bool) { self.person = person }

        func beginKeys() throws {
            let yielded = state.withLock { state -> Bool in
                if !state.yielded { state.keys = true; state.typed = true }
                return state.yielded
            }
            if yielded { throw CancellationError() }
        }
        func endKeys() {
            let (cancel, waiters) = state.withLock { state -> ((@Sendable () -> Void)?, [ScopedWaiter]) in
                state.keys = false
                guard state.yieldAsked else { return (nil, []) }
                let waiting = state.waiters
                state.waiters = []
                guard !state.yielded else { return (nil, waiting) }
                state.yielded = true
                return (state.cancel, waiting)
            }
            cancel?()
            for waiter in waiters { waiter.resume() }
        }
        var yieldedUntyped: Bool { state.withLock { $0.yielded && !$0.typed } }

        fileprivate func started(_ cancel: @escaping @Sendable () -> Void) {
            let late = state.withLock { state -> Bool in
                state.cancel = cancel
                return state.yielded
            }
            if late { cancel() }
        }
        fileprivate func yieldToPerson() -> Yield {
            let (yield, cancel) = state.withLock { state -> (Yield, (@Sendable () -> Void)?) in
                guard !state.released else { return (.released, nil) }
                state.yieldAsked = true
                if state.keys {
                    let waiter = ScopedWaiter()
                    state.waiters.append(waiter)
                    return (.typing(waiter), nil)
                }
                guard !state.yielded else { return (.cancelled, nil) }
                state.yielded = true
                return (.cancelled, state.cancel)
            }
            cancel?()
            return yield
        }
        fileprivate func release() {
            let waiters = state.withLock { state -> [ScopedWaiter] in
                state.released = true
                let waiting = state.waiters
                state.waiters = []
                return waiting
            }
            for waiter in waiters { waiter.resume() }
        }
    }

    private struct Lane {
        var holder: Ticket?
        var newest = 0
    }
    private let lane = Mutex(Lane())

    func admit(person: Bool) async -> Admission {
        let order = person ? lane.withLock { state -> Int in state.newest += 1; return state.newest } : 0
        while !Task.isCancelled {
            enum Next { case taken(Ticket), busy, superseded, yield(Ticket) }
            let next = lane.withLock { state -> Next in
                if person, state.newest != order { return .superseded }
                guard let held = state.holder else {
                    let ticket = Ticket(person: person)
                    state.holder = ticket
                    return .taken(ticket)
                }
                return person ? .yield(held) : .busy
            }
            switch next {
            case .taken(let ticket): return .admitted(ticket)
            case .busy: return .busy
            case .superseded: return .superseded
            case .yield(let held):
                switch held.yieldToPerson() {
                case .released: continue
                case .typing(let keysEnded): await keysEnded.park()
                case .cancelled:
                    let taken = lane.withLock { state -> Ticket? in
                        guard state.newest == order, state.holder === held else { return nil }
                        let ticket = Ticket(person: person)
                        state.holder = ticket
                        return ticket
                    }
                    if let taken { return .admitted(taken) }
                }
            }
        }
        return .cancelled
    }

    func operate<T: Sendable>(_ ticket: Ticket, _ body: @escaping @Sendable () async -> T) async -> T {
        let work = Task { await body() }
        ticket.started { work.cancel() }
        let value = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        lane.withLock { state in if state.holder === ticket { state.holder = nil } }
        ticket.release()
        return value
    }
}
