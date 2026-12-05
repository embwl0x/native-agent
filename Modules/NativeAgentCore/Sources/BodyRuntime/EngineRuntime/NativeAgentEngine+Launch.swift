import SenseCore
import MacNerves
import Foundation
import Dispatch
import MindCore
import OSLog
import DeskCore
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import Darwin
import NativeAgentShared
// Blueprint: | `NativeAgentEngine+Launch.swift` | Ordered process admission, resident startup and launch reconciliation |

private struct EngineDerivedStateInvalidationSink: DerivedStateInvalidationSink {
    let dataRoot: URL
    let writeMemorySnapshot: @Sendable () async -> Void

    func sourceDidChange(_ changes: [DerivedSourceChange]) async {
        let memoryPath = dataRoot.appendingPathComponent("memory/memory.sqlite").standardizedFileURL.path
        if changes.contains(where: {
            $0.namespace == "memory-v2" && $0.canonicalLocator == memoryPath
        }) {
            await writeMemorySnapshot()
        }
        let contactsPath = dataRoot.appendingPathComponent("agents/peers.json").standardizedFileURL.path
        if changes.contains(where: {
            $0.namespace == "agent-trust" && $0.operation == .reconcile && $0.canonicalLocator == contactsPath
        }) {
            // Contact writes already announce this edge; an observed credential-only mismatch reaches both memory projections here too.
            NotificationCenter.default.post(AgentPeerStore.TrustDidChange(fileURL: nil))
        }
        await DerivedPersonaPinInvalidationSink(dataRoot: dataRoot).sourceDidChange(changes)
    }
}

extension NativeAgentEngine {
    @MainActor public var activityWatch: ActivityWatchController { ports.backgroundWork.activityWatch }
    @MainActor private(set) static var launchTasks: [UUID: Task<Void, Never>] = [:]
    @MainActor private static var launchStopped = false
    @MainActor private static var residentsStarted = false
    @MainActor private static var runtimeObservationsInstalled = false

    @MainActor
    static func retainLaunchWork(_ operation: @escaping @Sendable () async -> Void) {
        guard !launchStopped, !Task.isCancelled else { return }
        let id = UUID()
        launchTasks[id] = Task.detached(priority: .utility) {
            if !Task.isCancelled { await operation() }
            await retireLaunchWork(id)
        }
    }

    @MainActor private static func retireLaunchWork(_ id: UUID) { launchTasks.removeValue(forKey: id) }

    @MainActor
    public static func stopLaunchWork() {
        launchStopped = true // Close admission synchronously, before any drain suspends.
        if residentsStarted { live.bodyField?.closeFrontEvents() }
        for task in launchTasks.values { task.cancel() }
        DoctorFacade.disarmFirstTurnRefresh()
    }

    public static func prepareProcessFileLimit() {
        var files = rlimit()
        if getrlimit(RLIMIT_NOFILE, &files) == 0, files.rlim_cur < 10_240 {
            files.rlim_cur = min(files.rlim_max, 10_240)
            _ = setrlimit(RLIMIT_NOFILE, &files)
        }
    }

