import CoreGraphics
import Foundation
import NativeAgentCore
import SenseCore
import Synchronization
// Blueprint: | `MacDriverBinding.swift` | Mac driver binding, revocation, held input settlement, the processes its input was delivered to, and yielding to the person's input or waiting word |

public final class MacDriverBinding: Sendable {
    public let generation: UInt64
    private let owner: MacAttentionSessionStore
    private let granted: Bool
    private let handback: UInt64
    private struct State {
        var cancelled = false
        var yielded = false
        var postedEvents = 0
        var delivered: [Int32: Int] = [:]
        var refusedAppAct: MacAppActRefusal?
        var personYield: PersonYield?
        var gestures: [(at: TimeInterval, plan: [MacHandStep], named: String?)] = []
    }
    struct PersonYield {
        let why: String
        let heldForeground: Bool
        let afterRaise: Bool
        var words: String?
    }
    private let state = Mutex(State())

    func takeAppActRefusal() -> MacAppActRefusal? {
        state.withLock { state in
            defer { state.refusedAppAct = nil }
            return state.refusedAppAct
        }
    }
    func yieldsToPerson(context: MacOperationContext, foreground: Bool = false, afterRaise: Bool = false) -> Bool {
        guard let began = context.actBegan else { return false }
        let device = if let seat = context.seat { seat.personPressed(since: began) } else { MacPersonInput.pressed(since: began) }
        let why: String
        if let device {
            why = "The user is using the \(device); wait for them to stop."
        } else if let arrival = context.session.flatMap(WaitingArrival.blocking) {
            why = "A \(arrival.subject) is waiting; read it before sending any more input."
        } else { return false }
        state.withLock {
            if $0.personYield == nil { $0.personYield = PersonYield(why: why, heldForeground: foreground, afterRaise: afterRaise) }
        }
        return true
    }
    func allowsForeground(context: MacOperationContext, afterRaise: Bool = false) -> Bool {
        allowsEmission(context: context) && !yieldsToPerson(context: context, foreground: true, afterRaise: afterRaise)
    }
    var holdsInputs: Bool { heldInputs.withLock { !$0.releases.isEmpty } }
    var personActive: String? { state.withLock { $0.personYield?.why } }
    func notePersonYield(words: String) { state.withLock { $0.personYield?.words = words } }
    func takePersonYield() -> PersonYield? {
        state.withLock { state in
            defer { state.personYield = nil }
            return state.personYield
        }
    }
    func noteGesture(_ plan: [MacHandStep], named: String?) {
        state.withLock { $0.gestures = Array($0.gestures.suffix(7)) + [(at: ProcessInfo.processInfo.systemUptime, plan: plan, named: named)] }
    }
    func gestures(since began: TimeInterval) -> [(plan: [MacHandStep], named: String?)] {
        state.withLock { $0.gestures.filter { $0.at >= began }.map { (plan: $0.plan, named: $0.named) } }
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

    public func allowsAction(context: MacOperationContext) -> Bool {
        emissionRefusal(background: context.actsBehind, context: context) == nil
    }

    func allowsInput(context: MacOperationContext) -> Bool {
        context.seat == nil ? allowsEmission(context: context) : allowsAction(context: context)
    }

    public var yieldedToPerson: Bool { state.withLock { $0.yielded } }

    var waitInterrupted: Bool {
        handedBack || owner.handoffGeneration != generation || state.withLock { $0.cancelled || $0.yielded }
    }

    func driverChanges() async -> AsyncStream<UInt64> { await owner.driverChanges() }

    var inputCount: Int {
        state.withLock { $0.postedEvents }
    }

    var deliveries: [Int32: Int] {
        state.withLock { $0.delivered }
    }

    func noteDelivered(to pid: Int32) {
        guard pid > 0 else { return }
        state.withLock { $0.delivered[pid, default: 0] += 1 }
    }

    func noteTravelEvent() {
        state.withLock { $0.postedEvents += 1 }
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
        if context.seat?.behind != true { owner.trackHeldInputs(self) }
        if stopRefusal(context: context) != nil || !allowsInput(context: context) { releaseHeldInputs() }
    }

    func postHeldRelease(_ key: String, context: MacOperationContext, posting post: @escaping () -> Bool) -> Bool {
        let release = { self.heldInputs.withLock { $0.release(key, posting: post) } }
        let released = context.seat?.behind == true ? allowsInput(context: context) && release()
            : withForegroundEmission(context: context, release) == true
        if released, !holdsInputs { Self.owed.withLock { $0[ObjectIdentifier(self)] = nil } }
        return released
    }

    private static let owed = Mutex([ObjectIdentifier: MacDriverBinding]())

    static func retryOwedReleases() {
        for binding in owed.withLock({ Array($0.values) }) { binding.releaseHeldInputs() }
    }

    @discardableResult
    func releaseHeldInputs() -> Int {
        let (count, owing) = heldInputs.withLock { state in
            for key in Array(state.releases.keys) {
                if state.release(key) { state.recoveryEventCount += 1 }
            }
            return (state.recoveryEventCount, !state.releases.isEmpty)
        }
        Self.owed.withLock { $0[ObjectIdentifier(self)] = owing ? self : nil }
        return count
    }
}
