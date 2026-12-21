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
        let memoryChanges = changes.filter {
            $0.namespace == "memory-v2" && $0.canonicalLocator == memoryPath
        }
        if !memoryChanges.isEmpty {
            let forgottenIDs = memoryChanges.reduce(into: Set<String>()) { ids, change in
                if change.operation == .removed, change.reason == MemoryStorage.forgottenMemoryInvalidationReason,
                   let touchedIDs = change.touchedMemoryIDs {
                    ids.formUnion(touchedIDs)
                }
            }
            if !forgottenIDs.isEmpty {
                await NativeAgentEngine.forRoot(dataRoot).mind?.removeForgottenMemoryNodes(forgottenIDs)
            }
            await writeMemorySnapshot()
        }
        let contactsPath = dataRoot.appendingPathComponent("agents/peers.json").standardizedFileURL.path
        if changes.contains(where: {
            $0.namespace == "agent-trust" && $0.operation == .reconcile && $0.canonicalLocator == contactsPath
        }) {
            NotificationCenter.default.post(AgentPeerStore.TrustDidChange(fileURL: nil))
        }
        if changes.contains(where: { $0.namespace == "persona" }) {
            await NativeAgentEngine.forRoot(dataRoot).pages.refresh(page: "personality")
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
        launchStopped = true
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
    }

    public static func validateProvidersAtLaunch() {
        signal(SIGPIPE, SIG_IGN)
    }

    @MainActor
    public static func prepareStateAtLaunch(
        dataRoot: URL, currentVersion: String, resources: URL?,
        publicReleaseUnavailable: @MainActor @Sendable (String) async -> Void,
        backupRestoreUnavailable: @MainActor @Sendable (String, Bool) async -> Bool,
        confirmMissingRoots: @MainActor @Sendable ([String]) async -> Bool
    ) async -> Bool {
        let preparation = await Task.detached(priority: .userInitiated) {
            InstallPaths.preparePublicReleaseDataRootIfNeeded()
        }.value
        guard !Task.isCancelled else { return false }
        switch preparation {
        case .failed(let error):
            await publicReleaseUnavailable(error)
            return false
        case .markerUnreadable(let error):
            ModuleLog.app("[paths] %@", error)
        case .notNeeded, .prepared:
            break
        }
        do { _ = try DataRootLife.current(in: dataRoot) } catch {
            _ = await backupRestoreUnavailable("The data root's life record could not be read: \(error.localizedDescription)", false)
            return false
        }
        do {
            _ = try await Task.detached(priority: .userInitiated) {
                try await TrustBackupPersistence.resumeStagedBackupRestoreAtLaunch(dataRoot: dataRoot)
            }.value
        } catch {
            if Task.isCancelled {
                ModuleLog.app("[backup-restore] staged restore failed during Quit: %@", error.localizedDescription)
                return false
            }
            let standing = TrustBackupPersistence.stagedRestoreStanding(dataRoot: dataRoot)
            guard await backupRestoreUnavailable(error.localizedDescription + "\n\n" + standing.action, standing.withdrawable != nil),
                  let transaction = standing.withdrawable else { return false }
            do {
                try await TrustBackupPersistence.withdrawStagedRestore(dataRoot: dataRoot, transaction: transaction)
            } catch {
                _ = await backupRestoreUnavailable(error.localizedDescription, false)
                return false
            }
        }
        guard !Task.isCancelled else { return false }
        if !InstallPaths.isPublicReleaseBundle {
            let missing = await Task.detached { PersistenceCore.missingLaunchRoots(dataRoot: dataRoot) }.value
            guard !Task.isCancelled else { return false }
            if !missing.isEmpty, !(await confirmMissingRoots(missing)) { return false }
        }
        guard !Task.isCancelled else { return false }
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
        var strandedBrowserOperations: Int?
        do {
            strandedBrowserOperations = try await BrowserClient.defaultClient(dataRoot: dataRoot)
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
    public static func startContextFlowAtLaunch(dataRoot: URL) async {
        guard !launchStopped, !Task.isCancelled else { return }
        await installDerivedStateInvalidationAtLaunch(dataRoot: dataRoot) {
            await NativeAgentEngine.liveDeviceSync.engine.writeSnapshots()
        }
        retainLaunchWork {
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
              MemoryStore.usesDefaultDataRoot(dataRoot) else { return }
        residentsStarted = true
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
        retainLaunchWork { await MemoryIndexer.reconcileAtLaunch(dataRoot: dataRoot) }
        retainLaunchWork {
            do {
                _ = try EmbeddingModelDownload.configuredDescriptor(at: embeddingDescriptorURL)
                await MemoryStore.shared.reconcileEmbeddingEpochAtLaunch()
            } catch {
                let detail = "Memory model bring-up unavailable: \(error.localizedDescription)"
                ModuleLog.app("[embedding-download] %@", detail)
                await DoctorReadout.recordReadings([CheckResult(source: "embedding-download.json",
                    id: "launch.embeddings", title: "Memory model bring-up", status: "fail", detail: detail)], dataRoot: dataRoot)
            }
        }
        retainLaunchWork { await NativeAgentEngine.live.agents.tasks.redeliverOwedCallbacks() }
        retainLaunchWork {
            let jobs = engine.agentJobs
            await AgentJobs.resume(service: jobs, register: AppToolExecutor.jobRegistrar(dataRoot: jobs.dataRoot))
        }
        retainLaunchWork { await reconcileTranscriptsAtLaunch(dataRoot: dataRoot) }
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
                resume: { checkpoint, userAuthorized in
                    try await makeTurnContinuationRuntime(dataRoot: dataRoot)
                        .resumeRecoveredTurn(checkpoint, userAuthorized: userAuthorized, resumeMacTurn: resumeMacTurn)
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
            let router = client.engine.router
            let snapshot = try await router.checkedRoutingSnapshot(preview: true)
            turn.admission = try router.capable(snapshot.routeAdmission(for: surface).modelAdmission, preview: true)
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
            _ = try await MemoryStore.resolvedStorage(
                dataRoot: dataRoot
            )
        } catch {
            logger.error("MemoryV2 canonical storage unavailable; projections refused: \(String(describing: error), privacy: .public)")
            await storageUnavailable()
            return false
        }
        await bearRequiredSelf(dataRoot: dataRoot, logger: logger)
        await MemoryStore.shared.repairSupersededProposals()
        if let generator = await MemoryStore.shared.bindUserMDGenerator(dataRoot: dataRoot) {
            do {
                try await generator.regenerate()
            } catch UserMDGeneratorError.onboardingIncomplete {
            } catch {
                logger.error("MemoryV2 USER regeneration failed: \(String(describing: error), privacy: .public)")
            }
        }
        return true
    }

    private static func bearRequiredSelf(dataRoot: URL, logger: Logger) async {
        let storage: MemoryStorage
        let held: [String: [String: String]]
        do {
            storage = try await MemoryStore.selfStorage(dataRoot: dataRoot)
            held = SelfInMind.texts(try await storage.selfInMind())
        } catch {
            logger.error("The self in mind could not be read at launch: \(String(describing: error), privacy: .public)")
            return
        }
        let persona = PersonaEngine(root: PersistenceCore.defaultPersonaRoot(dataRoot: dataRoot), dataRoot: dataRoot)
        let missing = PersonaEngine.personalityDocSpecsFixed.map(\.id).filter { held[SelfInMind.canonical]?[$0] == nil }
        guard !missing.isEmpty else { return }
        do {
            try await DurableFiles.withFileLock(dataRoot.appendingPathComponent(NativeAgentPublicSafety.completionIntentPath)) {
                guard try NativeAgentPublicSafety.checkedOnboardingCompletion(dataRoot: dataRoot) else { return }
                for id in missing {
                    guard let genesis = try await persona.genesisDocument(id: id) else { continue }
                    try await storage.changeSelf(document: id, by: .agent, origin: "genesis", reason: "born") { $0 ?? genesis }
                }
            }
        } catch {
            logger.error("The self's missing documents were not born in mind: \(String(describing: error), privacy: .public)")
        }
    }

    public static func reconcileTranscriptsAtLaunch(dataRoot: URL) async {
        let logger = Logger(subsystem: "com.nativeagent.app", category: "chat-reconciliation")
        let history = ChatHistoryIndex.shared(dataRoot: dataRoot)
        let inventory: ChatHistoryIndex.LaunchInventory
        do {
            inventory = try history.prepareLaunch()
        } catch is CancellationError { return }
        catch {
            OrganPulse.record("history_index", .failed, note: "transcripts unlisted: \(error.localizedDescription)")
            logger.error("Chat reconciliation refused: \(String(describing: error), privacy: .public)")
            return
        }
        async let repairs: Void = history.repairHistory(inventory)
        do {
            let report = try await ChatSessionIndexReconciler(
                dataRoot: dataRoot
            ).reconcile(inventory)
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
        await repairs
    }

    public static func reconcileConnectorCredentialsAtLaunch(dataRoot: URL) async {
        do { try NativeOAuthFlow.resumeXAISignOut(dataRoot: dataRoot) }
        catch { nativeLog("[xAI] Pending sign-out could not finish: %@", error.localizedDescription) }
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
        resume: @escaping @Sendable (TurnCheckpoint, Bool) async throws -> Void
    ) async {
        guard !Task.isCancelled else { return }
        guard let loops = await makeLoops(), !Task.isCancelled else { return }
        await startBackgroundLoops(loops: loops)
        guard !Task.isCancelled else { return }
        await MainActor.run {
            guard !launchStopped, !Task.isCancelled else { return }
            engine.abandonedTurns.arm(prepare: { checkpoint in
                if checkpoint.surface == "ios" {
                    try await iCloudBridge.importStoredStop(runID: checkpoint.runId, dataRoot: engine.dataRoot)
                }
            }, saveStoppedReply: { checkpoint in
                try await engine.chatClient(profile: .mac).saveStoppedCheckpointReply(checkpoint)
            }, resume: resume)
        }
    }

    public static func configureMemoryPromotionAtLaunch(
        dataRoot: URL,
        makeLLMClient: @escaping @Sendable () -> any LLMClient
    ) async {
        await AdaptiveMemoryPromoter.shared.configure(
            memory: MemoryStore.shared,
            memoryManager: MindMemoryJudgment(makeLLMClient: makeLLMClient),
            adaptivePromotionEnabled: { try MemoryPolicyGate.adaptivePromotionEnabled() },
            personName: { try NativeCognitionRuntime.resolveUserName(dataRoot: dataRoot) },
            reconcilePromiseCard: { entry, store in _ = try await AgentScreen.reconcileFiledCard(entry, store: store) }
        )
    }

    public static func startBackgroundLoops(loops: [LoopRegistration]) async {
        let manager = BackgroundLoopLifetimes.shared
        let dataRoot = PersistenceCore.defaultDataRoot()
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
