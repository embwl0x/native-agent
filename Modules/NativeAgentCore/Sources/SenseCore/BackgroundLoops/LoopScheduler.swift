import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `LoopScheduler.swift` | Loop registration, timer lifecycle and tick scheduling |

public actor LoopScheduler {
    internal struct Registration {
        let loop: any LoopRunner
        let registrationId: UUID
        let wake: @Sendable () async -> Void
    }
    internal var loops: [String: Registration] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]
    internal var states: [String: LoopState] = [:]
    internal let dataRoot: URL
    private var running: Bool = false

    private let defaultFailureBackoff: LoopFailureBackoffPolicy
    private let jitter: @Sendable (ClosedRange<Double>) -> Double

    private static let minimumTickSpacing: TimeInterval = 0.25

    internal let loopStatePath: URL
    private static let startupStagger: TimeInterval = 5
    internal var persistedLastRun: [String: Date] = [:]

    internal var persistedLastCompleted: [String: Date] = [:]

    internal var persistedFirstSeen: [String: Date] = [:]
    package typealias PersistedLoopState = (
        runs: [String: Date], completions: [String: Date], firstSeen: [String: Date], fault: String?
    )
    internal var beatReading: (loaded: Bool, rings: [String: [BeatSample]], unreadable: [String: (at: Date, why: String)]) = (false, [:], [:])
    internal var pendingBeats: [ExperienceStore.Detail] = []
    internal var recordedBeats: [String: ExperienceStore.Detail] = [:]
    internal var beatWrite: Task<Void, Never>?

    internal var persistedStateFault: String?
    static let loopStateReceiptId = "loop_state"
    internal var persistedStateLoaded = false
    internal var persistedStateLoad: Task<PersistedLoopState, Never>?
    internal var persistedStateWrite: Task<Void, Never>?
    public static let healthCheckpointInterval: TimeInterval = 60
    internal let durableFlushImmediateInterval: TimeInterval
    internal var lastDurableFlushAt: Date?
    private var overdueStartupSlots = 0

    internal var failureOutcome: (@Sendable (_ loopId: String, _ error: String) async -> Void)?
    internal var failureRecoveryPush:
        (@Sendable (_ loopId: String, _ healthyAt: Date) async -> Bool)?
    internal var failureRecoveryProbePending: Set<String> = []
    internal var consecutiveFailures: [String: Int] = [:]
    internal var lastFailureReceipt: LastFailureReceipt?
    public init(
        failureBackoff: LoopFailureBackoffPolicy = .default,
        durableFlushImmediateInterval: TimeInterval = LoopScheduler.healthCheckpointInterval,
        jitter: @escaping @Sendable (ClosedRange<Double>) -> Double = { Double.random(in: $0) }
    ) {
        self.durableFlushImmediateInterval = max(0, durableFlushImmediateInterval)
        let dataRoot = PersistenceCore.defaultDataRoot()
        self.dataRoot = dataRoot
        self.loopStatePath = dataRoot.appendingPathComponent("logs/background_loop_state.json")
        self.defaultFailureBackoff = failureBackoff
        self.jitter = jitter
    }

    public static let healthyJitterFraction = 0.1

    public static let maximumHealthyJitter: TimeInterval = 30

    public static func jitterCeiling(for interval: TimeInterval) -> TimeInterval {
        max(0, min(max(0, interval) * healthyJitterFraction, maximumHealthyJitter))
    }

    public static func jitteredHealthyDelay(
        base: TimeInterval,
        interval: TimeInterval,
        jitter: (ClosedRange<Double>) -> Double
    ) -> TimeInterval {
        let ceiling = jitterCeiling(for: interval)
        guard ceiling > 0 else { return base }
        let draw = min(max(jitter(0...ceiling), 0), ceiling)
        return base + draw
    }

    public static let maximumStartupStagger: TimeInterval = 60

    public static func randomizedStagger(
        base: TimeInterval,
        slot: Int,
        jitter: (ClosedRange<Double>) -> Double
    ) -> TimeInterval {
        let ladder = max(0, base) * Double(max(1, slot))
        guard ladder > 0 else { return 0 }
        let capped = min(ladder, maximumStartupStagger)
        return min(max(jitter(0...capped), 0), capped)
    }

    public static func firstTickDelay(
        interval: TimeInterval,
        lastRun: Date?,
        now: Date,
        stagger: TimeInterval
    ) -> TimeInterval {
        let period = max(0, interval)
        guard let lastRun else { return period }
        let remaining = period - now.timeIntervalSince(lastRun)
        guard remaining > 0 else { return min(max(0, stagger), period) }
        return min(remaining, period)
    }

    public func setFailureOutcome(
        _ outcome: (@Sendable (_ loopId: String, _ error: String) async -> Void)?
    ) {
        self.failureOutcome = outcome
    }

    public func setFailureRecoveryPush(
        _ push: (@Sendable (_ loopId: String, _ healthyAt: Date) async -> Bool)?
    ) {
        self.failureRecoveryPush = push
    }

    func register(_ loop: any LoopRunner, wake: @escaping @Sendable () async -> Void) async {
        let id = loop.loopId
        await loadPersistedStateIfNeeded()
        let stampedFirstSeen: Bool
        if persistedFirstSeen[id] == nil, persistedStateFault == nil {
            persistedFirstSeen[id] = Date()
            stampedFirstSeen = true
        } else {
            stampedFirstSeen = false
        }
        if persistedLastRun[id] == nil, let fault = persistedStateFault {
            states[id, default: LoopState(loopId: id)].lastError = fault + "; this loop's last run is unknown"
        } else if persistedLastRun[id] == nil {
            await recordDurableRun(loopId: id, at: Date())
        } else if stampedFirstSeen {
            await flushLoopState()
        }
        if let previous = loops[id] {
            tasks.removeValue(forKey: id)?.cancel()
            await previous.loop.shutdown()
        }
        let reg = Registration(loop: loop, registrationId: UUID(), wake: wake)
        loops[id] = reg
        failureRecoveryProbePending.insert(id)
        if let healthyAt = persistedLastCompleted[id],
           let recovery = failureRecoveryPush,
           await recovery(id, healthyAt) {
            failureRecoveryProbePending.remove(id)
        }
        if states[id] == nil {
            states[id] = LoopState(loopId: id)
        }
        if running {
            spawnTaskIfNeeded(for: reg)
        }
    }

    func stopWorkForReplacement(loopId: String) async {
        tasks.removeValue(forKey: loopId)?.cancel()
        await loops[loopId]?.loop.shutdown()
    }

    public func unregister(loopId: String) {
        loops.removeValue(forKey: loopId)
        states.removeValue(forKey: loopId)
        consecutiveFailures.removeValue(forKey: loopId)
        failureRecoveryProbePending.remove(loopId)
    }

    public func start() async {
        await loadPersistedStateIfNeeded()
        running = true
        overdueStartupSlots = 0
        for (_, reg) in loops {
            spawnTaskIfNeeded(for: reg)
        }
    }

    public func stop() async {
        running = false
        for (_, t) in tasks {
            t.cancel()
        }
        tasks.removeAll()
        for registration in loops.values {
            await registration.loop.shutdown()
        }
        await flushLoopState()
    }

    public func allLoopStates(only id: String? = nil) async -> [LoopState] {
        if let id { return states[id].map { [withDurableCompletion($0)] } ?? [] }
        return states.values.map(withDurableCompletion).sorted { $0.loopId < $1.loopId }
    }

    private func withDurableCompletion(_ state: LoopState) -> LoopState {
        var copy = state
        copy.lastCompletedAt = [state.lastCompletedAt, persistedLastCompleted[state.loopId]]
            .compactMap { $0 }
            .max()
        copy.firstSeenAt = persistedFirstSeen[state.loopId]
        return copy
    }

    public func nextPhysiologyEligibleAt(
        loopId: String,
        at requestedNow: Date? = nil
    ) async -> Date? {
        guard let registration = loops[loopId] else { return nil }
        let now = requestedNow ?? Date()
        guard let lastTickAt = states[loopId]?.lastTickAt else { return now }
        let streak = consecutiveFailures[loopId] ?? 0
        let spacing: TimeInterval
        if streak > 0 {
            let policy = defaultFailureBackoff
            spacing = max(
                Self.minimumTickSpacing,
                policy.delay(forConsecutiveFailures: streak, jitter: jitter)
            )
        } else {
            spacing = Self.minimumTickSpacing
        }
        let eligible = lastTickAt.addingTimeInterval(spacing)
        return eligible > now ? eligible : now
    }


    private func spawnTaskIfNeeded(for reg: Registration) {
        let id = reg.loop.loopId
        if tasks[id] != nil { return }
        guard let interval = reg.loop.wake.period else { return }
        let capturedLoop = reg.loop
        let capturedRegId = reg.registrationId
        let now = Date()

        let persisted = persistedLastRun[id]
        let elapsed = persisted.map { now.timeIntervalSince($0) >= max(0, interval) } ?? false
        let stagger: TimeInterval
        if elapsed {
            overdueStartupSlots += 1
            stagger = Self.randomizedStagger(
                base: Self.startupStagger,
                slot: overdueStartupSlots,
                jitter: jitter
            )
        } else {
            stagger = Self.startupStagger
        }
        let firstDelay = Self.firstTickDelay(
            interval: interval,
            lastRun: persisted,
            now: now,
            stagger: stagger
        )
        let task = Task<Void, Never> { [weak self] in
            guard let self else { return }
            var delay = firstDelay
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: timeoutNanoseconds(delay))
                } catch {
                    return
                }
                if Task.isCancelled { return }
                let tickStartedAt = Date()
                await reg.wake()
                if Task.isCancelled { return }
                guard let next = await self.nextDelay(
                    for: capturedLoop, registrationId: capturedRegId, tickStartedAt: tickStartedAt
                ) else { return }
                delay = next
            }
        }
        tasks[id] = task
        var st = states[id] ?? LoopState(loopId: id)
        st.nextTickAt = now.addingTimeInterval(firstDelay)
        states[id] = st
    }

    private func nextDelay(
        for loop: any LoopRunner, registrationId: UUID, tickStartedAt: Date
    ) -> TimeInterval? {
        let id = loop.loopId
        guard loops[id]?.registrationId == registrationId else { return nil }
        guard let interval = loop.wake.period else { return nil }
        let now = Date()
        let streak = consecutiveFailures[id] ?? 0
        let delay: TimeInterval
        if streak > 0 {
            let policy = defaultFailureBackoff
            let backoff = policy.delay(forConsecutiveFailures: streak, jitter: jitter)
            delay = max(Self.minimumTickSpacing, max(interval, backoff))
        } else {
            let elapsed = max(0, now.timeIntervalSince(tickStartedAt))
            delay = Self.jitteredHealthyDelay(
                base: max(Self.minimumTickSpacing, interval - elapsed),
                interval: interval,
                jitter: jitter
            )
        }
        if var st = states[id] {
            st.nextTickAt = now.addingTimeInterval(delay)
            states[id] = st
        }
        return delay
    }
}
