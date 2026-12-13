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

        mutating func release(_ key: String, posting post: (() -> Bool)? = nil) -> Bool {
            guard let recover = releases.removeValue(forKey: key) else { return false }
            if (post ?? recover)() { return true }
            releases[key] = recover
            return false
        }
    }
    private let heldInputs = Mutex(HeldInputState())

    var recoveryEventCount: Int { heldInputs.withLock { $0.recoveryEventCount } }

    init(owner: MacAttentionSessionStore, generation: UInt64, granted: Bool, handback: UInt64) {
        self.owner = owner
        self.generation = generation
        self.granted = granted
        self.handback = handback
    }

    private func stopRefusal(context: MacOperationContext) -> MacAttentionActionPermission.Refusal? {
        if context.expired { return .deadline }
        if state.withLock({ $0.cancelled }) || Task.isCancelled || ChatCancelFlag.isRaised(context.textDeedStop) { return .cancelled }
        return nil
    }

    public func allowsEmission(context: MacOperationContext) -> Bool {
        emissionRefusal(background: false, context: context) == nil
    }

    func emissionRefusal(background: Bool, context: MacOperationContext) -> MacAttentionActionPermission.Refusal? {
        if let refusal = stopRefusal(context: context) { return refusal }
        if background && !granted { return .takeover }
        if background ? owner.permitsBackground(handback) : owner.permitsDriver(generation) { return nil }
        state.withLock { $0.yielded = true }
        return .takeover
    }

    func withForegroundEmission(context: MacOperationContext, _ emit: () -> Bool?) -> Bool? {
        let result: Bool?? = owner.withDriverEmission(generation, handback: handback) {
            guard stopRefusal(context: context) == nil else { return nil }
            return emit()
        }
        guard let result else {
            state.withLock { $0.yielded = true }
            return nil
        }
        return result
    }

    public func allowsBackgroundEmission(context: MacOperationContext) -> Bool {
        emissionRefusal(background: true, context: context) == nil
    }

    public var handedBack: Bool { !owner.permitsBackground(handback) }

    public func allowsAction(context: MacOperationContext) -> Bool { emissionRefusal(background: context.background, context: context) == nil }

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

    public func settlementBinding() -> MacDriverBinding {
        MacDriverBinding(owner: owner, generation: generation, granted: granted, handback: handback)
    }

    func held(_ key: String, context: MacOperationContext, release: (@Sendable () -> Bool)?) {
        heldInputs.withLock { $0.releases[key] = release }
        owner.trackHeldInputs(self)
        if stopRefusal(context: context) != nil || !owner.permitsDriver(generation) { releaseHeldInputs() }
    }

    func postHeldRelease(_ key: String, context: MacOperationContext, posting post: @escaping () -> Bool) -> Bool {
        withForegroundEmission(context: context) {
            heldInputs.withLock { $0.release(key, posting: post) }
        } == true
    }

    @discardableResult
    func releaseHeldInputs() -> Int {
        heldInputs.withLock { state in
            for key in Array(state.releases.keys) {
                if state.release(key) { state.recoveryEventCount += 1 }
            }
            return state.recoveryEventCount
        }
    }
}
