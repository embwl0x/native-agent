import Foundation
import NativeAgentCore
import PersistenceCore
import Synchronization
// Blueprint: | `BackgroundLoopLifetimes.swift` | BackgroundLoopLifetimes registration, execution, status, resident observation and lifecycle settlement |


public actor BackgroundLoopLifetimes {
    public static let shared = BackgroundLoopLifetimes()

    internal let scheduler = LoopScheduler()
    private nonisolated let pulseWork = WorkDrain()
    internal var started = false
    private var starting = false
    private var stopped = false
    private var startedAt: Date?
    internal var lifecycleGeneration: UInt64 = 0
    private var residentObservation: (@Sendable () async -> Void)?
    private var residentObservationTask: Task<Void, Never>?
    private var residentObservationID: UUID?
    private var startTransition = ScopedWaiter()
    private var registrations: [String: LoopRegistration] = [:]
    private var configuredRegistrations: [String: LoopRegistration] = [:]
    private var registeredIds: [String] = []
    internal var physiologyRunners: [String: any EventDeadlineLoopRunner] = [:]
    internal var physiologyGenerations: [String: UUID] = [:]
    internal var physiologyStartupTasks: [String: Task<Void, Never>] = [:]
    internal var physiologyEventTasks: [String: Task<Void, Never>] = [:]
    internal var physiologyDebounceTasks: [String: Task<Void, Never>] = [:]
    internal var physiologyDebounceTokens: [String: UUID] = [:]
    internal var physiologyExecutionTasks: [String: [UUID: Task<Void, Never>]] = [:]
    internal var physiologyPendingEvents: Set<String> = []
    internal var physiologyDeadlineTasks: [String: Task<Void, Never>] = [:]
    internal var physiologyDeadlines: [String: Date] = [:]
    internal var physiologyDeadlineTokens: [String: UUID] = [:]
    internal var wallClockObservers: [NSObjectProtocol] = []
    internal var physiologyListenerHealth: [String: LoopEventListenerHealth] = [:]
    internal var physiologyListenerRestartTasks: [String: Task<Void, Never>] = [:]
    internal let eventListenerRestartBackoff: [TimeInterval] = [1, 5, 30]

    public init() {}

    isolated deinit {
        for observer in wallClockObservers { NotificationCenter.default.removeObserver(observer) }
    }

    public func setFailureOutcome(
        _ outcome: (@Sendable (_ loopId: String, _ error: String) async -> Void)?
    ) async {
        await scheduler.setFailureOutcome(outcome)
    }

    private struct AgentFact: Sendable {
        let exists: @Sendable () -> Bool
    }
    private nonisolated let agentFact = Mutex<AgentFact?>(nil)

    public nonisolated func admitAgentPasses(when agentExists: @escaping @Sendable () -> Bool) {
        agentFact.withLock { $0 = AgentFact(exists: agentExists) }
    }

    nonisolated func agentExists() -> Bool {
        agentFact.withLock { $0 }?.exists() ?? true
    }

    public func setFailureRecoveryPush(
        _ push: (@Sendable (_ loopId: String, _ healthyAt: Date) async -> Bool)?
    ) async {
        await scheduler.setFailureRecoveryPush(push)
    }

    public nonisolated func receiveOrganPulses(felt: (@Sendable (OrganPulse) async -> Void)? = nil) {
        let scheduler = scheduler
        let pulseWork = pulseWork
        OrganPulse.install { pulse in
            pulseWork.launch {
                await scheduler.recordPulse(pulse)
                await felt?(pulse)
            }
        }
        OrganBody.install { now in try await self.organBody(now: now) }
    }

    public nonisolated func joinPendingOrganPulses() async {
        await pulseWork.drain()
    }

    public func organBody(now: Date) async throws -> OrganBody {
        let reading = try await scheduler.organRecords()
        return OrganBody(records: reading.records, unreadable: reading.unreadable, now: now,
                         launchedAt: now.addingTimeInterval(-uptimeSeconds(now: now)))
    }

    @discardableResult
    public func start(loops: [LoopRegistration] = [],
                      residentObservation: (@Sendable () async -> Void)? = nil) async -> Bool {
        guard !stopped else { return false }
        if starting {
            await startTransition.park()
            guard started, !stopped else { return false }
        }
        if started {
            for loop in loops where registrations[loop.loopId] == nil {
                await register(loop)
            }
            await scheduler.start()
            return false
        }
        if let residentObservation { self.residentObservation = residentObservation }
        starting = true
        startTransition = ScopedWaiter()
        lifecycleGeneration &+= 1
        let generation = lifecycleGeneration
        for loop in loops where registrations[loop.loopId] == nil {
            await register(loop)
        }
        let early = earlyRestarts; earlyRestarts = [:]
        for (id, newLoop) in early { await replaceLoop(id: id, newLoop: await newLoop(), lifecycle: generation) }
        guard starting, !stopped, lifecycleGeneration == generation else { return false }

        for registration in Array(registrations.values) {
            if let runner = registration.runner as? ManagedLoopRunner { await runner.gate.reopen() }
        }
        await scheduler.start()
        guard starting, !stopped, lifecycleGeneration == generation else {
            await scheduler.stop()
            return false
        }
        started = true
        startedAt = Date()
        let previousObservation = residentObservationTask
        let observation = self.residentObservation
        let observationID = UUID()
        residentObservationID = observationID
        residentObservationTask = Task { [weak self] in
            await previousObservation?.value
            if !Task.isCancelled { await observation?() }
            await settle { [weak self] in await self?.retireResidentObservation(observationID) }
        }
        observeWallClock(lifecycle: generation)
        activateAllPhysiology()
        finishStartTransition()
        return true
    }

    private func retireResidentObservation(_ id: UUID) {
        guard residentObservationID == id else { return }
        residentObservationTask = nil
        residentObservationID = nil
    }

    public func shutdown() async {
        stopped = true
        await stop()
    }

    public func stop() async {
        lifecycleGeneration &+= 1
        started = false
        let observation = residentObservationTask
        observation?.cancel()
        if starting {
            finishStartTransition()
        }
        cancelAllPhysiologyTasks()
        let replacements = restartTails.values.map(\.task)
        for task in replacements { task.cancel() }
        for observer in wallClockObservers { NotificationCenter.default.removeObserver(observer) }
        wallClockObservers.removeAll()
        await scheduler.stop()
        await settle {
            await observation?.value
            for task in replacements { _ = await task.value }
        }
        while !retiringTasks.isEmpty {
            let retiring = Array(retiringTasks.values)
            await settle { for task in retiring { await task.value } }
        }
    }

    public func status(only id: String? = nil) async -> [LoopStatus] {
        let states = await scheduler.allLoopStates(only: id)
        let currentRegistrations = registrations
        let running = started
        var result: [LoopStatus] = []
        result.reserveCapacity(states.count)
        for state in states {
            guard let runner = currentRegistrations[state.loopId]?.runner as? ManagedLoopRunner else { continue }
            let snapshot = await runner.gate.snapshot()
            let nextRun = [state.nextTickAt, physiologyDeadlines[state.loopId]].compactMap { $0 }.min()
            result.append(LoopStatus(
                name: state.loopId,
                wake: runner.wake,
                lastRun: state.lastTickAt,
                nextRun: nextRun,
                runCount: state.tickCount,
                lastError: state.lastError,
                running: running,
                executing: snapshot.executing,
                executionStartedAt: snapshot.executionStartedAt,
                waitingOn: snapshot.executing ? runner.waitingOn : nil,
                eventListener: physiologyRunners[state.loopId] == nil
                    ? nil
                    : (physiologyListenerHealth[state.loopId] ?? LoopEventListenerHealth()),
                lastOutcome: state.lastOutcome,
                lastSuccessfulWorkAt: state.lastCompletedAt,
                firstSeenAt: state.firstSeenAt
            ))
        }
        for registration in currentRegistrations.values where id == nil || registration.loopId == id {
            if case .disabled(let loopId, let reason) = registration {
                result.append(LoopStatus(
                    name: loopId, wake: nil, lastRun: nil, nextRun: nil,
                    runCount: 0, lastError: nil, disabledReason: reason,
                    lastOutcome: .off(reason)
                ))
            } else if case .unreadable(let loopId, let error) = registration {
                result.append(LoopStatus(
                    name: loopId, wake: nil, lastRun: nil, nextRun: nil,
                    runCount: 0, lastError: error
                ))
            }
        }
        return result.sorted { $0.name < $1.name }
    }

    public func isRunning() -> Bool { started }

    public func isRunning(loopId: String) -> Bool {
        started && managedRunner(loopId: loopId) != nil
    }

    public func registered() -> [String] { registeredIds }

    public func configuredLoops() -> [String: LoopRegistration] {
        configuredRegistrations
    }

    public func loopRunner(loopId: String) -> (any LoopRunner)? { managedRunner(loopId: loopId)?.underlying }

    internal func managedRunner(loopId: String) -> ManagedLoopRunner? {
        registrations[loopId]?.runner as? ManagedLoopRunner
    }

    public func uptimeSeconds(now: Date = Date()) -> Double {
        guard started, let startedAt else { return 0 }
        return max(0, now.timeIntervalSince(startedAt))
    }

    @discardableResult
    public func runTickOnce(loopId: String) async -> LoopTickOutcome {
        if starting { await startTransition.park() }
        if !started { _ = await start() }
        guard started else {
            return .failed(error: "background loop manager unavailable")
        }
        guard let runner = managedRunner(loopId: loopId) else {
            if case .disabled(_, let reason) = registrations[loopId] { return .off(reason) }
            if case .unreadable(_, let error) = registrations[loopId] { return .failed(error: error) }
            return .failed(error: "loop not registered: \(loopId)")
        }
        return await executeRegisteredTick(
            loopId: loopId, runner: runner, lifecycle: nil
        )
    }

    public func recordOutOfBandOutcome(loopId: String, outcome: LoopTickOutcome, startedAt: Date? = nil) async {
        switch outcome {
        case .completed, .skipped:
            guard !outcome.isHealthNeutralSkip else { return }
            await scheduler.recordResult(loopId: loopId, outcome: outcome, startedAt: startedAt)
        case .failed(let error):
            await scheduler.recordFailure(loopId: loopId, error: error)
        }
    }

    private func executeAndRecordOutcome(
        loopId: String,
        runner: ManagedLoopRunner,
        gate: LoopExecutionGate,
        execution: ManagedLoopExecution,
        stillRegistered: @escaping @Sendable () async -> Bool
    ) async -> LoopTickOutcome {
        let outcome = await runner.tickOutcome(ifRegistered: stillRegistered, execution: execution)
        let execution = await gate.snapshot()
        await recordOutOfBandOutcome(loopId: loopId, outcome: outcome, startedAt: execution.executionStartedAt)
        return outcome
    }

    internal func executeRegisteredTick(
        loopId: String,
        runner: ManagedLoopRunner,
        lifecycle: UInt64?
    ) async -> LoopTickOutcome {
        guard registrationIsCurrent(loopId: loopId, gate: runner.gate, lifecycle: lifecycle) else {
            return .skipped(reason: LoopTickOutcome.notDueSkipReason, kind: .notDue)
        }
        let stillRegistered: @Sendable () async -> Bool = { [weak self, gate = runner.gate] in
            guard let self else { return false }
            return await self.registrationIsCurrent(loopId: loopId, gate: gate, lifecycle: lifecycle)
        }
        let execution = ManagedLoopExecution()
        let outcome = await executeAndRecordOutcome(loopId: loopId, runner: runner, gate: runner.gate,
            execution: execution, stillRegistered: stillRegistered)
        await execution.accounting.didRecord()
        return outcome
    }

    internal func automaticLifecycleIsCurrent(_ lifecycle: UInt64?) -> Bool {
        guard let lifecycle else { return true }
        return !Task.isCancelled && started && lifecycleGeneration == lifecycle
    }

    private func registrationIsCurrent(
        loopId: String,
        gate: LoopExecutionGate,
        lifecycle: UInt64?
    ) -> Bool {
        automaticLifecycleIsCurrent(lifecycle) && !replacingLoopIds.contains(loopId)
            && managedRunner(loopId: loopId)?.gate === gate
    }

    public enum RestartResult: Sendable {
        case registered(LoopRegistration)
        case removed
        case deferred
        case interrupted
    }

    @discardableResult
    public func restartLoop(id: String, newLoop: @escaping @Sendable () async -> LoopRegistration?) async -> RestartResult {
        guard !stopped else { return .interrupted }
        guard started || starting else { earlyRestarts[id] = newLoop; return .deferred }
        let lifecycle = lifecycleGeneration
        let prior = restartTails[id]?.task
        let token = UUID()
        let turn = Task { () -> RestartResult in
            _ = await withTaskCancellationHandler {
                await prior?.value
            } onCancel: { prior?.cancel() }
            guard replacementIsCurrent(lifecycle) else { return .interrupted }
            let replacement = await newLoop()
            guard replacementIsCurrent(lifecycle) else { return .interrupted }
            return await replaceLoop(id: id, newLoop: replacement, lifecycle: lifecycle)
        }
        restartTails[id] = (token, turn)
        let result = await turn.value
        if restartTails[id]?.token == token { restartTails.removeValue(forKey: id) }
        return result
    }

    private var restartTails: [String: (token: UUID, task: Task<RestartResult, Never>)] = [:]
    private var earlyRestarts: [String: @Sendable () async -> LoopRegistration?] = [:]
    private var replacingLoopIds: Set<String> = []

    private func replacementIsCurrent(_ lifecycle: UInt64) -> Bool {
        !stopped && !Task.isCancelled && lifecycleGeneration == lifecycle
    }

    @discardableResult
    private func replaceLoop(id: String, newLoop: LoopRegistration?, lifecycle: UInt64) async -> RestartResult {
        if let newLoop, newLoop.loopId != id { return .interrupted }

        replacingLoopIds.insert(id)
        defer { replacingLoopIds.remove(id) }
        cancelPhysiologyTasks(loopId: id)
        await scheduler.stopWorkForReplacement(loopId: id)
        guard replacementIsCurrent(lifecycle) else { return .interrupted }
        cancelPhysiology(loopId: id)
        registrations.removeValue(forKey: id)
        registeredIds.removeAll { $0 == id }
        await scheduler.unregister(loopId: id)
        guard replacementIsCurrent(lifecycle) else { return .interrupted }

        if let newLoop {
            let registered = await register(newLoop)
            guard replacementIsCurrent(lifecycle) else { return .interrupted }
            return .registered(registered)
        }
        configuredRegistrations.removeValue(forKey: id)
        return .removed
    }

    @discardableResult
    private func register(_ registration: LoopRegistration) async -> LoopRegistration {
        let loopId = registration.loopId
        configuredRegistrations[loopId] = registration
        if !registeredIds.contains(loopId) { registeredIds.append(loopId) }
        guard let loop = registration.runner else {
            registrations[loopId] = registration
            return registration
        }
        guard loop.wake != .onChange || loop is any EventDeadlineLoopRunner else {
            let unreadable = LoopRegistration.unreadable(
                loopId: loopId, error: "\(loopId) declares it runs on change but has no events; it cannot be woken")
            registrations[loopId] = unreadable
            return unreadable
        }
        let gate = LoopExecutionGate()
        let runner = ManagedLoopRunner(
            underlying: loop,
            gate: gate,
            onFinished: { [weak self] in
                await self?.reschedulePhysiologyDeadline(loopId: loop.loopId)
            },
            agentExists: { [weak self] in self?.agentExists() ?? true }
        )
        let enabled = LoopRegistration.enabled(runner)
        registrations[loop.loopId] = enabled
        if let physiology = loop as? any EventDeadlineLoopRunner {
            physiologyRunners[loop.loopId] = physiology
            physiologyGenerations[loop.loopId] = UUID()
        } else {
            cancelPhysiology(loopId: loop.loopId)
        }
        await scheduler.register(runner) { [weak self] in
            guard let self else { return }
            let lifecycle = await self.lifecycleGeneration
            _ = await self.executeRegisteredTick(
                loopId: loopId, runner: runner, lifecycle: lifecycle
            )
        }
        if started {
            activatePhysiology(loopId: loop.loopId)
        }
        return enabled
    }

    internal var retiringTasks: [UUID: Task<Void, Never>] = [:]

    private func finishStartTransition() {
        starting = false
        startTransition.resume()
    }

    internal nonisolated func formatTimeout(_ seconds: TimeInterval) -> String {
        if seconds.rounded() == seconds {
            return "\(Int(seconds))s"
        }
        return "\(seconds)s"
    }
}
