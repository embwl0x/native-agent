import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `BackgroundLoopLifetimes+Wakes.swift` | BackgroundLoopLifetimes listeners, wake coalescing, clock invalidation, deadlines and settlement |

extension BackgroundLoopLifetimes {

    internal func observeWallClock(lifecycle: UInt64) {
        guard wallClockObservers.isEmpty else { return }
        wallClockObservers = [Notification.Name.NSSystemClockDidChange, .NSSystemTimeZoneDidChange].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                Task { await self?.wallClockChanged(lifecycle: lifecycle) }
            }
        }
    }

    private func wallClockChanged(lifecycle: UInt64) {
        guard automaticLifecycleIsCurrent(lifecycle) else { return }
        for id in physiologyRunners.keys.sorted() {
            if let generation = physiologyGenerations[id] {
                requestPhysiologyWake(loopId: id, generation: generation)
            }
        }
    }

    internal func activateAllPhysiology() {
        for id in physiologyRunners.keys.sorted() {
            activatePhysiology(loopId: id)
        }
    }

    internal func activatePhysiology(loopId: String, reconcile: Bool = true) {
        guard started,
              let runner = physiologyRunners[loopId],
              let generation = physiologyGenerations[loopId]
        else { return }
        retire(physiologyEventTasks.removeValue(forKey: loopId))
        retire(physiologyListenerRestartTasks.removeValue(forKey: loopId))
        var health = physiologyListenerHealth[loopId] ?? LoopEventListenerHealth()
        health.active = true
        physiologyListenerHealth[loopId] = health
        let stream = runner.physiologyEvents()
        physiologyEventTasks[loopId] = Task { [weak self] in
            for await _ in stream {
                guard !Task.isCancelled else { return }
                await self?.physiologyEventArrived(loopId: loopId, generation: generation)
            }
            guard !Task.isCancelled else { return }
            await self?.physiologyEventStreamEnded(loopId: loopId, generation: generation)
        }
        if reconcile {
            requestPhysiologyWake(loopId: loopId, generation: generation, armFirst: !runner.reconcileBeforeDeadline)
        }
    }

    private func physiologyEventStreamEnded(loopId: String, generation: UUID) async {
        guard started, physiologyGenerations[loopId] == generation else { return }
        var health = physiologyListenerHealth[loopId] ?? LoopEventListenerHealth()
        health.active = false
        health.lastEndedAt = Date()
        health.consecutiveEnds += 1
        let delay = backoffDelay(forEndCount: health.consecutiveEnds)
        health.lastError = "event stream ended (\(health.consecutiveEnds) consecutive); restarting in \(formatTimeout(delay))"
        physiologyListenerHealth[loopId] = health
        Fault.moved(.doctor)

        retire(physiologyListenerRestartTasks.removeValue(forKey: loopId))
        physiologyListenerRestartTasks[loopId] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self?.restartPhysiologyListener(loopId: loopId, generation: generation)
        }
    }

    private func restartPhysiologyListener(loopId: String, generation: UUID) {
        physiologyListenerRestartTasks.removeValue(forKey: loopId)
        guard started, physiologyGenerations[loopId] == generation else { return }
        physiologyListenerHealth[loopId]?.restartCount += 1
        let ends = physiologyListenerHealth[loopId]?.consecutiveEnds ?? 0
        activatePhysiology(loopId: loopId, reconcile: ends <= 2)
        Fault.moved(.doctor)
    }

    private func backoffDelay(forEndCount count: Int) -> TimeInterval {
        let index = min(max(count, 1) - 1, eventListenerRestartBackoff.count - 1)
        return eventListenerRestartBackoff[index]
    }

    private func physiologyEventArrived(loopId: String, generation: UUID) {
        guard !Task.isCancelled, started, physiologyGenerations[loopId] == generation else { return }
        if var health = physiologyListenerHealth[loopId], health.consecutiveEnds != 0 || !health.active {
            health.consecutiveEnds = 0
            health.active = true
            health.lastError = nil
            physiologyListenerHealth[loopId] = health
            Fault.moved(.doctor)
        }
        requestPhysiologyWake(loopId: loopId, generation: generation)
    }

    private func requestPhysiologyWake(loopId: String, generation: UUID, armFirst: Bool = false) {
        guard !Task.isCancelled, started, physiologyGenerations[loopId] == generation else { return }
        if physiologyExecutionTasks[loopId] != nil {
            physiologyPendingEvents.insert(loopId)
            return
        }
        physiologyExecutionTasks[loopId] = Task { [weak self] in
            await self?.drainPhysiology(loopId: loopId, generation: generation, armFirst: armFirst)
        }
    }

    private func drainPhysiology(loopId: String, generation: UUID, armFirst: Bool) async {
        let lifecycle = lifecycleGeneration
        guard automaticLifecycleIsCurrent(lifecycle), physiologyGenerations[loopId] == generation else { return }
        defer {
            if automaticLifecycleIsCurrent(lifecycle), physiologyGenerations[loopId] == generation {
                physiologyExecutionTasks.removeValue(forKey: loopId)
            }
        }
        if armFirst { await reschedulePhysiologyDeadline(loopId: loopId) }
        while await waitUntilPhysiologyEligible(loopId: loopId, generation: generation, lifecycle: lifecycle),
              let runner = managedRunner(loopId: loopId) {
            physiologyPendingEvents.remove(loopId)
            let outcome = await executeRegisteredTick(loopId: loopId, runner: runner, lifecycle: lifecycle)
            guard outcome.isCoalescedSkip || physiologyPendingEvents.contains(loopId) else { return }
        }
    }

    internal func reschedulePhysiologyDeadline(loopId: String) async {
        let lifecycle = lifecycleGeneration
        guard started, !physiologyPendingEvents.contains(loopId),
              let runner = physiologyRunners[loopId],
              let generation = physiologyGenerations[loopId]
        else { return }
        retire(physiologyDeadlineTasks.removeValue(forKey: loopId))
        physiologyDeadlines.removeValue(forKey: loopId)
        let token = UUID()
        physiologyDeadlineTokens[loopId] = token
        let current = Date()
        guard let deadline = await runner.nextMeaningfulDeadline(after: current),
              started, lifecycleGeneration == lifecycle,
              physiologyGenerations[loopId] == generation,
              physiologyDeadlineTokens[loopId] == token, !physiologyPendingEvents.contains(loopId),
              deadline.timeIntervalSince(current).isFinite
        else { return }
        physiologyDeadlines[loopId] = deadline
        let delay = min(deadline.timeIntervalSinceNow, 365 * 24 * 60 * 60)
        physiologyDeadlineTasks[loopId] = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
            }
            guard !Task.isCancelled else { return }
            await self?.firePhysiologyDeadline(
                loopId: loopId,
                generation: generation,
                token: token,
                deadline: deadline
            )
        }
    }

    private func firePhysiologyDeadline(
        loopId: String,
        generation: UUID,
        token: UUID,
        deadline: Date
    ) {
        guard !Task.isCancelled, started, physiologyGenerations[loopId] == generation,
              physiologyDeadlineTokens[loopId] == token,
              physiologyDeadlines[loopId] == deadline else { return }
        physiologyDeadlineTasks.removeValue(forKey: loopId)
        physiologyDeadlines.removeValue(forKey: loopId)
        physiologyDeadlineTokens.removeValue(forKey: loopId)
        requestPhysiologyWake(loopId: loopId, generation: generation)
    }

    private func waitUntilPhysiologyEligible(loopId: String, generation: UUID, lifecycle: UInt64) async -> Bool {
        while automaticLifecycleIsCurrent(lifecycle), physiologyGenerations[loopId] == generation {
            guard let eligibleAt = await scheduler.nextPhysiologyEligibleAt(
                loopId: loopId,
                at: Date()
            ), automaticLifecycleIsCurrent(lifecycle),
               physiologyGenerations[loopId] == generation else { return false }
            let delay = max(0, eligibleAt.timeIntervalSince(Date()))
            guard delay > 0 else { return true }
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return false
            }
        }
        return false
    }

    internal func retire(_ task: Task<Void, Never>?) {
        guard let task else { return }
        task.cancel()
        let id = UUID()
        retiringTasks[id] = Task {
            await task.value
            self.retiringTasks.removeValue(forKey: id)
        }
    }

    internal func cancelPhysiologyTasks(loopId: String) {
        retire(physiologyEventTasks.removeValue(forKey: loopId))
        retire(physiologyListenerRestartTasks.removeValue(forKey: loopId))
        physiologyListenerHealth[loopId]?.active = false
        retire(physiologyExecutionTasks.removeValue(forKey: loopId))
        physiologyPendingEvents.remove(loopId)
        retire(physiologyDeadlineTasks.removeValue(forKey: loopId))
        physiologyDeadlines.removeValue(forKey: loopId)
        physiologyDeadlineTokens.removeValue(forKey: loopId)
    }

    internal func cancelPhysiology(loopId: String) {
        cancelPhysiologyTasks(loopId: loopId)
        physiologyListenerHealth.removeValue(forKey: loopId)
        physiologyGenerations.removeValue(forKey: loopId)
        physiologyRunners.removeValue(forKey: loopId)
        PhysiologySelfWriteRegistry.shared.clear(loopId: loopId)
    }

    internal func cancelAllPhysiologyTasks() {
        for id in physiologyRunners.keys {
            cancelPhysiologyTasks(loopId: id)
        }
    }

}