    @MainActor
    public static func installRuntimeObservationsAtLaunch(dataRoot: URL) {
        guard !launchStopped, !runtimeObservationsInstalled else { return }
        runtimeObservationsInstalled = true
        let crashLog = BodyReport.crashBreadcrumbs(dataRoot)
        do {
            try FileManager.default.createDirectory(at: crashLog.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            BodyReport.installCrashBreadcrumbs(path: crashLog.path)
        } catch {
            ModuleLog.app("[crash-breadcrumbs] unavailable: %@", error.localizedDescription)
        }
        BackgroundLoopLifetimes.shared.receiveOrganPulses()
        // Input Monitoring is asked once, on the first-run permission card's walk with every other grant; Trust and the Desk's night row say
        // when it is still off. No second card is raised here.
    }

    public static func validateProvidersAtLaunch() {
        signal(SIGPIPE, SIG_IGN)
    }

    @MainActor
    public static func prepareStateAtLaunch(
        dataRoot: URL, currentVersion: String, resources: URL?,
        publicReleaseUnavailable: @MainActor @Sendable (String) async -> Void,
        backupRestoreUnavailable: @MainActor @Sendable (String) async -> Void,
        confirmMissingRoots: @MainActor @Sendable ([String]) async -> Bool
    ) async -> Bool {
        if case .failed(let error) = await Task.detached(priority: .userInitiated, operation: {
            InstallPaths.preparePublicReleaseDataRootIfNeeded()
        }).value {
            await publicReleaseUnavailable(error)
            return false
        }
        do {
            let restored = try await Task.detached(priority: .userInitiated) {
                try await TrustBackupPersistence.resumeStagedBackupRestoreAtLaunch(dataRoot: dataRoot)
            }.value
            for note in restored?.notCarried ?? [] { ModuleLog.app("[backup-restore] %@", note) }
        } catch {
            await backupRestoreUnavailable(error.localizedDescription)
            return false
        }
        if !InstallPaths.isPublicReleaseBundle {
            let missing = await Task.detached { PersistenceCore.missingLaunchRoots(dataRoot: dataRoot) }.value
            if !missing.isEmpty, !(await confirmMissingRoots(missing)) { return false }
        }
        // This root's life begins at launch, not at whichever owner first reads it: a phone message older than its birth is another life's.
        do { _ = try DataRootLife.current(in: dataRoot) } catch { ModuleLog.app("[life] %@", error.localizedDescription) }
        do {
            try await Task.detached {
                let directory = dataRoot.appendingPathComponent("skills/runs", isDirectory: true)
                let paths: [URL]
                do { paths = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) }
                catch CocoaError.fileReadNoSuchFile { return }
                for path in paths where path.lastPathComponent.range(of: "^run-[0-9a-f]{8}\\.claimed$", options: .regularExpression) != nil {
                    try FileManager.default.moveItem(at: path, to: path.deletingPathExtension().appendingPathExtension("json"))
                }
            }.value
        } catch {
            ModuleLog.app("[runs] Saved-run recovery unavailable: %@", error.localizedDescription)
        }
        do {
            let recovered = try await MacControlOperationStore(dataRoot: dataRoot).recoverInterruptedOperations()
            ModuleLog.app("[mac-control] startup recovered interrupted operations: %d", recovered)
        } catch {
            ModuleLog.app("[mac-control] Mac actions unavailable after recovery failure; app will start: %@", error.localizedDescription)
        }
        // Recover before ingress; each failure refuses only its owner’s effects so unrelated surfaces can start.
        var strandedBrowserOperations: Int?
        do {
            strandedBrowserOperations = try await SwiftNativeBrowserClient.defaultClient(dataRoot: dataRoot)
                .executeBrowserOperation(.recoverStrandedRunning).recoveredCount
        } catch {
            ModuleLog.app("[browser] Browser actions unavailable after recovery failure; app will start: %@", error.localizedDescription)
        }
        await withTaskGroup(of: Void.self) { group in
            group.addTask(priority: .utility) { await installBundledParts(dataRoot: dataRoot, resources: resources) }
            group.addTask(priority: .utility) {
                let build = NativeAgentBuildIdentity.current
                do { try build.writeLaunchStamp(root: dataRoot) }
                catch { ModuleLog.app("[launch] Could not record app start time: %@", error.localizedDescription) }
                do { try await AppRelaunch.advanceReceiptAtLaunch(dataRoot: dataRoot, build: build) }
                catch { ModuleLog.app("[launch] Could not advance the launch receipt: %@", error.localizedDescription) }
                do {
                    _ = try NativeAgentWorkspaceRoot.prepare(dataRoot: dataRoot)
                    ModuleLog.app("[workspace] canonical work root ready")
                } catch { ModuleLog.app("[workspace] canonical work root unavailable: %@", error.localizedDescription) }
                ChatUpdateNote.recordLaunchAtStartup(dataRoot: dataRoot, currentVersion: currentVersion, resources: resources)
            }
        }
        _ = await Task.detached(priority: .userInitiated) { NativeAgentEngine.live }.value
        if let strandedBrowserOperations {
            OrganPulse.record("launch.browser_stranded", found: strandedBrowserOperations,
                note: "\(strandedBrowserOperations) closed as outcome unknown before ingress")
        }
        return true
    }

