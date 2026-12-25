import Synchronization
import SenseCore
import MindCore
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `MindLifetime.swift` | `MindLifetime`: the body's one mind, absent until setup; one serial owner of start, reset and close |

public final class MindLifetime: Sendable {
    public let dataRoot: URL
    public let journal = StudioJournalCognitiveBus()
    private let engine: NativeAgentEngine.Reference
    private let contextFlow: NativeContextFlowRuntime
    private let bodyField: BodyField
    private struct State {
        var present: (runtime: NativeCognitionRuntime, stream: MindStream)?
        var makeStream: (@Sendable () -> MindStream)?
        var bodyUp = false
        var ended = false
        var clockRegistered = false
        var last: Task<Void, Never>?
        var watchers: [UUID: AsyncStream<NativeCognitionRuntimeChange>.Continuation] = [:]
        var relay: Task<Void, Never>?
    }
    private let state = Mutex(State())

    init(dataRoot: URL, engine: NativeAgentEngine.Reference, contextFlow: NativeContextFlowRuntime, bodyField: BodyField) {
        self.dataRoot = dataRoot
        self.engine = engine
        self.bodyField = bodyField
        self.contextFlow = contextFlow
    }

    public var runtime: NativeCognitionRuntime? { state.withLock { $0.present?.runtime } }
    var stream: MindStream? { state.withLock { $0.present?.stream } }

    func attach(stream: @escaping @Sendable () -> MindStream) { state.withLock { $0.makeStream = stream } }

    public func changes() -> AsyncStream<NativeCognitionRuntimeChange> {
        let id = UUID()
        let pair = AsyncStream<NativeCognitionRuntimeChange>.makeStream(bufferingPolicy: .bufferingNewest(1))
        state.withLock { $0.watchers[id] = pair.continuation }
        pair.continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            _ = state.withLock { $0.watchers.removeValue(forKey: id) }
        }
        return pair.stream
    }

    func bodyIsUp() async {
        state.withLock { $0.bodyUp = true }
        await reconcile()
    }

    public func reconcile() async {
        await inTurn { [self] in await decide() }
    }

    func removeForgottenMemoryNodes(_ recordIDs: Set<String>) async {
        await inTurn { [self] in
            guard let runtime, await runtime.substrate.removeForgottenMemoryNodes(recordIDs) else { return }
            await runtime.publishRuntimeChange(reason: MemoryStorage.forgottenMemoryInvalidationReason)
        }
    }

    public func reset<T: Sendable>(_ removeIdentity: @escaping @Sendable () async throws -> T) async throws -> T {
        let outcome: Result<T, any Error> = await inTurn { [self] in
            _ = await drain()
            let outcome: Result<T, any Error>
            do { outcome = .success(try await removeIdentity()) } catch { outcome = .failure(error) }
            await decide()
            return outcome
        }
        return try outcome.get()
    }

    func beginClosingAdmission() -> Task<Void, Never> {
        let current = state.withLock { state -> (runtime: NativeCognitionRuntime, stream: MindStream)? in
            state.ended = true
            Attention.install(nil)
            BackgroundLoopLifetimes.shared.receiveOrganPulses()
            return state.present
        }
        let queued = enqueue { [self] in
            guard let mind = state.withLock({ $0.present }) else { return }
            await closeAdmission(of: mind)
        }
        return Task {
            if let current {
                await current.runtime.beginClosingAdmission()
                await current.stream.close()
            }
            await queued.value
        }
    }

    func end() async -> NativeCognitionSleepOutcome {
        state.withLock { $0.ended = true }
        return await inTurn { [self] in await drain() }
    }

    private func decide() async {
        let setupFinished = NativeAgentPublicSafety.hasCompletedOnboarding(dataRoot: dataRoot)
        if let runtime {
            if setupFinished { _ = await runtime.refreshAfterOnboardingTransition() } else { _ = await drain() }
            return
        }
        guard setupFinished, let makeStream = state.withLock({ state in state.bodyUp && !state.ended ? state.makeStream : nil }) else { return }
        await start(stream: makeStream())
    }

    private func start(stream: MindStream) async {
        let runtime = NativeCognitionRuntime(dataRoot: dataRoot, engine: { [engine] in try engine.resolve() }, contextFlow: contextFlow, studioJournalBus: journal)
        let changes = await runtime.changes()
        await runtime.bootstrap()
        let published = state.withLock { state -> Bool in
            guard !state.ended else { return false }
            state.present = (runtime, stream)
            state.relay = Task { [weak self] in
                for await change in changes { self?.tell(change) }
            }
            return true
        }
        guard published else {
            await runtime.closeAdmission()
            _ = await runtime.sleep()
            await journal.install { _ in }
            return
        }
        tell(reason: "mind:opened")
        await attachSources()
        let nerve = BodyNerve(dataRoot: dataRoot)
        let open = state.withLock { state -> Bool in
            guard !state.ended else { return false }
            BackgroundLoopLifetimes.shared.receiveOrganPulses(felt: { _ in await nerve.feel() })
            Attention.install(runtime)
            return true
        }
        guard open else { return }
        let root = dataRoot
        await stream.open(attention: runtime, night: { [weak stream] attended in
            guard let stream else { return }
            _ = await NativeAgentEngine.sleep(dataRoot: root, attended: attended, on: stream)
        })
    }

    private func closeAdmission(of mind: (runtime: NativeCognitionRuntime, stream: MindStream)) async {
        Attention.install(nil)
        BackgroundLoopLifetimes.shared.receiveOrganPulses()
        await mind.runtime.beginClosingAdmission()
        await mind.stream.close()
        await mind.runtime.closeAdmission()
        await mind.runtime.joinHandoffs()
        await mind.stream.close()
    }

    private func drain() async -> NativeCognitionSleepOutcome {
        guard let mind = state.withLock({ state in
            defer { state.present = nil }
            return state.present
        }) else { return .noMind }
        await closeAdmission(of: mind)
        await detachSources()
        let slept = await mind.runtime.sleep()
        await journal.install { _ in }
        state.withLock { state in
            state.relay?.cancel()
            state.relay = nil
        }
        tell(reason: "mind:closed")
        return slept
    }

    private func attachSources() async {
        let root = dataRoot
        let first = state.withLock { state -> Bool in
            defer { state.clockRegistered = true }
            return !state.clockRegistered
        }
        await PartWakeCoordinator.shared.start(dataRoot: root)
        await bodyField.bind(root)
        if first { await NativeAgentEngine.registerClockOwners(dataRoot: root) } else { await NativeAgentEngine.handleClockOwners(dataRoot: root) }
    }

    private func detachSources() async {
        await bodyField.detach(dataRoot)
        await PartWakeCoordinator.shared.stop(forGood: false)
        await NativeAgentEngine.releaseClockOwners(dataRoot: dataRoot)
    }

    private func enqueue<T: Sendable>(_ step: @escaping @Sendable () async -> T) -> Task<T, Never> {
        state.withLock { state in
            let previous = state.last
            let task = Task { () -> T in
                await previous?.value
                return await step()
            }
            state.last = Task { _ = await task.value }
            return task
        }
    }

    private func inTurn<T: Sendable>(_ step: @escaping @Sendable () async -> T) async -> T {
        await enqueue(step).value
    }

    private func tell(reason: String) {
        tell(NativeCognitionRuntimeChange(reason: reason))
    }

    private func tell(_ change: NativeCognitionRuntimeChange) {
        for watcher in state.withLock({ state in Array(state.watchers.values) }) { watcher.yield(change) }
    }
}

