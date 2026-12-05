import CoreGraphics
import Foundation
import NativeAgentCore
import SenseCore
import Synchronization
// Blueprint: | `MacDriverBinding.swift` | Mac driver binding, revocation and held input settlement |

public final class MacDriverBinding: Sendable {
    public let generation: UInt64
    private let owner: MacAttentionSessionStore
    private let granted: Bool
    private let handback: UInt64
    private struct State {
        var cancelled = false
        var yielded = false
        var postedEvents = 0
        var refusedAppAct: MacAppActRefusal?
    }
    private let state = Mutex(State())

    public var appActRefusal: MacAppActRefusal? { state.withLock { $0.refusedAppAct } }
    func takeAppActRefusal() -> MacAppActRefusal? {
        state.withLock { state in
            defer { state.refusedAppAct = nil }
            return state.refusedAppAct
        }
    }
    func noteAppActRefusal(_ refusal: MacAppActRefusal) {
        state.withLock { state in if state.refusedAppAct == nil { state.refusedAppAct = refusal } }
    }
    private struct HeldInputState {
        var releases: [String: @Sendable () -> Bool] = [:]
        var recoveryEventCount = 0
    }
    private let heldInputs = Mutex(HeldInputState())

    var recoveryEventCount: Int { heldInputs.withLock { $0.recoveryEventCount } }

    init(owner: MacAttentionSessionStore, generation: UInt64, granted: Bool, handback: UInt64) {
        self.owner = owner
        self.generation = generation
        self.granted = granted
        self.handback = handback
    }

    private func stopped(context: MacOperationContext) -> Bool {
        state.withLock { $0.cancelled } || Task.isCancelled || context.expired || ChatCancelFlag.isRaised(context.textDeedStop)
    }

    public func allowsEmission(context: MacOperationContext) -> Bool {
        guard !stopped(context: context) else { return false }
        if owner.permitsDriver(generation) { return true }
        state.withLock { $0.yielded = true }
        return false
    }

    /// Background actions use none of the user's cursor, keys, focus or screen and may continue during physical input; explicit handback revokes every
    /// session.
    public func allowsBackgroundEmission(context: MacOperationContext) -> Bool {
        guard granted, !stopped(context: context) else { return false }
        if owner.permitsBackground(handback) { return true }
        state.withLock { $0.yielded = true }
        return false
    }

    public var handedBack: Bool { !owner.permitsBackground(handback) }

    public func allowsAction(context: MacOperationContext) -> Bool { context.background ? allowsBackgroundEmission(context: context) : allowsEmission(
        context: context) }

    public var yieldedToPerson: Bool { state.withLock { $0.yielded } }

    var inputCount: Int {
        state.withLock { $0.postedEvents }
    }

    func notePostedEvent(turn: Turn) {
        state.withLock { $0.postedEvents += 1 }
        turn.macContinuation?.actionStarted()
    }

    public func cancel() {
        state.withLock { $0.cancelled = true }
        releaseHeldInputs()
    }

    /// Releasing what the act held runs through `settle` with its own cancellation lifetime. Keep the original authority: physical takeover, explicit handback
    /// and shutdown still revoke this generation.
    public func settlementBinding() -> MacDriverBinding {
        MacDriverBinding(owner: owner, generation: generation, granted: granted, handback: handback)
    }

    func held(_ key: String, context: MacOperationContext, release: (@Sendable () -> Bool)?) {
        heldInputs.withLock { $0.releases[key] = release }
        owner.trackHeldInputs(self)
        if stopped(context: context) || !owner.permitsDriver(generation) { releaseHeldInputs() }
    }

    @discardableResult
    func releaseHeldInputs() -> Int {
        heldInputs.withLock { state in
            var posted = 0
            state.releases = state.releases.filter { _, release in
                if release() {
                    posted += 1
                    return false
                }
                return true
            }
            state.recoveryEventCount += posted
            return state.recoveryEventCount
        }
    }
}
