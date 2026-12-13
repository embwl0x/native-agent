import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import DeskCore
import Synchronization
// Blueprint: | `MacAttentionSessionStore.swift` | Mac driver and attention session authority, observation and takeover |

public actor MacAttentionSessionStore {
    public static let shared = MacAttentionSessionStore(screenViewStore: .shared)

    public static let defaultDurationSeconds = 300
    public static let minimumDurationSeconds = 15
    public static let maximumDurationSeconds = 1_800

    private struct Session {
        let id: String
        let startedAt: Date
        let expiresAt: Date
        var sequence: Int64 = 0
        var observedSequence: Int64 = 0
        var userSequence: Int64 = 0
        var observedUserSequence: Int64 = 0
        var counts: [MacAttentionActivityKind: Int] = [:]
        var lastActivity: MacAttentionActivity?
        var latestViewId: String?
    }

    private let screenViewStore: MacScreenViewStore
    private var session: Session?
    private var sessionGeneration: UInt64 = 0
    private var observation: (any MacAttentionObservation)?
    private var expiryTask: Task<Void, Never>?
    private var isShutDown = false
    private struct DriverState {
        var agentDriving = false
        var driverOpen = true
        var driverGeneration: UInt64 = 0
        var handbackGeneration: UInt64 = 0
        weak var inputBinding: MacDriverBinding?

        func permitsDriver(_ generation: UInt64) -> Bool {
            driverOpen && agentDriving && generation == driverGeneration
        }

        func permitsBackground(_ handback: UInt64) -> Bool {
            driverOpen && handback == handbackGeneration
        }
    }
    private nonisolated let driverState = Mutex(DriverState())
    private var driverObservers: [UUID: AsyncStream<UInt64>.Continuation] = [:]

    public nonisolated func permitsDriver(_ generation: UInt64) -> Bool {
        driverState.withLock { $0.permitsDriver(generation) }
    }

    nonisolated func permitsBackground(_ handback: UInt64) -> Bool {
        driverState.withLock { $0.permitsBackground(handback) }
    }

    nonisolated func withDriverEmission<Result: Sendable>(_ generation: UInt64, handback: UInt64, _ emit: () -> Result) -> Result? {
        driverState.withLock { state in
            guard state.permitsDriver(generation), state.permitsBackground(handback) else { return nil }
            return emit()
        }
    }

    public nonisolated var currentDriverAllowed: Bool {
        driverState.withLock { $0.agentDriving }
    }

    nonisolated func trackHeldInputs(_ binding: MacDriverBinding) {
        driverState.withLock { $0.inputBinding = binding }
    }

    public nonisolated func takeUserControl() {
        let held = driverState.withLock {
            let captured = $0.inputBinding
            $0.agentDriving = false
            $0.driverGeneration &+= 1
            $0.inputBinding = nil
            return captured
        }
        held?.releaseHeldInputs()
        Task { await self.publishDriver() }
    }

    @discardableResult public func giveAgentControl(userGeneration: UInt64) -> Bool {
        ensureDriverObservation(eventSource: defaultMacAttentionEventSource(), retryIncomplete: true)
        return grantDriver(userGeneration: userGeneration)
    }

    @discardableResult private func grantDriver(userGeneration: UInt64) -> Bool {
        guard observation?.coversGlobalInput == true else { return false }
        let changed = driverState.withLock {
            guard $0.driverOpen, !$0.agentDriving, $0.driverGeneration == userGeneration else { return false }
            let (next, overflow) = $0.driverGeneration.addingReportingOverflow(1)
            guard !overflow else { return false }
            $0.driverGeneration = next
            $0.agentDriving = true
            return true
        }
        if changed { publishDriver() }
        return changed
    }

    public nonisolated var handoffGeneration: UInt64 { driverState.withLock { $0.driverGeneration } }

    public func controlPresentation() async throws -> MacControlFace {
        let fullMac = try await Self.savedFullMac()
        let (allowed, generation) = driverState.withLock { ($0.agentDriving, $0.driverGeneration) }
        let handoff = observation != nil && !allowed && !fullMac
        let state: FaceReadState = observation?.coversGlobalInput == false
            ? .unavailable(.init(code: "mac_input_observer_unavailable",
                message: "The global input monitor is unavailable. Foreground control requires it.", cause: nil, effects: .none))
            : .ready
        return MacControlFace(driverAllowed: allowed, handoffWouldChange: handoff,
            handoffGeneration: generation, state: state)
    }

    public func bindDriver(eventSource: any MacAttentionEventSource = defaultMacAttentionEventSource()) async throws -> MacDriverBinding {
        ensureDriverObservation(eventSource: eventSource, retryIncomplete: true)
        let generation = makeDriverBinding().generation
        var granted = currentDriverAllowed
        if !granted, try await Self.savedFullMac() {
            granted = true
            grantDriver(userGeneration: generation)
        }
        return makeDriverBinding(granted: granted)
    }

    private static func savedFullMac() async throws -> Bool {
        do {
            let snapshot = try await TrustCenter().loadAuthorizationSnapshotChecked()
            return PermissionLaw.posture(snapshot.policy) == .fullMac
        } catch {
            throw TrustCenter.policyUnavailable(error.localizedDescription)
        }
    }

    private nonisolated func makeDriverBinding(granted: Bool = false) -> MacDriverBinding {
        driverState.withLock {
            MacDriverBinding(owner: self, generation: $0.driverGeneration, granted: granted,
                             handback: $0.handbackGeneration)
        }
    }

    public func driverChanges() -> AsyncStream<UInt64> {
        guard !isShutDown else { return AsyncStream { $0.finish() } }
        let id = UUID()
        let (stream, continuation) = AsyncStream<UInt64>.makeStream(bufferingPolicy: .bufferingNewest(1))
        driverObservers[id] = continuation
        continuation.yield(makeDriverBinding().generation)
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeDriverObserver(id) }
        }
        return stream
    }

    private func removeDriverObserver(_ id: UUID) {
        driverObservers[id] = nil
    }

    private func publishDriver() {
        guard !isShutDown else { return }
        let generation = makeDriverBinding().generation
        for observer in driverObservers.values { observer.yield(generation) }
    }

    private func ensureDriverObservation(eventSource: any MacAttentionEventSource, retryIncomplete: Bool = false) {
        guard !isShutDown, eventSource.isAvailable else { return }
        if let observation {
            guard retryIncomplete, !observation.coversGlobalInput else { return }
            observation.stop()
        }
        let coalescer = MacAttentionEventCoalescer()
        observation = eventSource.start { [weak self] activity in
            if activity.kind.isPhysicalUserInput { self?.takeUserControl() }
            guard coalescer.shouldEmit(kind: activity.kind, atUptime: ProcessInfo.processInfo.systemUptime) else { return }
            Task { await self?.record(activity) }
        }
        if observation != nil { publishDriver() }
    }

    public init(screenViewStore: MacScreenViewStore) {
        self.screenViewStore = screenViewStore
    }

    deinit {
        observation?.stop()
        expiryTask?.cancel()
        driverObservers.values.forEach { $0.finish() }
    }

    public func shutdown() async {
        guard !isShutDown else { return }
        isShutDown = true
        driverState.withLock { $0.driverOpen = false; $0.handbackGeneration &+= 1 }
        takeUserControl()
        stopInternal()
        observation?.stop()
        observation = nil
        driverObservers.values.forEach { $0.finish() }
        driverObservers.removeAll()
        await screenViewStore.invalidate()
    }

    @discardableResult
    public func start(
        durationSeconds: Int,
        now: Date,
        eventSource: any MacAttentionEventSource,
        context: MacOperationContext
    ) async -> MacAttentionSnapshot? {
        guard !isShutDown else { return nil }
        let startingDriverGeneration = makeDriverBinding().generation
        stopInternal()
        let startingSessionGeneration = sessionGeneration
        await screenViewStore.invalidate()
        guard sessionGeneration == startingSessionGeneration else { return nil }
        ensureDriverObservation(eventSource: eventSource)
        guard observation != nil, !Task.isCancelled,
              makeDriverBinding().generation == startingDriverGeneration else { return nil }
        let duration = max(
            Self.minimumDurationSeconds,
            min(durationSeconds, Self.maximumDurationSeconds)
        )
        let id = UUID().uuidString
        let expiresAt = now.addingTimeInterval(TimeInterval(duration))
        session = Session(id: id, startedAt: now, expiresAt: expiresAt)
        expiryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            await self?.expire(sessionId: id)
        }
        return snapshot(context: context)
    }

    public func status(now: Date, context: MacOperationContext) async -> MacAttentionSnapshot? {
        await expireIfNeeded(now: now)
        return snapshot(context: context)
    }

    @discardableResult
    public func stopAttentionSession(sessionId: String? = nil) async -> Bool {
        if let sessionId, session?.id != sessionId { return false }
        let wasActive = session != nil
        stopInternal()
        await screenViewStore.invalidate()
        return wasActive
    }

    public func revokeDriverControl() async {
        driverState.withLock { $0.handbackGeneration &+= 1 }
        takeUserControl()
        publishDriver()
        stopInternal()
        await screenViewStore.invalidate()
    }

    public func observed(
        sessionId: String,
        viewId: String,
        sequence: Int64,
        userSequence: Int64,
        now: Date,
        context: MacOperationContext
    ) async -> MacAttentionSnapshot? {
        await expireIfNeeded(now: now)
        guard var current = session, current.id == sessionId else { return nil }
        current.latestViewId = viewId
        current.observedSequence = min(current.sequence, max(0, sequence))
        current.observedUserSequence = min(current.userSequence, max(0, userSequence))
        session = current
        return snapshot(context: context)
    }

    public func permissionForAction(
        sessionId: String?,
        observedUserSequence: Int64?,
        now: Date,
        context: MacOperationContext
    ) async -> MacAttentionActionPermission {
        await expireIfNeeded(now: now)
        guard let binding = context.driver else {
            return .refused(.takeover, message: Self.driverRefusal(context: context), current: snapshot(context: context))
        }
        if let refusal = binding.emissionRefusal(background: context.background, context: context) {
            let message = switch refusal {
            case .deadline: "The Mac action deadline expired before the next effect was admitted."
            case .cancelled: "The Mac action was cancelled before the next effect was admitted."
            default: Self.driverRefusal(context: context)
            }
            return .refused(refusal, message: message, current: snapshot(context: context))
        }
        guard let current = session else { return .allowed }
        guard sessionId == current.id else {
            return .refused(.sessionRequired,
                message: "attention_session_required: an explicit Mac attention session is active; "
                    + "act with its session and latest observed user sequence, or stop it",
                current: snapshot(context: context)!
            )
        }
        if context.background { return .allowed }
        if observedUserSequence != current.userSequence
            || current.observedUserSequence != current.userSequence {
            return .refused(.takeover,
                message: "human_takeover: physical user input occurred after the agent's last fused view; "
                    + "yield until the user explicitly returns Mac control",
                current: snapshot(context: context)!
            )
        }
        guard current.observedSequence == current.sequence,
              current.latestViewId != nil else {
            return .refused(.sceneChanged,
                message: "scene_changed: the active app or screen changed after the agent's last fused view; "
                    + "take a fresh mac.look before acting again",
                current: snapshot(context: context)!
            )
        }
        return .allowed
    }

    func record(_ activity: MacAttentionActivity) async {
        await screenViewStore.invalidate(for: activity)
        guard var current = session else { return }
        if activity.occurredAt >= current.expiresAt {
            stopInternal()
            await screenViewStore.invalidate()
            return
        }
        current.sequence += 1
        if activity.kind.isPhysicalUserInput { current.userSequence += 1 }
        current.counts[activity.kind, default: 0] += 1
        current.lastActivity = activity
        session = current

        await screenViewStore.invalidate(for: activity)
    }

    private func snapshot(context: MacOperationContext) -> MacAttentionSnapshot? {
        guard let current = session else { return nil }
        let driver = makeDriverBinding()
        return MacAttentionSnapshot(
            sessionId: current.id,
            startedAt: current.startedAt,
            expiresAt: current.expiresAt,
            sequence: current.sequence,
            observedSequence: current.observedSequence,
            userSequence: current.userSequence,
            observedUserSequence: current.observedUserSequence,
            counts: current.counts,
            lastActivity: current.lastActivity,
            latestViewId: current.latestViewId,
            driverAllowed: driver.allowsEmission(context: context),
            driverGeneration: driver.generation
        )
    }

    private func expire(sessionId: String) async {
        guard session?.id == sessionId else { return }
        stopInternal()
        await screenViewStore.invalidate()
    }

    private func expireIfNeeded(now: Date) async {
        guard let current = session, now >= current.expiresAt else { return }
        stopInternal()
        await screenViewStore.invalidate()
    }

    private func stopInternal() {
        sessionGeneration &+= 1
        expiryTask?.cancel()
        expiryTask = nil
        session = nil
    }

    public static let userUsingMac = "human_takeover: The user is using the Mac, so I held off. Nothing was sent."
    public static func driverRefusal(context: MacOperationContext) -> String {
        context.driver?.handedBack == true
            ? """
                human_takeover: Mac control was explicitly handed back, so this action stopped. Earlier effects may have reached the app; inspect it before \
                continuing. Return control to NativeAgent before another action.
                """
            : """
                human_takeover: the user took the Mac, so this action stopped. Let go: tell them where you stopped and leave the Mac to them. You continue \
                when they press Resume in Shotgun or ask you to; an action before that would take it back from under their hands.
                """
    }
    public static func sendRefusal(context: MacOperationContext) -> String {
        context.driver?.handedBack == true
            ? "human_takeover: Mac control was explicitly handed back. Return control to NativeAgent before continuing; nothing was sent."
            : userUsingMac
    }
}