extension MindLifetime: CognitiveRuntimeProviding, LLMCallLifecycleObserving, InnerStateProviding {
    public func observe(_ event: CognitiveEvent) async {
        await runtime?.observe(event)
    }

    public func observeBeside(_ event: CognitiveEvent) async {
        await runtime?.observeBeside(event)
    }

    public func prepareTurnProjection(_ request: CognitiveCapsuleRequest, turn: Turn) async -> CognitionAtTurn {
        guard let runtime else { return CognitionAtTurn(fixedAt: Date(), capsule: nil, posture: nil) }
        return await runtime.prepareTurnProjection(request, turn: turn)
    }

    public func commitTurnProjection(_ projection: CognitionAtTurn, request: CognitiveCapsuleRequest, turn: Turn) async {
        await runtime?.commitTurnProjection(projection, request: request, turn: turn)
    }

    public func commitReplyFeeling(_ projection: CognitionAtTurn, request: CognitiveCapsuleRequest) async {
        await runtime?.commitReplyFeeling(projection, request: request)
    }

    public func attentionSignals(at date: Date) -> CognitiveAttentionSignals? {
        runtime?.attentionSignals(at: date)
    }

    public func observeProviderCall(_ event: LLMCallLifecycleEvent) async {
        await runtime?.observeProviderCall(event)
    }

    public func innerStateReading(windowHours: Double, detail: CognitiveInnerStateReading.Detail, request: CognitiveCapsuleRequest,
                                  audience: CognitiveInnerStateReading.Audience) async -> CognitiveInnerStateReading {
        guard let runtime else {
            return .init(generatedAt: Date(), windowHours: windowHours, detail: detail, availability: .notRunning)
        }
        return await runtime.innerStateReading(windowHours: windowHours, detail: detail, request: request, audience: audience)
    }

    public func nextNight() async throws -> JSONValue {
        guard let runtime else { throw PersistenceCoreError.ioFailure("The mind starts when setup finishes; there is no night to read yet.") }
        return try await runtime.nextNight()
    }
}