    public static func installActionLabelsAtLaunch() {
        let actions: [AppAction]
        do { actions = try AppActions.seedActions }
        catch {
            let root = PersistenceCore.defaultDataRoot()
            RepairOwed.owe(root, id: "action-labels:" + UUID().uuidString.lowercased(), kind: .run,
                operation: "actions.labels", owner: "Action declarations",
                words: "Action labels were not installed: \(error.localizedDescription). Repair the declaration and relaunch.")
            return
        }
        let labels = actions.flatMap { action in
            [(action.id, action.label)] + (action.isFold && action.label != action.tool ? [(action.tool, action.label)] : [])
        }
        ToolActivityPresentation.installActionLabels(
            Dictionary(labels, uniquingKeysWith: { first, _ in first }))
    }

    @MainActor
    public static func startContextFlowAtLaunch(dataRoot: URL) {
        retainLaunchWork {
            await installDerivedStateInvalidationAtLaunch(dataRoot: dataRoot) {
                await NativeAgentEngine.liveDeviceSync.engine.writeSnapshots(includeMemories: true)
            }
            guard !Task.isCancelled else { return }
            await NativeAgentEngine.live.contextFlow.start()
            if Task.isCancelled { await NativeAgentEngine.live.contextFlow.stop() }
        }
    }

    @MainActor
    public static func reconcileSpeechPermissionAtLaunch(dataRoot: URL) {
        retainLaunchWork {
            await retireSystemPermissionCardIfGranted(dataRoot: dataRoot)
        }
    }

