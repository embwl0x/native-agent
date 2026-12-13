import Foundation
import DeskCore
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `CognitiveSubstrate.swift` | Resident cognitive state, continuity, observation, maintenance and lifecycle |

public actor CognitiveSubstrate {
    var configuration: CognitiveConfiguration
    let dependencies: CognitiveSubstrateDependencies
    let store: CognitiveSQLiteStore?
    var conversationDataRoot: URL {
        store?.databaseURL.deletingLastPathComponent().deletingLastPathComponent() ?? defaultDataRoot()
    }
    var persistenceHealth: CognitivePersistenceHealth = .disabled
    var unsavedStages: Set<String> = []
    var persistenceRestored = false
    var forgettingInFlight = false
    var forgettingDiscarded: [(kind: String, id: UUID)] = []
    var residentRestoreIsAuthoritative = false
    var restoreInFlight = false
    var field = ContinuityField() {
        didSet { cachedTopicNovelty = nil }
    }
    var episodes: [UUID: CognitiveEpisodeReference] = [:]
    var schemaProposals: [UUID: CognitiveSchemaProposal] = [:]
    var cares: [UUID: CognitiveCare] = [:] {
        didSet { cachedTopicNovelty = nil }
    }
    var cachedTopicNovelty: (floorAt: Date, incomingAt: Date, unfamiliar: Double)?
    var careMigration: CognitiveCareMigration?
    var careRetiredMigration: JSONValue?
    var careVectors: [UUID: (text: String, epoch: String, vector: [Float])] = [:]
    var falsifierVectors: [UUID: (text: String, epoch: String, vector: [Float])] = [:]
    var carePersonAliases: [String: String] = [:]
    var carePeopleReadFailure: String?
    var selfKnowledge: CognitiveSelfKnowledge?
    var selfPersonLines: [String: String] = [:]
    var selfKnowledgeReadFailure: String?
    var developmentalTimeline: [UUID: CognitiveDevelopmentalTimelineEvent] = [:]
    var replayEvidenceIds: Set<String> = []
    var reflectionDispositionClaims: Set<UUID> = []
    var reflectionReceipts: [UUID: CognitiveReflectionReceipt] = [:]
    struct ReflectionReservation: Sendable, Equatable {
        var id: UUID
        var since: Date
    }
    var reflectionReservation: ReflectionReservation?
    var unsettledReflectionReservations: Set<UUID> = []
    static let reflectionInFlightMaximumAge: TimeInterval = 10 * 60
    var affect = CognitiveAffectState()
    var deferredTurns: [CognitiveDeferredTurnRecord] = []
    var caringRefusalRecorder: CaringRefusalRecording?
    var caringAppraisalGeneration: UInt64 = 0
    var mindEpoch: UInt64 = 0
    var mindClearedAt = Date.distantPast
    var bodyEpoch: UInt64 = 0
    var bodyEpochRevision: UInt64?
    var recentCaringEncounters: [CaringAppraisalRequest.RecentEncounter] = []
    var recentTurnsBySession: [String: [CaringAppraisalRequest.ContextTurn]] = [:]
    var disposition = CognitiveDisposition()
    var resolutionPatternNudgeDay: [String: String] = [:]
    var dreamDispositionNights: Set<String> = []
    var dreamIntegrations: [String: Task<Bool, Error>] = [:]
    var dispositionTransitions: [CognitiveDispositionTransition] = []
    var associationSuppressions: [CognitiveAssociationSuppression] = []
    var dispositionUndo: CognitiveUndoEntry?
    var ablations: [String: Bool] = [:]

    var dreamResidue: CognitiveDreamResidue?
    var dreamResidueClaims: Set<String> = []
    var unconfirmedDreamClaims: Set<String> = []
    var attentionLanding: AttentionLanding?
    var lastRefeltAt: [UUID: Date] = [:]
    var lastRefeltRecordAt: [String: Date] = [:]

    var dirtySince: Date?
    var dirtyRevision: UInt64 = 0
    var pendingVerificationEvictions: [(count: Int, sessionId: String?)] = []
    var verificationEvictionEpoch: UInt64 = 0
    var maintenanceRunInFlight: Bool { maintenanceTransitionDone != nil }

    var maintenanceCommitInFlight = false
    var microcycleWaiters: [ScopedWaiter] = []

    private var maintenanceTransitionDone: ScopedWaiter?
    var replayTransitionDone: ScopedWaiter?
    private var lifecycleHoldDone = ScopedWaiter()

    func waitForLifecycleHold() async {
        while restoreInFlight || forgettingInFlight {
            let done = lifecycleHoldDone
            await Task { await done.park() }.value
        }
    }

    func releaseLifecycleHold() {
        lifecycleHoldDone.resume()
        lifecycleHoldDone = ScopedWaiter()
    }

    func waitForMaintenanceTransition(includingReplay: Bool = false) async {
        while let done = maintenanceTransitionDone ?? (includingReplay ? replayTransitionDone : nil) {
            await Task { await done.park() }.value
        }
    }

    func beginMaintenanceTransition() {
        maintenanceTransitionDone = ScopedWaiter()
    }

    func endMaintenanceTransition() {
        maintenanceTransitionDone?.resume()
        maintenanceTransitionDone = nil
    }

    var lastUserPresenceAt: Date?
    var lastWarmPresenceAt: Date?
    var lastEmotionalConsolidationAt: Date?
    var verificationNodeMayExist = false
    static let verificationWorkspaceMaxAge: TimeInterval = 6 * 60 * 60

    func markDirty(at date: Date) {
        dirtySince = dirtySince ?? date
        dirtyRevision &+= 1
    }

    struct PendingCompletion: Sendable, Equatable {
        var nodeKey: String
        var recordedAt: Date
        var sessionId: String?
        var careID: UUID? = nil
    }
    var pendingCompletion: PendingCompletion?

    static let pendingCompletionMaxAge: TimeInterval = 10 * 60

    private var landingScores: [UUID: (score: Double, at: Date)] = [:]
    static let landingScoreCapacity = 256

    var capsulePresentationState = CognitiveCapsulePresentationState()
    static let soundRutTurnCounterCap = 10_000
    var capsulePresentationDirty = false

    func soundLandingScoreSnapshot() -> [UUID: Double] {
        landingScores.mapValues(\.score)
    }

    func stampLandingScore(_ score: Double, forNodeId id: UUID, at now: Date) {
        let bounded = (score).clampedSigned()
        if bounded == 0 {
            if landingScores[id] != nil { landingScores[id] = (0, now) }
            return
        }
        landingScores[id] = (bounded, now)
        pruneLandingScores()
    }

    private func pruneLandingScores() {
        let liveIds = Set(field.peekNodes().map(\.id))
        landingScores = landingScores.filter { liveIds.contains($0.key) }
        guard landingScores.count > Self.landingScoreCapacity else { return }
        let keep = landingScores
            .sorted { $0.value.at > $1.value.at }
            .prefix(Self.landingScoreCapacity)
        landingScores = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
    }

    private var dynamicsReadFailure: String?
    private var dynamicsSettledThisLaunch = false
    var dynamics: PersonalityDynamicsConfiguration {
        do {
            let current = try dependencies.dynamics()
            if dynamicsReadFailure != nil || !dynamicsSettledThisLaunch {
                dynamicsReadFailure = nil
                dynamicsSettledThisLaunch = true
                RepairOwed.settle(conversationDataRoot, operation: "persona.profile.dynamics",
                    evidence: .init(source: "memory/profile.json", id: "checked-read"))
            }
            return current
        } catch {
            let why = error.localizedDescription
            if dynamicsReadFailure != why {
                dynamicsReadFailure = why
                RepairOwed.owe(conversationDataRoot, id: "profile-dynamics:" + UUID().uuidString, kind: .run,
                    operation: "persona.profile.dynamics", owner: "memory/profile.json",
                    words: """
                        Personality dynamics source unavailable: \(why) Trait-dependent felt signals and voice echoes are unavailable. Fixed decay rates \
                        remain available. \(PersonaCompiler.profileRepairInstruction)
                        """,
                    lever: PersonaCompiler.profileRepairAction, nextCall: PersonaCompiler.profileRepairCall)
            }
            return .unavailable
        }
    }

    var userNameSettled = false
    var careEmbeddingSettled = false
    func oweUserNameRead(_ error: Error) {
        userNameSettled = false
        RepairOwed.owe(conversationDataRoot, id: "profile-name:" + UUID().uuidString, kind: .run,
            operation: "persona.profile.name", owner: "memory/profile.json",
            words: "The user's saved name is unavailable: \(error.localizedDescription). \(PersonaCompiler.profileRepairInstruction)",
            lever: PersonaCompiler.profileRepairAction, nextCall: PersonaCompiler.profileRepairCall)
    }

    func oweCareEmbedding(_ error: Error) {
        guard !(error is CancellationError) else { return }
        careEmbeddingSettled = false
        RepairOwed.owe(conversationDataRoot, id: "care-embedding:" + UUID().uuidString, kind: .run,
            operation: "cognition.cares.embedding", owner: "memory/embedding",
            words: "Care interpretation is unavailable because the resident embedder failed: \(error.localizedDescription)",
            tap: "Repair the embedding source in Settings → Memory before interpreting these cares again.")
    }

    func checkedUserName() -> String? {
        do {
            let name = try dependencies.userName().trimmingCharacters(in: .whitespacesAndNewlines)
            if !userNameSettled {
                userNameSettled = true
                RepairOwed.settle(conversationDataRoot, operation: "persona.profile.name", evidence: .init(source: "memory/profile.json", id: "checked-read"))
            }
            return name
        } catch { oweUserNameRead(error); return nil }
    }

    var userAddress: String {
        guard let name = checkedUserName() else { return "the user (saved name unavailable)" }
        return name.isEmpty ? "you" : name
    }
    public init(
        configuration: CognitiveConfiguration = .disabled,
        dependencies: CognitiveSubstrateDependencies = .live,
        store: CognitiveSQLiteStore? = nil
    ) {
        self.configuration = configuration
        self.dependencies = dependencies
        self.store = store
        if configuration.persistenceEnabled {
            if store == nil {
                self.persistenceHealth = CognitivePersistenceHealth(
                    status: .degraded,
                    writesBlocked: true,
                    failureStage: "store",
                    failureDetail: CognitivePersistenceError.storeUnavailable.description
                )
            } else {
                self.persistenceHealth = CognitivePersistenceHealth(status: .ready, writesBlocked: true)
            }
        }
    }

    public func configure(_ configuration: CognitiveConfiguration) async {
        await waitForMaintenanceTransition(includingReplay: true)
        self.configuration = configuration
        if !configuration.persistenceEnabled {
            persistenceHealth = .disabled
        } else if store == nil {
            persistenceHealth = CognitivePersistenceHealth(
                status: .degraded,
                writesBlocked: true,
                lastRestoreAttemptAt: persistenceHealth.lastRestoreAttemptAt,
                lastSuccessfulRestoreAt: persistenceHealth.lastSuccessfulRestoreAt,
                failureStage: "store",
                failureDetail: CognitivePersistenceError.storeUnavailable.description
            )
        } else if persistenceHealth.status == .disabled {
            persistenceHealth = CognitivePersistenceHealth(
                status: persistenceRestored ? .healthy : .ready, writesBlocked: !persistenceRestored)
        }
        if persistenceRestored { await restoreSelfKnowledge() }
        publishAttentionProjection(at: dependencies.now())
    }

    public func configurationSnapshot() async -> CognitiveConfiguration {
        configuration
    }

    public func snapshot() async -> CognitiveSubstrateSnapshot {
        let now = dependencies.now()
        let nodes = configuration.enabled
            ? field.snapshot(at: now, configuration: configuration)
            : []
        return CognitiveSubstrateSnapshot(
            generatedAt: now,
            enabled: configuration.enabled,
            maximumActiveNodes: configuration.maximumActiveNodes,
            nodes: nodes,
            persistenceHealth: persistenceHealth
        )
    }

    public func clearTransientState() async {
        await waitForMaintenanceTransition(includingReplay: true)
        clearResidentState()
    }

    func clearResidentState() {
        dirtyRevision &+= 1
        residentRestoreIsAuthoritative = true
        field.clear()
        attentionLanding = nil
        episodes.removeAll(keepingCapacity: false)
        schemaProposals.removeAll(keepingCapacity: false)
        cares.removeAll(keepingCapacity: false)
        careMigration = nil
        careRetiredMigration = nil
        careVectors.removeAll(keepingCapacity: false)
        falsifierVectors.removeAll(keepingCapacity: false)
        selfKnowledge = nil
        selfPersonLines = [:]
        selfKnowledgeReadFailure = nil
        developmentalTimeline.removeAll(keepingCapacity: false)
        replayEvidenceIds.removeAll(keepingCapacity: false)
        reflectionReceipts.removeAll(keepingCapacity: false)
        reflectionDispositionClaims.removeAll(keepingCapacity: false)
        reflectionReservation = nil
        unsettledReflectionReservations.removeAll()
        affect = CognitiveAffectState(updatedAt: dependencies.now())
        disposition = CognitiveDisposition()
        resolutionPatternNudgeDay.removeAll(keepingCapacity: false)
        dreamDispositionNights = []
        dispositionTransitions.removeAll(keepingCapacity: false)
        dispositionUndo = nil
        associationSuppressions.removeAll(keepingCapacity: false)
        dreamResidue = nil
        dreamResidueClaims = []
        unconfirmedDreamClaims = []
        lastRefeltAt.removeAll(keepingCapacity: false)
        lastRefeltRecordAt.removeAll(keepingCapacity: false)
        ablations.removeAll(keepingCapacity: false)
        verificationNodeMayExist = false
        pendingVerificationEvictions.removeAll(keepingCapacity: false)
        verificationEvictionEpoch &+= 1
        pendingCompletion = nil
        landingScores.removeAll(keepingCapacity: false)
        capsulePresentationState = CognitiveCapsulePresentationState()
        clearCaringState()
        capsulePresentationDirty = false
        dirtySince = nil
        lastUserPresenceAt = nil
        lastWarmPresenceAt = nil
        lastEmotionalConsolidationAt = nil
        publishAttentionProjection(at: dependencies.now())
    }

    public func forgetMind() async throws -> String? {
        guard let store else { throw CognitivePersistenceError.storeUnavailable }
        await waitForLifecycleHold()
        await waitForMaintenanceTransition(includingReplay: true)
        beginMaintenanceTransition()
        if maintenanceCommitInFlight {
            let done = ScopedWaiter()
            microcycleWaiters.append(done)
            await Task { await done.park() }.value
        } else {
            maintenanceCommitInFlight = true
        }
        forgettingInFlight = true
        forgettingDiscarded.removeAll()
        var supersededStages = unsavedStages.subtracting(["mind.self", "mind.self.read"])
        let cleared: Result<(epoch: UInt64, at: Date), Error>
        do {
            let repairs = try await ExperienceStore.at(conversationDataRoot).projection()
            for repair in repairs where RepairOwed.isOwed(repair)
                && RepairDebt(repair).owner == "cognition" {
                guard let operation = RepairDebt(repair).operation,
                      operation.hasPrefix("cognition.persist:") else { continue }
                let stage = String(operation.dropFirst("cognition.persist:".count))
                if stage != "mind.self", stage != "mind.self.read", stage != "clear" { supersededStages.insert(stage) }
            }
            let at = dependencies.now()
            cleared = .success((try await store.clear(at: at), at))
        } catch {
            cleared = .failure(error)
        }
        return try await settle { [supersededStages] in
            try await self.finishForgetting(cleared, supersededStages: supersededStages).get()
        }
    }

    private func finishForgetting(
        _ cleared: Result<(epoch: UInt64, at: Date), Error>, supersededStages: Set<String>
    ) async -> Result<String?, Error> {
        let committed: (epoch: UInt64, at: Date)
        switch cleared {
        case .success(let result): committed = result
        case .failure(let error):
            oweFailedClear(forgettingDiscarded, error: error)
            forgettingDiscarded.removeAll()
            markDirty(at: dependencies.now())
            endForgetting()
            return .failure(error)
        }
        let (epoch, clearedAt) = committed
        clearResidentState()
        mindEpoch = epoch
        mindClearedAt = clearedAt
        for stage in supersededStages {
            unsavedStages.remove(stage)
            RepairOwed.settle(conversationDataRoot, operation: "cognition.persist:" + stage,
                evidence: .init(source: "cognition/cognition.sqlite", id: "clear:mind:\(epoch)"))
        }
        RepairOwed.settle(conversationDataRoot, operation: "cognition.persist:clear",
            evidence: .init(source: "cognition/cognition.sqlite", id: "clear:mind:\(epoch)"))
        if configuration.persistenceEnabled {
            persistenceRestored = true
            persistenceHealth = CognitivePersistenceHealth(
                status: unsavedStages.isEmpty ? .healthy : .degraded, writesBlocked: false,
                lastRestoreAttemptAt: persistenceHealth.lastRestoreAttemptAt,
                lastSuccessfulRestoreAt: dependencies.now(),
                failureStage: unsavedStages.isEmpty ? nil : "unsaved",
                failureDetail: unsavedStages.isEmpty ? nil : "unsaved: " + unsavedStages.sorted().joined(separator: ", "))
        }
        let selfFileDeletionError: String?
        do {
            try await checkingPersistence("mind.self") {
                let path = CognitiveSelfKnowledge.path(conversationDataRoot)
                do { try FileManager.default.removeItem(at: path) }
                catch let error as CocoaError where error.isFileAbsent {}
                await notingPersistence("mind.self.read") { }
            }
            selfFileDeletionError = nil
        } catch {
            selfFileDeletionError = error.localizedDescription
        }
        endForgetting()
        forgettingDiscarded.removeAll()
        await saveResidentAfterForgetting()
        return .success(selfFileDeletionError)
    }

    private func endForgetting() {
        forgettingInFlight = false
        if microcycleWaiters.isEmpty { maintenanceCommitInFlight = false }
        else { microcycleWaiters.removeFirst().resume() }
        endMaintenanceTransition()
        releaseLifecycleHold()
    }

    private func saveResidentAfterForgetting() async {
        guard configuration.enabled, configuration.persistenceEnabled else { return }
        await notingPersistence("snapshot") { try await persistAffectAndNodes() }
    }


}

extension CognitiveSubstrate {
    public func observe(_ event: CognitiveEvent) async {
        await ingest(event)
    }
}
