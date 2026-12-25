import MindCore
import Foundation
import SenseCore
import NativeAgentCore
import DeskCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `NativeContextFlowRuntime.swift` | Association audience, checked admission, joined lifecycle, health events, drain, provenance, the asks each memory has served and the judged use of what was recalled |

enum AssociationAudience: Equatable, Sendable {
    case person
    case peer(String)

    init?(turn: Turn, session: String?, surface: ContextSurface, origin: ContextOriginClass) {
        if let id = PeerDataTaint.attestedPeerID(turn: turn) {
            if !turn.hasUntrustedSteering(requiringTrustedCaller: true) {
                self = .person
                return
            }
            let peer = "peer:" + id
            let steering = PeerDataTaint.carried(turn: turn, surface: surface.rawValue).sources
            let trust = PeerDataTaint.readTrust(turn.dataRoot, steering)
            guard steering.allSatisfy({ trust.principal($0) == peer }) else { return nil }
            self = .peer(peer)
        } else {
            guard origin != .untrusted, surface != .bridge, !turn.untrustedSteering,
                  !turn.steeringStamp().isEmpty || SessionConversation.kind(session, dataRoot: turn.dataRoot)?.isPersonConversation == true
            else { return nil }
            self = .person
        }
    }

    func permits(_ atom: ContextAtomDraft) -> Bool {
        guard case .peer(let peer) = self else { return true }
        guard let roots = atom.memoryRoots, !roots.isEmpty else { return false }
        return roots.allSatisfy { $0.through == [peer] }
    }
}