    @MainActor
    public static func startResidentWorkAtLaunch(
        dataRoot: URL, embeddingDescriptorURL: URL?,
        storageUnavailable: @escaping @MainActor @Sendable () -> Void,
        resumeMacTurn: @escaping @Sendable (TurnCheckpoint, TurnContinuationRuntime) async throws -> Void,
        approvals: ApprovalExecution
    ) {
        guard !launchStopped, !residentsStarted, !Task.isCancelled,
              SwiftNativeMemoryV2.usesDefaultDataRoot(dataRoot) else { return }
        residentsStarted = true
        // The agent's body observes every door's turn even when no conversation window is mounted.
        OtherDoorTurns.shared.start(NativeAgentEngine.live.faceActs.chat)
        let engine = NativeAgentEngine.live
        retainLaunchWork { await engine.bodyField?.start(engine.dataRoot, chrome: engine.chrome) }
        retainLaunchWork { await NativeAgentEngine.live.connectors.observe() }
        retainLaunchWork { await NativeAgentEngine.live.observeDiagnosticsLivingStatus() }
        retainLaunchWork {
            await NativeAgentEngine.live.chrome.observeBrowserLaunches()
            guard !Task.isCancelled else { return }
            await NativeAgentEngine.live.chrome.reconcilePolicy(context: MacOperationContext(dataRoot: dataRoot))
        }
        retainLaunchWork { _ = await reconcileMemoryAtLaunch(dataRoot: dataRoot, storageUnavailable: storageUnavailable) }
        retainLaunchWork { await SwiftNativeMemoryIndexer.reconcileAtLaunch(dataRoot: dataRoot) }
        // Bring up owners independently so one blocked store cannot hold siblings or the native launch callback.
        retainLaunchWork {
            do {
                _ = try EmbeddingModelDownload.configuredDescriptor(at: embeddingDescriptorURL)
                await SwiftNativeMemoryV2.shared.reconcileEmbeddingEpochAtLaunch()
            } catch {
                let detail = "Memory model bring-up unavailable: \(error.localizedDescription)"
                ModuleLog.app("[embedding-download] %@", detail)
                await DoctorReadout.recordReadings([CheckResult(source: "embedding-download.json",
                    id: "launch.embeddings", title: "Memory model bring-up", status: "fail", detail: detail)], dataRoot: dataRoot)
            }
        }
        // Deliver callbacks owed before relaunch without waiting for a task read.
        retainLaunchWork { await NativeAgentEngine.live.agents.tasks.redeliverOwedCallbacks() }
        // A job a relaunch left working resumes through its door or ends stopped, so none waits on a flight that is gone. Its doors are open first.
        retainLaunchWork {
            let jobs = engine.agentJobs
            await AgentJobs.resume(service: jobs, register: AppToolExecutor.jobRegistrar(dataRoot: jobs.dataRoot))
        }
        retainLaunchWork { await reconcileTranscriptsAtLaunch(dataRoot: dataRoot) }
        retainLaunchWork { _ = await ChatHistoryIndex.shared(dataRoot: dataRoot).absorbAll() }
        // Read the user’s login PATH at launch so later callers do not wait.
        retainLaunchWork { _ = AgentHostCommandLines.loginEnvironment }
        retainLaunchWork {
            guard !Task.isCancelled else { return }
            _ = await AgentDiscoverySession.shared.candidates(refresh: true, probe: false, dataRoot: dataRoot)
        }
        retainLaunchWork {
            guard !Task.isCancelled else { return }
            await startBackgroundWorkAtLaunch(
                engine: engine,
                makeLoops: {
                    _ = NativeAgentEngine.live
                    guard !Task.isCancelled else { return nil }
                    let loops = assembleAllLoops()
                    guard !Task.isCancelled else { return nil }
                    await retainLaunchWork {
                        await engine.connectors.eventKitObservationArmed.park()
                        guard !Task.isCancelled else { return }
                        await engine.mind?.bodyIsUp()
                    }
                    return loops
                },
                resume: { checkpoint in
                    try await makeTurnContinuationRuntime(dataRoot: dataRoot)
                        .resumeAtLaunch(checkpoint, resumeMacTurn: resumeMacTurn)
                })
        }
        DoctorFacade.armFirstTurnRefresh {
            await makeAutoDoctorLoop(freshMeasurement: true).tickOutcome()
        }
        retainLaunchWork {
            await configureMemoryPromotionAtLaunch(dataRoot: dataRoot,
                makeLLMClient: { makeSharedLLMClient(dataRoot: dataRoot) })
        }
        retainLaunchWork {
            do {
                let records = try await ApprovalExecution.resolvedApprovalsForReconciliation(dataRoot: dataRoot)
                guard !Task.isCancelled else { return }
                let executions = try await approvals.reconcileUnappliedApprovalExecutions(dataRoot: dataRoot, records: records)
                guard !Task.isCancelled else { return }
                await RepairOwed.settle(dataRoot, operation: "approval.reconcile",
                    evidence: .init(source: "workflows/approvals/requests.json", id: "checked reconciliation scan")).value
                OrganPulse.record("launch.approval_executions", found: executions, note: "\(executions) re-run")
            } catch is CancellationError {
                // Quit cancelled a lock wait: a stop, not a broken approval store.
                return
            } catch {
                await RepairOwed.owe(dataRoot, id: "approval.reconcile", kind: .run,
                    operation: "approval.reconcile", owner: "Approval reconciliation",
                    words: error.localizedDescription,
                    lever: "Repair the approval store or reconciliation cursor, then restart to reconcile the retained decisions.").value
            }
            await retainLaunchWork {
                await MemoryApprovalTransactions.stageKindBackfillIfNeeded(dataRoot: dataRoot,
                    makeLLMClient: { makeSharedLLMClient(dataRoot: dataRoot) })
            }
            await retainLaunchWork {
                let remStaged = await stagePendingREMProposalsAtLaunch()
                OrganPulse.record("launch.rem_staging", found: remStaged, note: "\(remStaged) staged")
            }
        }
        retainLaunchWork {
            let arrival = ScopedWaiter()
            let observation = ObservationNotifications(names: [ChatCancelFlag.InFlightDidChange.name]) { arrival.resume() }
            defer { observation.cancel() }
            guard ChatCancelFlag.inFlightRunIDs().isEmpty else { return }
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await arrival.park() }
                group.addTask { _ = try? await engine.rehearseRecentConversation() }
                _ = await group.next()
                group.cancelAll()
            }
        }
    }

    private func rehearseRecentConversation() async throws {
        try Task.checkCancellation()
        let rows = try HumanConversationIndex.rows(dataRoot: dataRoot)
        let conversations = SessionConversation(rows: rows)
        let anchor = ConversationAnchor.currentSessionId(dataRoot: dataRoot)
        guard let row = rows.first(where: { anchor != nil && $0["id"]?.stringValue == anchor }) ?? rows.first(where: {
            let id = $0["id"]?.stringValue
            return !conversations.isHelper(id) && conversations.kind(id)?.isPersonConversation == true
        }), let session = row["id"]?.stringValue, let source = row["source"]?.stringValue else { return }
        try Task.checkCancellation()
        let client = chatClient(profile: .mac)
        let surface = ChatThreadKind.surface(transcriptSource: source)
        var turn = Turn(root: dataRoot, session: session)
        do {
            let snapshot = try await client.engine.router.checkedRoutingSnapshot(preview: true)
            turn.admission = try snapshot.routeAdmission(for: surface).modelAdmission
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            turn.admission = nil
        }
        let rehearsedTurn = turn
        _ = try await TurnTraceContext.$bus.withValue(.silent) {
            try await client.engine.buildTurnContextWithHistory(surface: surface,
                userMessage: "", sessionId: session, historyLimit: client.historyLimit, historyReader: client.history,
                personaOverride: nil, startedNs: DispatchTime.now().uptimeNanoseconds,
                turn: rehearsedTurn, work: ChatTurnWork().with(\.rehearsingContext, true))
        }
    }

    @MainActor
    public static func startDeviceSyncAtLaunch(
        forward: @escaping (BridgeMessage, ICloudPhoneRoute) async -> Bool,
        registerLoginItem: @MainActor () -> Void
    ) {
        guard !launchStopped, !Task.isCancelled else { return }
        NativeAgentEngine.liveDeviceSync.bridge.setup()
        NativeAgentEngine.liveDeviceSync.bridge.observeIncomingMessages(onMessage: forward)
        // Publish the pairing key only after establishing this Mac’s phone ownership; never overwrite another Mac’s key.
        if NativeAgentPublicSafety.hasCompletedOnboarding(dataRoot: PersistenceCore.defaultDataRoot()) {
            registerLoginItem()
        }
    }

    public static func reconcileMemoryAtLaunch(
        dataRoot: URL,
        storageUnavailable: @MainActor @Sendable () -> Void
    ) async -> Bool {
        let logger = Logger(subsystem: "com.nativeagent.app", category: "memory-launch")
        do {
            _ = try await SwiftNativeMemoryV2.resolvedStorage(
                dataRoot: dataRoot
            )
        } catch {
            logger.error("MemoryV2 canonical storage unavailable; projections refused: \(String(describing: error), privacy: .public)")
            await storageUnavailable()
            return false
        }
        // Superseded statements’ tombstones must not block their corrections.
        await SwiftNativeMemoryV2.shared.repairSupersededTombstones()
        if let generator = await SwiftNativeMemoryV2.shared.bindUserMDGenerator(
            dataRoot: dataRoot,
            personaRoot: PersistenceCore.defaultPersonaRoot(dataRoot: dataRoot)
        ) {
            do {
                _ = try await generator.regenerate()
            } catch UserMDGeneratorError.onboardingIncomplete {
            } catch {
                logger.error("MemoryV2 USER.md reconciliation failed: \(String(describing: error), privacy: .public)")
            }
        }
        return true
    }

    public static func reconcileTranscriptsAtLaunch(dataRoot: URL) async {
        let logger = Logger(subsystem: "com.nativeagent.app", category: "chat-reconciliation")
        do {
            let report = try await ChatSessionIndexReconciler(
                dataRoot: dataRoot
            ).reconcile()
            OrganPulse.record("launch.chat_index", found: report.sessionsRecovered + report.staleRowsRepaired + report.corruptTranscripts,
                              note: """
                                  recovered \(report.sessionsRecovered), repaired \(report.staleRowsRepaired), corrupt \(report.corruptTranscripts) of \
                                  \(report.transcriptsExamined)
                                  """)
            if report.sessionsRecovered > 0 || report.corruptTranscripts > 0
                || report.staleRowsRepaired > 0 {
                logger.info(
                    """
                        Chat reconciliation: recovered=\(report.sessionsRecovered, privacy: .public) repaired=\(report.staleRowsRepaired, privacy: .public) \
                        corrupt=\(report.corruptTranscripts, privacy: .public) examined=\(report.transcriptsExamined, privacy: .public)
                        """
                )
            }
        } catch {
            logger.error("Chat reconciliation refused: \(String(describing: error), privacy: .public)")
        }
    }

    public static func reconcileConnectorCredentialsAtLaunch(dataRoot: URL) async {
        // Recover credential saves and check metadata before admitting ingress.
        do { try SlackCredentials.withSnapshot(dataRoot: dataRoot) {} }
        catch { nativeLog("[slack-credential] Saved credential state unavailable: %@", error.localizedDescription) }
    }

    public static func installDerivedStateInvalidationAtLaunch(
        dataRoot: URL, writeMemorySnapshot: @escaping @Sendable () async -> Void
    ) async {
        await DerivedStateInvalidationCenter.shared.install(
            EngineDerivedStateInvalidationSink(dataRoot: dataRoot, writeMemorySnapshot: writeMemorySnapshot))
    }

    public static func startBackgroundWorkAtLaunch(
        engine: NativeAgentEngine,
        makeLoops: @Sendable () async -> [LoopRegistration]?,
        resume: @escaping @Sendable (TurnCheckpoint) async throws -> Void
    ) async {
        guard !Task.isCancelled else { return }
        // Start reply journals before resumed answers reach them; wire failure notices and launch Doctor reporting through that same start path.
        guard let loops = await makeLoops(), !Task.isCancelled else { return }
        await startBackgroundLoops(loops: loops)
        guard !Task.isCancelled else { return }
        await MainActor.run {
            guard !launchStopped, !Task.isCancelled else { return }
            engine.abandonedTurns.arm(resume: resume)
        }
    }

    public static func configureMemoryPromotionAtLaunch(
        dataRoot: URL,
        makeLLMClient: @escaping @Sendable () -> any LLMClient
    ) async {
        await AdaptiveMemoryPromoter.shared.configure(
            memory: SwiftNativeMemoryV2.shared,
            memoryManager: MindMemoryJudgment(makeLLMClient: makeLLMClient),
            adaptivePromotionEnabled: { try MemoryPolicyGate.adaptivePromotionEnabled() },
            personName: { try NativeCognitionRuntime.resolveUserName(dataRoot: dataRoot) },
            reconcilePromiseCard: { entry, store in _ = try await AgentScreen.reconcileFiledCard(entry, store: store) }
        )
    }

    public static func startBackgroundLoops(loops: [LoopRegistration]) async {
        let manager = BackgroundLoopLifetimes.shared
        let dataRoot = PersistenceCore.defaultDataRoot()
        // Before setup finishes there is no agent: the scheduler does not start a pass that needs one.
        manager.admitAgentPasses { NativeAgentPublicSafety.hasCompletedOnboarding(dataRoot: dataRoot) }
        await manager.setFailureOutcome { loopId, error in
            await MaintenanceBackgroundWork.fileLoopFailureNotice(
                dataRoot: dataRoot, loopId: loopId, error: error)
        }
        await manager.setFailureRecoveryPush { loopId, _ in
            guard let healthyAt = await manager.status().first(where: { $0.name == loopId })?.lastSuccessfulWorkAt else { return false }
            return await MaintenanceBackgroundWork.resolveLoopFailureNotice(
                dataRoot: dataRoot, loopId: loopId, healthyAt: healthyAt)
        }
        guard !Task.isCancelled, await manager.start(loops: loops, residentObservation: {
            async let desk: Void = ApprovalExecution.settleDeskWaitsOnEveryResolve(dataRoot: dataRoot)
            async let grants: Void = NativeAgentEngine.live.interactions.observeGrants()
            async let interactions: Void = InlineInteractionDelivery.observe(interactions: NativeAgentEngine.live.interactions)
            _ = await (desk, grants, interactions)
        }), !Task.isCancelled else { return }
        let config = DoctorReadout.readAutoDoctorConfig(dataRoot: dataRoot)
        if (config.enabled ?? true) && (config.runOnStartup ?? true) {
            await retainLaunchWork { await manager.runTickOnce(loopId: "doctor_auto_run") }
        }
    }

    @discardableResult
    public static func restartBackgroundLoop(id: String, manager: BackgroundLoopLifetimes = .shared) async -> LoopRestartOutcome {
        await MaintenanceBackgroundWork.restartLoop(id: id, manager: manager, replacementLoop: { id in
            switch id {
            case "telegram_poll":
                return makeTelegramPollLane()
            case "slack_socket_mode": return makeSlackSocketModeLane()
            case "doctor_auto_run": return .enabled(makeAutoDoctorLoop())
            default: return nil
            }
        })
    }

    @MainActor
    public static func prepareContextForSleep() {
        retainLaunchWork { await NativeAgentEngine.live.contextFlow.prepareForSleep() }
    }

    @MainActor
    public static func reconcileContextAfterWake() {
        retainLaunchWork {
            await NativeAgentEngine.live.contextFlow.reconcileAfterWake()
            await NativeAgentEngine.liveCognition?.reanchorDeadlinesAfterWake()
        }
    }
}
