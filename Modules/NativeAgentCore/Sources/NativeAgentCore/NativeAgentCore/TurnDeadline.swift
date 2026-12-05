import Foundation
import Synchronization
import NativeAgentShared
// Blueprint: | `TurnDeadline.swift` | Watch call silence, renewal and settlement |

public struct CallMark: Sendable {
    public let name: String
    public let notice: (@Sendable (String) async -> Void)?
    public init(name: String, notice: (@Sendable (String) async -> Void)?) { self.name = name; self.notice = notice }
}

public enum CallSilence: Sendable { case keepWaiting, end(any Error) }

public final class TurnDeadline: Sendable {
    public enum Clock: Sendable, Equatable { case activeWork, wallClock }
    private struct State {
        var remaining: Duration
        var started: ContinuousClock.Instant?
        var sleeper: Task<Void, Never>?
        var expiry: (@Sendable () -> Void)?
        var waits: Set<UUID> = []
        var children: [ObjectIdentifier: TurnDeadline] = [:]
        var watches = false
        var lives: [UUID: CallLife] = [:]
        var lastLife = ContinuousClock.now
    }
    private let state: Mutex<State>

    private let full: Duration
    let clock: Clock
    /// A call's watch, linked to the call watch it runs inside and the ones running inside it: one tree per outermost call.
    fileprivate let mark: CallMark?
    var isCall: Bool { mark != nil }
    private let parent: TurnDeadline?

    private init(seconds: TimeInterval, clock: Clock, mark: CallMark?, parent: TurnDeadline?) {
        state = Mutex(State(remaining: .seconds(seconds))); full = .seconds(seconds); self.clock = clock; self.mark = mark; self.parent = parent
    }

    public var name: String? { mark?.name }

    public func tree() -> [TurnDeadline] {
        var root = self
        while let up = root.parent { root = up }
        return root.below()
    }

    private func below() -> [TurnDeadline] {
        var found: [TurnDeadline] = []
        var next = [self]
        while let node = next.popLast() {
            found.append(node)
            next.append(contentsOf: node.state.withLock { Array($0.children.values) })
        }
        return found
    }

    /// Life anywhere in a call's tree (a turn under it producing output, a call in it completing, an owner's sign of life) is life of the
    /// whole call.
    public func moved() { for deadline in tree() { deadline.renew() } }

    /// A call running inside this one holds this watch until it returns; only the innermost running call listens for silence.
    public nonisolated(nonsending) func holding<T>(_ work: () async throws -> T) async rethrows -> T {
        let token = pause()
        defer { resume(token) }
        return try await work()
    }

    public nonisolated(nonsending) func watching<T>(_ life: CallLife, _ work: () async throws -> T) async rethrows -> T {
        let id = attach(life)
        defer { detach(id) }
        return try await work()
    }

    public func attach(_ life: CallLife) -> UUID {
        let id = UUID()
        state.withLock { $0.lives[id] = life }
        return id
    }

    public func detach(_ id: UUID) { _ = state.withLock { $0.lives.removeValue(forKey: id) } }

    public func livesBelow() -> [CallLife] { below().flatMap { node in node.state.withLock { Array($0.lives.values) } } }

    public var quietFor: TimeInterval {
        let quiet = state.withLock { $0.lastLife.duration(to: .now) }.components
        return Double(quiet.seconds) + Double(quiet.attoseconds) * 1e-18
    }

    /// Show on the turn, through the nearest call that has a place to show it, that this call is waiting on something nothing can answer for.
    public func notice(_ text: String) async {
        var at: TurnDeadline? = self
        while let node = at {
            if let show = node.mark?.notice { await show(text); return }
            at = node.parent
        }
    }

    func renew() {
        guard clock == .activeWork else { return }
        state.withLock { state in
            state.lastLife = .now
            guard state.expiry != nil else { return }
            // A stream renews on every word; a window renewed within the last second is already whole.
            if state.remaining == full, let started = state.started, started.duration(to: .now) < .seconds(1) { return }
            state.remaining = full
            state.sleeper?.cancel()
            state.sleeper = nil
            state.started = nil
            arm(&state)
        }
    }