public actor NativeContextFlowRuntime: ContextTurnPreparing {
    let dataRoot: URL
    private let healthEvents = ContextHealthEvents()
    var coordinator: ContextPreparation? { didSet { healthEvents.signal() } }
    var memoryRuntime: MemoryStore?
    private let memoryPressureObserver: DispatchContextMemoryPressureObserver?
    private var residentWorkObservationTask: Task<Void, Never>?
    enum LifecycleOperation { case start, stop, reload }
    var lifecycle: (
        id: UUID, operation: LifecycleOperation,
        configuration: Result<NativeContextFlowConfiguration, NativeContextFlowStartupError>?, task: Task<Void, Never>
    )? { didSet { healthEvents.signal() } }
    private var personaPickerReconcile: (id: UUID, task: Task<Void, Never>)?
    private var personaPickerRequestRevision: UInt64 = 0
    var semanticQueryCache: [String: ContextQueryEmbeddingValue] = [:]
    var semanticQueryCacheOrder: [String] = []
    static let maximumConcurrentSemanticQueries = 8
    static let retiredSemanticQueryCause = "memory search stopped before the query embedded"
    var semanticQueryTickets: [String: ContextQueryEmbeddingTicket] = [:]
    var semanticQueryTasks: [UUID: Task<Void, Never>] = [:]
    var semanticQueryEpoch: UInt64 = 0
    private var startupFailure: String?
    private let memoryProvenanceIndex: MemoryAtomRecordIndex
    let livedStories = LivedMomentContext.Stories()

    public init(dataRoot: URL = PersistenceCore.defaultDataRoot()) {
        self.dataRoot = dataRoot.standardizedFileURL
        self.memoryPressureObserver = dataRoot.standardizedFileURL
            == PersistenceCore.defaultDataRoot().standardizedFileURL
            ? DispatchContextMemoryPressureObserver()
            : nil
        self.memoryProvenanceIndex = MemoryAtomRecordIndex()
    }

    private var usesLiveAppBody: Bool {
        dataRoot == PersistenceCore.defaultDataRoot().standardizedFileURL
    }

    public func start() async {
        await transition(.start)
    }

    private func transition(_ operation: LifecycleOperation) async {
        let configuration = operation == .reload ? resolvedConfiguration() : nil
        if let lifecycle, lifecycle.operation == operation, lifecycle.configuration == configuration {
            return await lifecycle.task.value
        }
        if lifecycle == nil, operation == .start, coordinator != nil { return }
        let predecessor = lifecycle?.task
        let id = UUID()
        let task = Task {
            await predecessor?.value
            if operation != .start { await performStop() }
            if operation != .stop, coordinator == nil {
                await performStartup(configuration: configuration ?? resolvedConfiguration())
            }
            if lifecycle?.id == id { lifecycle = nil }
        }
        lifecycle = (id, operation, configuration, task)
        await task.value
    }

    private func performStartup(configuration: Result<NativeContextFlowConfiguration, NativeContextFlowStartupError>) async {
        startupFailure = nil
        do {
            let configuration = try configuration.get()
            guard configuration.mode != .off else {
                nativeLog("[context-flow] disabled until onboarding or explicit enablement")
                return
            }
            let memory = MemoryStore.resolvedOwner(dataRoot: dataRoot)
            guard try await memory.embeddingEpoch() != nil else {
                throw MemoryV2Error.storageUnavailable
            }
            let store = try ContextSQLiteStore(dataRoot: dataRoot)
            let arena = ContextArena(healthEvents: healthEvents)
            let provider = PersonaContextFlowProvider(dataRoot: dataRoot)
            let coordinator = ContextPreparation(
                mode: configuration.mode,
                store: store,
                arena: arena,
                mirrorProvider: provider,
                compiledProjectionProviders: [MemoryContext(
                    memory: memory,
                    provenanceIndex: memoryProvenanceIndex,
                    dataRoot: dataRoot
                ),
                LivedMomentContext(stories: livedStories, memory: memory, dataRoot: dataRoot),
                ResidentWorkContext(dataRoot: dataRoot),
                KnowledgeGraphContext(dataRoot: dataRoot),
                StudioContext(dataRoot: dataRoot),
                UnreadSenseNews()]
            )
            memoryRuntime = memory
            self.coordinator = coordinator
            await startResidentWorkObservationIfNeeded()
            if usesLiveAppBody {
                await ContextFlowInvalidationRelay.shared.set(coordinator)
            }
            installMemoryPressureSource()
            await coordinator.start()
            let health = await coordinator.health()
            nativeLog(
                "[context-flow] started mode=%@ generation=%lld sources=%d",
                configuration.mode.rawValue,
                health.activeArenaGenerationID ?? 0,
                health.registeredSourceCount
            )
        } catch {
            if usesLiveAppBody {
                await ContextFlowInvalidationRelay.shared.set(nil)
            }
            coordinator = nil
            memoryRuntime = nil
            startupFailure = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            await memoryPressureObserver?.stop()
            residentWorkObservationTask?.cancel()
            await residentWorkObservationTask?.value
            residentWorkObservationTask = nil
            nativeLog("[context-flow] start failed closed: %@", String(describing: error))
        }
    }

    public func stop() async {
        await transition(.stop)
    }

    private func performStop() async {
        semanticQueryEpoch &+= 1
        let picker = personaPickerReconcile?.task
        picker?.cancel()
        let observation = residentWorkObservationTask
        observation?.cancel()
        let queries = Array(semanticQueryTasks.values)
        queries.forEach { $0.cancel() }
        semanticQueryTickets.values.forEach { $0.fail(Self.retiredSemanticQueryCause) }
        semanticQueryTickets.removeAll()
        semanticQueryCache.removeAll()
        semanticQueryCacheOrder.removeAll()
        async let pressureStop: Void? = memoryPressureObserver?.stop()
        if usesLiveAppBody {
            await ContextFlowInvalidationRelay.shared.set(nil)
        }
        await coordinator?.stop()
        _ = await pressureStop
        await picker?.value
        await observation?.value
        for query in queries { await query.value }
        personaPickerReconcile = nil
        residentWorkObservationTask = nil
        coordinator = nil
        memoryRuntime = nil
    }

    public func reloadConfiguration() async {
        await transition(.reload)
    }

    @discardableResult
    public func setMode(_ mode: ContextFlowMode) async -> NativeContextFlowModeStatus {
        UserDefaults.standard.set(
            mode.rawValue,
            forKey: NativeContextFlowConfiguration.modeDefaultsKey
        )
        await reloadConfiguration()
        return await modeStatus()
    }

    public func modeStatus() async -> NativeContextFlowModeStatus {
        do {
            let mode = try await contextFlowMode()
            let unavailableReason = mode == .active && (coordinator == nil || lifecycle != nil)
                ? startupFailure ?? "Context Flow is not ready."
                : nil
            return NativeContextFlowModeStatus(effectiveMode: mode, unavailableReason: unavailableReason)
        } catch {
            return NativeContextFlowModeStatus(effectiveMode: nil, unavailableReason: error.localizedDescription)
        }
    }

    public func prepareForSleep() async {
        guard let coordinator else { return }
        _ = try? await coordinator.applyMemoryPressure(.warning)
    }

    public func reconcileAfterWake() async {
        if coordinator == nil {
            await start()
        }
        await coordinator?.reconcileAfterWake()
    }

    public func personaPickerDidChange() async {
        await requestPersonaPickerReconcile()?.value
    }

    @discardableResult
    private func requestPersonaPickerReconcile() -> Task<Void, Never>? {
        guard lifecycle == nil, coordinator != nil else { return nil }
        personaPickerRequestRevision &+= 1
        if let personaPickerReconcile { return personaPickerReconcile.task }
        let id = UUID()
        let epoch = semanticQueryEpoch
        let task = Task {
            var revision: UInt64
            repeat {
                revision = personaPickerRequestRevision
                await reconcilePersonaPickerIfNeeded(epoch: epoch)
            } while epoch == semanticQueryEpoch && !Task.isCancelled
                && revision != personaPickerRequestRevision
            if personaPickerReconcile?.id == id { personaPickerReconcile = nil }
        }
        personaPickerReconcile = (id, task)
        return task
    }

    private func reconcilePersonaPickerIfNeeded(epoch: UInt64) async {
        guard epoch == semanticQueryEpoch, !Task.isCancelled, let coordinator else { return }
        let lease = try? await coordinator.acquireSnapshot()
        let chatKernels = lease?.snapshot.requiredDocumentMirrors.compactMap {
            $0.kernel(for: ContextSurfaceVariant(rawValue: ContextSurface.chat.rawValue))
        } ?? []
        let selectionPublished = chatKernels.count == 1
            && chatKernels[0].requestedPersonaOverride == PersonaSelection.current().trimmedNonEmpty
        lease?.release()
        guard epoch == semanticQueryEpoch, self.coordinator === coordinator,
              !Task.isCancelled else { return }
        guard !selectionPublished else { return }
        _ = await coordinator.reconcileSourceChanges([DerivedSourceChange(
            namespace: "persona-picker",
            stableID: "chat",
            operation: .reconcile,
            reason: "chat_persona_picker_changed"
        )])
    }

    public func health() async -> ContextFlowCoordinatorHealth? {
        guard case .success = resolvedConfiguration() else { return nil }
        guard lifecycle == nil else { return nil }
        return await coordinator?.health()
    }

    public func observatoryHealthState() async -> ContextFlowObservatoryHealthState {
        await lifecycle?.task.value
        guard case .success(let configuration) = resolvedConfiguration() else { return .unavailable }
        if let coordinator {
            return .health(await coordinator.health())
        }
        if startupFailure != nil { return .unavailable }
        return configuration.mode == .off ? .off : .unavailable
    }

    public nonisolated func healthChanges() -> AsyncStream<Void> { healthEvents.changes() }

    public func contextFlowMode() async throws -> ContextFlowMode {
        let configuration = try resolvedConfiguration().get()
        if lifecycle == nil, let coordinator { return await coordinator.mode }
        return configuration.mode
    }

    func resolvedConfiguration() -> Result<NativeContextFlowConfiguration, NativeContextFlowStartupError> {
        do { return .success(try NativeContextFlowConfiguration.resolve(dataRoot: dataRoot)) }
        catch let error as NativeContextFlowStartupError { return .failure(error) }
        catch { return .failure(NativeContextFlowStartupError(detail: error.localizedDescription)) }
    }

    public func standReady(_ request: ContextTurnRequest) async {
        await lifecycle?.task.value
        await coordinator?.standReady(request)
    }

    public func prepareContextTurn(_ request: ContextTurnRequest, turn: Turn) async throws -> ContextPreparedTurn {
        _ = try resolvedConfiguration().get()
        await start()
        requestPersonaPickerReconcile()
        guard let coordinator else {
            if let startupFailure { throw NativeContextFlowStartupError(detail: startupFailure) }
            throw ContextTurnPreparationError.coordinatorNotStarted
        }
        let graph = KnowledgeGraphContext(dataRoot: dataRoot)
        let associationReader: ContextPreparation.AssociationReader?
        if let memoryRuntime, request.associationsEnabled, request.allowedPrivacy.contains(.localPrivate), KnowledgeGraphContext.surfaces.contains(request.surface),
           let audience = AssociationAudience(turn: turn, session: request.sessionID, surface: request.surface, origin: request.origin) {
            associationReader = { ids, generation, need in
                let verified = try await graph.verifiedRecords(ids, in: generation, need: need, audience: audience, memory: memoryRuntime)
                return (verified, audience == .person)
            }
        } else { associationReader = nil }
        var request = request
        request.served = await served(for: request, turn: turn)
        let prepared = try await coordinator.prepareTurn(request, associationReader: associationReader)
        guard prepared.mirror.personaID.rawValue == PersonaSelection.active else {
            throw ContextTurnPreparationError.personaSelectionUnavailable
        }
        attachMemoryProvenance(to: prepared, surface: request.surface.rawValue, turn: turn)
        return prepared
    }

    private func served(for request: ContextTurnRequest, turn: Turn) async -> ServedAsks.Near {
        guard request.memoryRecallEnabled, !request.pointsBack, let asked = request.queryEmbedding, let vector = asked.ask,
              let audience = Met.audience(of: turn, surface: request.surface.rawValue) else { return ServedAsks.Near() }
        do {
            return try await ExperienceStore.at(dataRoot).served(.init(audience: audience, epoch: asked.modelFingerprint))
                .near(vector, besides: turn.id, sameAsk: ContextSelectionConfiguration().sameAskMark(forModel: asked.modelID))
        } catch {
            if !(error is CancellationError) {
                TurnTraceBus.fireFromContext(kind: "meeting.unavailable", payload: .object(["reason": .string(error.localizedDescription)]), turn: turn)
            }
            return ServedAsks.Near()
        }
    }

    private func attachMemoryProvenance(
        to prepared: ContextPreparedTurn,
        surface: String,
        turn: Turn
    ) {
        let resolution = NativeContextMemoryProvenance.attach(to: prepared)
        if resolution.unresolvedMemoryAtomCount > 0 {
            nativeLog(
                "[context-flow] memory provenance MISS: resolved %d of %d packet memory atoms, index size %d",
                resolution.resolvedMemoryAtomCount,
                resolution.requestedMemoryAtomCount,
                memoryProvenanceIndex.count
            )
            TurnTraceBus.fireFromContext(
                kind: "context.memory_provenance_miss",
                surface: surface,
                payload: .object([
                    "schema": .string("context.memory_provenance_miss.v1"),
                    "requestedMemoryAtomCount": .int(Int64(resolution.requestedMemoryAtomCount)),
                    "resolvedMemoryAtomCount": .int(Int64(resolution.resolvedMemoryAtomCount)),
                    "unresolvedMemoryAtomCount": .int(Int64(resolution.unresolvedMemoryAtomCount)),
                    "provenanceIndexCount": .int(Int64(memoryProvenanceIndex.count)),
                ]), turn: turn
            )
        }
    }

    private func installMemoryPressureSource() {
        memoryPressureObserver?.start { [weak self] pressure in
            await self?.applyObservedMemoryPressure(pressure)
        }
    }

    private func applyObservedMemoryPressure(_ pressure: ContextArenaPressure) async {
        guard lifecycle == nil, let coordinator else { return }
        _ = try? await coordinator.applyMemoryPressure(pressure)
    }

    nonisolated static func memoryPressureLevel(
        hasCritical: Bool,
        hasWarning: Bool
    ) -> ContextArenaPressure {
        if hasCritical { return .critical }
        if hasWarning { return .warning }
        return .normal
    }

    private func startResidentWorkObservationIfNeeded() async {
        guard residentWorkObservationTask == nil else { return }
        let epoch = semanticQueryEpoch
        let observation = makeResidentWorkObservation()
        await observation.waitUntilArmed()
        guard epoch == semanticQueryEpoch, coordinator != nil,
              !Task.isCancelled else { observation.cancel(); return }
        residentWorkObservationTask = Task { [weak self] in
            guard let self else { observation.cancel(); return }
            await self.observeResidentWorkChanges(observation, epoch: epoch)
        }
    }

    private func observeResidentWorkChanges(_ initial: FileChangeEvents, epoch: UInt64) async {
        var observation = initial
        defer { observation.cancel() }
        while !Task.isCancelled {
            let changed = await waitForResidentWorkChange(observation)
            observation.cancel()
            guard changed, epoch == semanticQueryEpoch, !Task.isCancelled else { return }

            observation = makeResidentWorkObservation()
            await observation.waitUntilArmed()
            guard epoch == semanticQueryEpoch, !Task.isCancelled, let coordinator else { return }
            await coordinator.sourceDidChange(DerivedSourceChange(
                namespace: "resident-work",
                stableID: "canonical",
                operation: .reconcile,
                reason: "resident_work_file_changed"
            ))
        }
    }

    private func waitForResidentWorkChange(_ observation: FileChangeEvents) async -> Bool {
        await withTaskCancellationHandler {
            for await _ in observation.stream {
                return !Task.isCancelled
            }
            return false
        } onCancel: {
            observation.cancel()
        }
    }

    private func makeResidentWorkObservation() -> FileChangeEvents {
        FileChangeEvents(paths: [dataRoot.appendingPathComponent("desk", isDirectory: true).appendingPathComponent("desk_ops.jsonl")]
            + MakeStudio(dataRoot: dataRoot).filmFolders, emitInitial: false)
    }
}

