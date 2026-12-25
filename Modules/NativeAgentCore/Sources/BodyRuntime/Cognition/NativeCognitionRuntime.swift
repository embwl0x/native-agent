import Dispatch
import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import DeskCore
import PersistenceCore
import SenseCore
import NativeAgentShared
import ProviderRouting
// Blueprint: | `NativeCognitionRuntime.swift` | Hold injected cognition state and its runtime admission; a step's events are folded one after another beside the turn, and a said or finished word waits for them |

public actor NativeCognitionRuntime: CognitiveRuntimeProviding {
    public let dataRoot: URL
    let rootEngine: @Sendable () throws -> NativeAgentEngine
    let contextFlow: NativeContextFlowRuntime
    public var usesLiveAppBody: Bool {
        dataRoot.standardizedFileURL == PersistenceCore.defaultDataRoot().standardizedFileURL
    }
    public let now: @Sendable () -> Date
    let monotonicNowNanoseconds: @Sendable () -> UInt64
    let preferenceDefaults = UserDefaults.standard
    let cognitiveStore: CognitiveSQLiteStore?
    public let substrate: CognitiveSubstrate
    public nonisolated let studioJournalBus: StudioJournalCognitiveBus
    public let organismKernel: OrganismKernel
    let somaticSignalBus: SomaticSignalBus
    let providerVitalsSensor = ProviderVitalsSensor()
    nonisolated let attentionProjection: ResidentAttention
    var bootstrapTask: Task<Void, Never>?
    var bootstrapChoresTask: Task<Void, Never>?
    var bootstrapFailure: String?
    let cognitiveStoreOpeningFailure: String?
    let caringReceiptLog: CaringReceiptLog
    var eventReplayTask: Task<LoopTickOutcome, Never>?
    var eventReplayAgain = false
    var replayTask: Task<LoopTickOutcome, Never>?
    typealias ReplayReflectionMaterial = (epoch: UInt64, causes: [String: CognitiveReflectionCause])
    var replayReflectionMaterial: ReplayReflectionMaterial?
    var approvalLifecycleObservationTask: Task<Void, Never>?
    var providerRoutingFailure: String?
    var failedReflection: (window: String, error: String)?
    var lastInjectedCapsule: (capsule: CognitiveCapsule, userMessage: String)?
    var organismDebugBodyOverride: OrganismDebugBodyOverride?
    var organismDebugOverrideSettled: ScopedWaiter?
    var lastInjectedBodyLine: String?
    var lastInjectedBodyLineAt: Date?
    private(set) var observing: Task<Void, Never>?
    var microcycleTask: Task<Void, Never>?
    var microcycleDirty = false
    var microcycleTelemetry: CognitiveMicrocycleTelemetry
    var reflectionEventTask: Task<Void, Never>?
    var studioCanonTask: Task<Void, Never>?
    var horizonRefreshTask: Task<Void, Never>?
    var sourceWakes = CognitiveSourceWakes()
    var rhythm = RhythmRuntimeState()
    var attention = AttentionState()
    var lastStudioCanonTendingAt: Date?
    var lastStudioRelationAuditVerdict: String?
    func deadlineLogger(_ message: String) {
        FileHandle.standardError.write(Data("[NativeCognitionRuntime] \(message)\n".utf8))
    }
    var residualDeadline = CoalescingDeadline()
    var cognitionDeadline = CoalescingDeadline()
    var maintenanceFailure: String?
    public internal(set) var isFlushedForTermination = false
    var admissionClosed = false
    var isAdmissionClosed: Bool { admissionClosed || isFlushedForTermination }
    var changeContinuations: [UUID: AsyncStream<NativeCognitionRuntimeChange>.Continuation] = [:]

    var pursuitCandidates: [DeskItem] = []
    var pursuitBaselined = false
    var pursuitCarriedContext: MyQueue.Context?
    var pursuitQueue: QueuePass?
    var causalReplays: Set<String> = []
    var rowsLookedFor: Set<String> = []
    var laidWork: Set<String> = []
    let pursuitRead = LatestRead()
    var pursuitReadRevision: UInt64?
    var pursuitRefreshInFlight = false
    var pursuitRefreshQueued = false
    var pursuitObservationTask: Task<Void, Never>?
    var carriedExperienceObservationTask: Task<Void, Never>?
    var turnIdleObservationTask: Task<Void, Never>?
    var meetingsTask: Task<Void, Never>?
    var carriedReleaseRunning = false
    var carriedReleaseAgain = false
    var carriedSayTask: Task<Void, Never>?
    var pursuitRefreshTask: Task<Void, Never>?
    var organismContinuityRestored = false
    var organismContinuityReadable = false
    var admissionCloseTask: Task<Void, Never>?
    var sleepTask: Task<NativeCognitionSleepOutcome, Never>?
    var doorHeld = false
    var doorDone = ScopedWaiter()
    var organismRestoreFailedHard = false
    var organismSave: Task<Bool, Never>?
    var organismSaveWaiting: Task<Bool, Never>?
    var nonLiveTurnKindByRunId: [String: CognitiveTurnKind] = [:]
    private var nonLiveTurnKindRunOrder: [String] = []
    static let maximumNonLiveTurnKindRuns = 256

    func rememberNonLiveTurnKind(_ turnKind: CognitiveTurnKind, runId: String) {
        guard turnKind != .live else {
            nonLiveTurnKindByRunId.removeValue(forKey: runId)
            nonLiveTurnKindRunOrder.removeAll { $0 == runId }
            return
        }
        if nonLiveTurnKindByRunId.updateValue(turnKind, forKey: runId) == nil {
            nonLiveTurnKindRunOrder.append(runId)
        }
        while nonLiveTurnKindRunOrder.count > Self.maximumNonLiveTurnKindRuns {
            let stale = nonLiveTurnKindRunOrder.removeFirst()
            nonLiveTurnKindByRunId.removeValue(forKey: stale)
        }
    }

    func finishNonLiveTurn(runId: String) {
        nonLiveTurnKindByRunId.removeValue(forKey: runId)
        nonLiveTurnKindRunOrder.removeAll { $0 == runId }
    }

    public init(
        dataRoot: URL,
        engine: @escaping @Sendable () throws -> NativeAgentEngine,
        contextFlow: NativeContextFlowRuntime,
        studioJournalBus: StudioJournalCognitiveBus = StudioJournalCognitiveBus(),
        now: @escaping @Sendable () -> Date = { Date() },
        monotonicNowNanoseconds: @escaping @Sendable () -> UInt64 = {
            DispatchTime.now().uptimeNanoseconds
        }
    ) {
        let preferenceDefaults = UserDefaults.standard
        self.dataRoot = dataRoot
        self.rootEngine = engine
        self.contextFlow = contextFlow
        self.studioJournalBus = studioJournalBus
        self.now = now
        self.monotonicNowNanoseconds = monotonicNowNanoseconds
        let telemetry = CognitiveMicrocycleTelemetry.fresh(now: now())
        self.microcycleTelemetry = telemetry
        let configuration = Self.loadConfiguration(defaults: preferenceDefaults)
        let organismConfiguration = Self.organismConfigurationForLaunch(
            dataRoot: dataRoot,
            defaults: preferenceDefaults
        )
        let store: CognitiveSQLiteStore?
        do {
            store = try CognitiveSQLiteStore(dataRoot: dataRoot)
            self.cognitiveStoreOpeningFailure = nil
        } catch {
            store = nil
            self.cognitiveStoreOpeningFailure = "cognitive store open failed: \(error.localizedDescription)"
        }
        self.caringReceiptLog = CaringReceiptLog(dataRoot: dataRoot)
        self.cognitiveStore = store
        let attentionProjection = ResidentAttention()
        self.attentionProjection = attentionProjection
        let root = dataRoot
        let kernel = OrganismKernel(
            configuration: organismConfiguration,
            dependencies: OrganismDependencies(
                now: now,
                repair: { reading, parent in
                    try await FieldRepairPart(reading).read(root: root, parent: parent)
                }
            )
        )
        let growthProjection = GrowthWeekFace(dataRoot: root, engine: engine)
        self.substrate = CognitiveSubstrate(
            configuration: configuration,
            dependencies: CognitiveSubstrateDependencies(
                now: now,
                userName: { try NativeCognitionRuntime.resolveUserName(dataRoot: root) },
                attentionProjectionSink: { signals in
                    attentionProjection.replaceSubstrate(signals)
                },
                dynamics: {
                    let traits = try PersonaCompiler.compileProfile(dataRoot: root).traits
                    return .derived(warmth: traits.warmth, humor: traits.humor)
                },
                dreamThemes: { message, spent in
                    let memory = MemoryStore.resolvedOwner(dataRoot: root)
                    return await NativeCognitionRuntime.dreamThemes(
                        message: message, excluding: spent, dataRoot: root, now: now(),
                        isWarm: {
                            guard let runtime = await memory.embeddingRuntimeSnapshot() else { return false }
                            return runtime.effectiveBackend != ManagedEmbeddingProvider.failClosedBackend
                                && runtime.coreMLLoaded
                        },
                        embeddingEpoch: { try await memory.embeddingEpoch() },
                        embed: { try await memory.embedForDerivedContextWithEpoch($0) },
                        embedQuery: { try await memory.embedQueriesWithEpoch($0) })
                },
                embedTexts: { texts in
                    guard let batch = try await MemoryStore.resolvedOwner(dataRoot: root).embedIfWarmWithEpoch(texts) else { return nil }
                    return CognitiveEmbeddingBatch(epoch: batch.epoch.rawValue, vectors: batch.vectors)
                },
                passages: { await MemoryStore.resolvedOwner(dataRoot: root).passagesSeen(of: $0) },
                embeddingEpoch: { try await MemoryStore.resolvedOwner(dataRoot: root).warmEmbeddingEpoch() },
                embeddingsOff: {
                    await MemoryStore.resolvedOwner(dataRoot: root).embeddingRuntimeSnapshot()?.requestedBackend == ManagedEmbeddingProvider.mockBackend
                },
                trustedPeers: { peers in
                    guard !peers.isEmpty else { return [] }
                    let trust = PeerTrust.read(peers, dataRoot: root)
                    return Set(peers.filter { trust.ownerTrusts($0) })
                },
                carePersonAliases: {
                    try AgentContactIdentity(dataRoot: root, peers: AgentPeerStore(dataRoot: root).list()).aliases
                },
                surfaceIsPrivate: {
                    MemoryRecordDisclosurePolicy.localPrivateSurfaces.contains(
                        MemoryRecordDisclosurePolicy.canonicalSurface($0))
                },
                sinceGap: { from, to, _ in
                    await NativeCognitionRuntime.sinceGapItems(from: from, to: to, dataRoot: root)
                },
                decisions: {
                    do {
                        return CognitiveCueRead(try await ApprovalInbox(root: root)
                            .decisionsForREM())
                    } catch {
                        return CognitiveCueRead([:],
                            unreadable: ["""
                                Approval decisions unavailable: \(error.localizedDescription). Repair the approval store before reading proposal outcomes.
                                """])
                    }
                },
                remReplacements: {
                    let read = REMProposalStore(dataRoot: root).loadAllChecked()
                    guard read.unreadable.isEmpty else {
                        return CognitiveCueRead<[String: String]>([:], unreadable: read.unreadable)
                    }
                    var descriptions: [String: String] = [:]
                    for row in read.rows { descriptions[row.id] = REMReplacement.describe(row.replaced) }
                    return CognitiveCueRead(descriptions, unreadable: read.unreadable)
                },
                growthProjection: { await growthProjection.read($0) }
            ),
            store: store
        )
        self.organismKernel = kernel
        self.somaticSignalBus = SomaticSignalBus(
            configuration: organismConfiguration,
            observer: self.organismKernel
        )
    }

    deinit {
        sourceWakes.cancelObservations()
        rhythm.observation?.cancel()
        rhythm.refresh?.cancel()
        approvalLifecycleObservationTask?.cancel()
        pursuitObservationTask?.cancel()
        carriedExperienceObservationTask?.cancel()
        turnIdleObservationTask?.cancel()
        meetingsTask?.cancel()
        carriedSayTask?.cancel()
        pursuitRefreshTask?.cancel()
    }

    public func observe(_ event: CognitiveEvent) async {
        await observing?.value
        await take(event)
    }

    public func observeBeside(_ event: CognitiveEvent) {
        let earlier = observing
        observing = Task {
            await earlier?.value
            await take(event)
        }
    }

    private func take(_ event: CognitiveEvent) async {
        await bootstrap()
        let inherited = inheritNonLiveTurnKind(for: event)
        let admission = await substrate.ingestResident(inherited.event)
        var enriched = inherited.event
        for (key, value) in admission.semanticMetadata {
            enriched.metadata[key] = value
        }
        let somaticAccepted = await somaticSignalBus.observe(enriched) != nil
        if somaticAccepted, let dose = CognitiveSomaticSignals.ownOutcomeDose(enriched) {
            await organismKernel.admitHumanCause(agency: dose.agency, confidence: dose.confidence)
        }
        if let completedRunId = inherited.completedRunId {
            finishNonLiveTurn(runId: completedRunId)
        }
        guard admission.accepted || somaticAccepted else { return }
        if inherited.event.kind == .userMessageReceived || inherited.event.kind == .assistantTurnCompleted || inherited.event.kind == .providerFailure {
            sourceWakes.horizonDirty = true
        }
        if somaticAccepted {
            bodyReadOrder.write { cachedBodyRead = nil }
            await drainFeltResolutionsIntoSubstrate()
        }
        if admission.accepted {
            scheduleDirtyMicrocycle(reason: "event:\(inherited.event.kind.rawValue)")
        }
        if somaticAccepted { await rescheduleResidualRepairDeadline() }
        publishRuntimeChange(reason: "event:\(inherited.event.kind.rawValue)")
        if somaticAccepted {
            scheduleOrganismContinuityPersistence(
                reason: "event:\(inherited.event.kind.rawValue)"
            )
        }
    }

    func admitMotorConsequenceForResident(_ model: MotorActionReadModel, at: Date) async -> Bool {
        await bootstrap()
        guard let cognitiveStore else {
            deadlineLogger("motor consequence replay guard unavailable; resident observation skipped")
            return false
        }
        do {
            return try await cognitiveStore.admitMotorConsequence(model, at: at)
        } catch {
            deadlineLogger("motor consequence replay guard failed closed: \(error)")
            return false
        }
    }

    var cachedBodyRead: (read: OrganismBodyRead, at: Date)?
    let bodyReadOrder = LatestRead()
    var providerLifecycleEvidenceByCallID: [String: ProviderPathEvidence] = [:]
    static let providerLifecycleExpiry: TimeInterval = 45
    static let maximumProviderLifecycleEvidence = 32

    @discardableResult
    public func clearTransientState() async -> CognitiveTransientStateClearOutcome {
        let outcome = await clearTransientStateOnce()
        await syncBodyEpoch()
        return outcome
    }

    private func clearTransientStateOnce() async -> CognitiveTransientStateClearOutcome {
        await bootstrap()
        await enterDoor()
        defer { leaveDoor() }
        guard cognitiveStore != nil else {
            let detail = "cognitive persistent store unavailable"
            await substrate.recordReceipt(
                kind: "user.clear_transient_state_failed",
                payload: .object(["error": .string(detail)])
            )
            publishRuntimeChange(reason: "transient_clear:failed")
            return .persistenceFailed(detail)
        }
        let selfFileDeletionError: String?
        do {
            selfFileDeletionError = try await substrate.forgetMind()
            bootstrapFailure = nil
        } catch {
            scheduleDirtyMicrocycle(reason: "clear_failed")
            let detail = String(describing: error)
            await substrate.recordReceipt(
                kind: "user.clear_transient_state_failed",
                payload: .object(["error": .string(detail)])
            )
            publishRuntimeChange(reason: "transient_clear:failed")
            return .persistenceFailed(detail)
        }
        let readingError: String?
        do {
            let epoch = await substrate.forgettingEpochs().mind
            try await ExperienceStore.at(dataRoot).forgetReadings(before: epoch)
            readingError = nil
        } catch { readingError = error.localizedDescription }
        await substrate.establishCares()
        await organismKernel.clearTransientState()
        await syncBodyEpoch()
        await rescheduleCognitionMaintenanceDeadline()
        lastInjectedCapsule = nil
        lastInjectedBodyLine = nil
        lastInjectedBodyLineAt = nil
        let wasRestoreFrozen = organismRestoreFailedHard
        organismRestoreFailedHard = false
        let bodySaved = await persistOrganismContinuity(reason: "clear transient")
        if !bodySaved {
            organismRestoreFailedHard = wasRestoreFrozen
        }
        if selfFileDeletionError != nil || readingError != nil || !bodySaved {
            var detail = "The thought store was cleared."
            if let readingError { detail += " I couldn’t clear pending passages (\(readingError))." }
            if let selfFileDeletionError {
                detail += " mind/self.json could not be deleted (\(selfFileDeletionError))."
            }
            detail += bodySaved
                ? " Body state was cleared and saved."
                : " Body state was cleared in memory. Its previous state may return after a restart because the clear could not be saved."
            await substrate.recordReceipt(kind: "user.clear_transient_state_partial", payload: .object(["detail": .string(detail)]))
            publishRuntimeChange(reason: "transient_clear:partial")
            return .partiallyCleared(detail)
        }
        await substrate.recordReceipt(kind: "user.clear_transient_state")
        publishRuntimeChange(reason: "transient_clear:completed")
        return .cleared
    }

    public func setAblation(_ key: String, enabled: Bool) async throws {
        try await substrate.setAblation(key, enabled: enabled)
        publishRuntimeChange(reason: "experiment:ablation")
    }

    public func moveOwnCare(_ move: CognitiveCareMove) async throws -> CognitiveCareMove.Outcome? {
        await bootstrap()
        let result = try await substrate.moveOwnCare(move)
        guard result?.changed == true else { return result }
        scheduleDirtyMicrocycle(reason: "care_moved")
        publishRuntimeChange(reason: "care:moved")
        return result
    }

    public var liveTurnInFlight: Bool {
        ChatTurnSteering.hasOpenResidentTurn(dataRoot: dataRoot)
    }

    func liveTurnInFlight(besides session: String?) -> Bool {
        ChatTurnSteering.hasOpenResidentTurn(dataRoot: dataRoot, besides: session)
    }

}