    fileprivate func rewind() {
        state.withLock { state in
            guard state.expiry != nil else { return }
            state.remaining = full
            state.sleeper?.cancel()
            state.sleeper = nil
            state.started = nil
            arm(&state)
        }
    }

    func pause() -> UUID? {
        guard clock == .activeWork else { return nil }
        return state.withLock { state in
            let token = UUID()
            state.waits.insert(token)
            if let started = state.started { state.remaining -= started.duration(to: .now) }
            state.started = nil
            state.sleeper?.cancel()
            state.sleeper = nil
            return token
        }
    }

    func resume(_ token: UUID?) {
        guard let token else { return }
        state.withLock { state in state.waits.remove(token); arm(&state) }
    }

    private func arm(_ state: inout State) {
        guard state.waits.isEmpty, state.expiry != nil else { return }
        let start = ContinuousClock.now
        state.started = start
        let duration = state.remaining
        state.sleeper = Task { [weak self] in
            do { try await Task.sleep(for: duration) } catch { return }
            let fire: (@Sendable () -> Void)? = self?.state.withLock { state in
                guard state.started == start else { return nil }
                state.started = nil
                let fire = state.expiry
                if !state.watches { state.expiry = nil }
                return fire
            }
            fire?()
        }
    }

    private func stop() {
        state.withLock { state in state.expiry = nil; state.started = nil; state.sleeper?.cancel(); state.sleeper = nil; state.lives = [:] }
        parent?.state.withLock { state in _ = state.children.removeValue(forKey: ObjectIdentifier(self)) }
    }

    public struct DeadlineExceeded: Error, LocalizedError, Sendable {
        public var errorDescription: String? { "The operation exceeded its deadline." }
    }

    public struct InvalidDeadline: Error, LocalizedError, Sendable {
        public var errorDescription: String? { "The deadline must be finite, nonnegative and representable in seconds." }
    }

    /// Preserve provider/storage errors separately from deadline expiry and Stop. Expiry cancels the work as Stop does and returns at once;
    /// the work owns its terminal receipt. A call's watch (`call`) joins the tree of the call watch it runs inside (`parent`); given
    /// `onSilence`, its expiry does not end the work but asks, and only an `.end` answer ends it.
    public static func withThrowingDeadline<T: Sendable>(
        seconds: TimeInterval,
        clock: Clock = .activeWork,
        deadlines: OperationDeadlines,
        call: CallMark? = nil,
        parent: TurnDeadline? = nil,
        onSilence: (@Sendable (TurnDeadline) async -> CallSilence)? = nil,
        _ work: @escaping @Sendable (OperationDeadlines) async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int64.max) else {
            throw InvalidDeadline()
        }
        let deadline = TurnDeadline(seconds: seconds, clock: clock, mark: call, parent: call != nil ? parent : nil)
        deadline.parent?.state.withLock { $0.children[ObjectIdentifier(deadline)] = deadline }
        var nested = deadlines
        nested.values.append(deadline)
        let held = nested
        let child = Task { () -> Result<T, Error> in
            do { return .success(try await work(held)) }
            catch { return .failure(error) }
        }
        let once = ContinuationOnce<Result<T, Error>>()
        deadline.state.withLock { state in
            state.watches = onSilence != nil
            state.expiry = {
                guard let onSilence else {
                    once.resume(.failure(DeadlineExceeded())) { child.cancel() }
                    return
                }
                Task {
                    switch await onSilence(deadline) {
                    case .keepWaiting: deadline.rewind()
                    case .end(let error): once.resume(.failure(error)) { child.cancel() }
                    }
                }
            }
            deadline.arm(&state)
        }
        defer { deadline.stop() }
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Result<T, Error>, Never>) in
                once.install(continuation)
                Task {
                    let value = await child.value
                    deadline.stop()
                    once.resume(value)
                }
            }
        } onCancel: {
            // Stop returns even when the provider ignores cancellation.
            once.resume(.failure(CancellationError())) {
                child.cancel()
                deadline.stop()
            }
        }
        return try result.get()
    }

}