extension NativeContextFlowRuntime {
    func stillShown(_ memories: [RecalledMemory], surface: String) async throws -> [ContextAtomID: String] {
        await lifecycle?.task.value
        guard let coordinator else { return [:] }
        return try await coordinator.stillShown(memories, on: ContextSurface(rawValue: surface)).words
    }

    func recordRecallUse(_ use: RecalledUse, surface: String, sessionID: String, momentID: String, turnID: String?) async throws {
        await lifecycle?.task.value
        guard let coordinator else {
            guard try await contextFlowMode() == .off else { throw ContextFlowStoreError.generationNotFound(0) }
            return
        }
        guard let standing = try await coordinator.recordRecallUse(use, on: ContextSurface(rawValue: surface), sessionID: sessionID,
                                                                   evidenceID: "moment:" + momentID), let turnID else { return }
        let mark = ContextSelectionConfiguration().sameAskMark(forModel: await memoryRuntime?.embeddingRuntimeSnapshot()?.modelId)
        try await ExperienceStore.at(dataRoot).serve(standing.leaned.map(\.id.rawValue),
            passed: standing.unused.map { ($0.id.rawValue, $0.reading, $0.strength) }, for: turnID, sameAsk: mark)
    }

    public nonisolated func memoryRecordAtomID(forRecordID recordID: String) -> ContextAtomID? {
        memoryProvenanceIndex.atomID(forRecordID: recordID)
    }
}
