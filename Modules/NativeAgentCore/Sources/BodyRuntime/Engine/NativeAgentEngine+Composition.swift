import SenseCore
import MacNerves
import Foundation
import MindCore
import DeskCore
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import Darwin
import NativeAgentShared
import OSLog
// Blueprint: | `NativeAgentEngine+Composition.swift` | Root-bound ports route typed matters and hold automatic Doctor admission through the snapshot save |

extension NativeAgentEngine {

    public static func cognitionRuntime(
        for dataRoot: URL = PersistenceCore.defaultDataRoot()
    ) -> NativeCognitionRuntime? {
        let engine = forRoot(dataRoot)
        if engine.hasBody { return engine.cognition }
        return NativeCognitionRuntime(dataRoot: engine.dataRoot, engine: { engine }, contextFlow: engine.contextFlow)
    }

    static func requiredMind(for dataRoot: URL) throws -> NativeCognitionRuntime {
        guard let runtime = cognitionRuntime(for: dataRoot) else {
            throw PersistenceCoreError.ioFailure("The mind starts when setup finishes; there is no mind yet.")
        }
        return runtime
    }

    public static func makeSharedLLMClient(
        dataRoot: URL = PersistenceCore.defaultDataRoot(),
        cognitionRuntime: NativeCognitionRuntime? = nil
    ) -> any LLMClient {
        let observer: (any LLMCallLifecycleObserving)?
        if let cognitionRuntime {
            observer = cognitionRuntime
        } else if dataRoot.standardizedFileURL == PersistenceCore.defaultDataRoot().standardizedFileURL {
            observer = NativeAgentEngine.live.mind
        } else {
            observer = self.cognitionRuntime(for: dataRoot)
        }
        return makeResidentProviderLLMClient(dataRoot: dataRoot, lifecycleObserver: observer)
    }
    public static func assembleAllLoops(
        dataRoot: URL = PersistenceCore.defaultDataRoot()
    ) -> [LoopRegistration] {
        let alternate = dataRoot.standardizedFileURL == PersistenceCore.defaultDataRoot().standardizedFileURL ? nil : cognitionRuntime(for: dataRoot)
        let cognition: @Sendable () -> NativeCognitionRuntime? = { alternate ?? cognitionRuntime(for: dataRoot) }
        let runners: [any LoopRunner] = [
            makeAutoDoctorLoop(dataRoot: dataRoot),
            makeOffDiskBackupLoop(dataRoot: dataRoot),
            makeDataRootDiskHygieneLoop(dataRoot: dataRoot),
            CognitiveMaintenanceLoop(interval: NativeCognitionRuntime.substrateClockCadence, runtime: cognition),
            CognitiveReplayLoop(interval: NativeCognitionRuntime.substrateClockCadence, runtime: cognition),
            makeDeskNotifyLoop(dataRoot: dataRoot),
            makeDelegationOutcomeLoop(dataRoot: dataRoot),
        ]
        var loops = runners.map(LoopRegistration.enabled)
        loops.append(makeTelegramPollLane(dataRoot: dataRoot))
        loops.append(makeSlackSocketModeLane(dataRoot: dataRoot))
        return loops
    }
}

extension NativeAgentEngine {
    public static func makeTurnContinuationRuntime(dataRoot: URL) -> TurnContinuationRuntime {
        forRoot(dataRoot).turnContinuationRuntime()
    }

    func turnContinuationRuntime() -> TurnContinuationRuntime {
        let dataRoot = self.dataRoot
        let host = ports.backgroundWork
        return TurnContinuationRuntime(dataRoot: dataRoot, engine: self,
            telegramApprovalFiler: { ApprovalChatCards.runningTelegram(for: dataRoot) },
            makeSender: { silent, notificationID, authorize in
                host.makeCompletionSender(dataRoot: dataRoot, silentTelegram: silent,
                    requestedResultDeliveryID: notificationID, authorizeTelegramReply: authorize)
            })
    }
}

extension NativeAgentEngine {
    public static func makeDelegationOutcomeLoop(
        dataRoot: URL = PersistenceCore.defaultDataRoot(),
        configRoot: URL? = nil
    ) -> some EventDeadlineLoopRunner {
        DelegationBackgroundWork(port: EngineBackgroundWorkPort()).makeDelegationOutcomeLoop(dataRoot: dataRoot, configRoot: configRoot)
    }
}

extension EngineBackgroundWorkPort: DelegationBackgroundWorkPort {
    func reconcileReplyDeliveries(dataRoot: URL) async throws {
        var failures: [String] = []
        func run(_ owner: String, _ body: () async throws -> Void) async throws {
            try Task.checkCancellation()
            do { try await body() }
            catch is CancellationError { throw CancellationError() }
            catch { failures.append("\(owner): \(error.localizedDescription)") }
        }
        try await run("agent replies") { try await NativeAgentEngine.live.agents.continuation.reconcileReplies() }
        try await run("Telegram mirror") { try await NativeAgentEngine.makeTurnContinuationRuntime(dataRoot: dataRoot).reconcileReplyMirror() }
        if let telegram = await SenseCore.BackgroundLoopLifetimes.shared.loopRunner(loopId: "telegram_poll") as? TelegramPollLoop {
            try await run("Telegram replies") { try await telegram.reconcileSavedReplies() }
        }
        if let slack = await SenseCore.BackgroundLoopLifetimes.shared.loopRunner(loopId: "slack_socket_mode") as? SlackSocketModeLoop {
            try await run("Slack replies") { try await slack.reconcileSavedReplies() }
        }
        guard failures.isEmpty else {
            throw NSError(domain: "NativeAgent.ReplyReconciliation", code: 1,
                userInfo: [NSLocalizedDescriptionKey: failures.joined(separator: "; ")])
        }
    }
    func retryRequestedResults(dataRoot: URL) async throws {
        try await NativeAgentEngine.live.ports.backgroundWork.attention.retryRequestedResults(dataRoot: dataRoot)
    }

    var agentSubject: String { NativeAgentEngine.live.ports.backgroundWork.agentSubject }

    func observeMotorActionState(_ model: MotorActionReadModel) async {
        await NativeAgentEngine.liveCognition?.observeMotorActionState(model)
    }

    func reconcileAgentConversations() async throws {
        let engine = NativeAgentEngine.live
        let workspace = ChatWorkspaceBinding.operation(turn: nil, invocation: ChatToolInvocation().with(\.bodyField, engine.bodyField), jobs: engine.agentJobs.store)
        var firstError: Error?
        do { try await engine.agents.continuation.tick(workspace: workspace) }
        catch is CancellationError { throw CancellationError() }
        catch { firstError = error }
        do { try await NativeAgentEngine.makeTurnContinuationRuntime(dataRoot: engine.dataRoot).returnSettledDeskWaits() }
        catch is CancellationError { throw CancellationError() }
        catch { if firstError == nil { firstError = error } }
        if let firstError { throw firstError }
    }

    func stopAgentConversations() async {
        await NativeAgentEngine.live.agents.continuation.stop()
    }
}


extension NativeAgentEngine {
    public static func makeDeskNotifyLoop(
        dataRoot: URL = PersistenceCore.defaultDataRoot()
    ) -> some LoopRunner {
        DeskNotifyRunner(
            dataRoot: dataRoot,
            attention: NativeAgentEngine.live.ports.backgroundWork.attention,
            propose: { input in
                try await NativeAgentEngine.forRoot(dataRoot).withPartDoor(envelope: .native("background:desk_notify")) { door in
                    switch await Parts(root: dataRoot).call(id: "desk-notify", input: input, invocation: door.invocation, as: DeskNotificationProposal.self) {
                    case .success(let proposal): return proposal
                    case .failure(let error): throw error
                    }
                }
            }
        )
    }
}

struct EngineBackgroundWorkPort: BackgroundWorkNotificationPort {
    func tell(_ matter: Matter, dataRoot: URL, reach: AttentionRouter.Reach, turn: Turn?) async throws -> AttentionOutcome {
        try await NativeAgentEngine.forRoot(dataRoot).ports.backgroundWork.attention.tell(matter, reach: reach, turn: turn)
    }
}

extension NativeAgentEngine {
    public static func makeAutoDoctorLoop(
        dataRoot: URL = PersistenceCore.defaultDataRoot(),
        intervalSeconds: TimeInterval? = nil,
        freshMeasurement: Bool = false
    ) -> some LoopRunner {
        MaintenanceBackgroundWork(port: EngineBackgroundWorkPort()).makeAutoDoctorLoop(dataRoot: dataRoot, intervalSeconds: intervalSeconds,
            freshMeasurement: freshMeasurement)
    }

    public static func makeOffDiskBackupLoop(
        dataRoot: URL = PersistenceCore.defaultDataRoot()
    ) -> some LoopRunner {
        MaintenanceBackgroundWork(port: EngineBackgroundWorkPort()).makeOffDiskBackupLoop(dataRoot: dataRoot)
    }

    public static func makeDataRootDiskHygieneLoop(
        dataRoot: URL = PersistenceCore.defaultDataRoot()
    ) -> DataRootDiskHygieneCheck {
        MaintenanceBackgroundWork(port: EngineBackgroundWorkPort()).makeDataRootDiskHygieneLoop(dataRoot: dataRoot)
    }

    public static func cleanUpDiskHygiene(
        dataRoot: URL = PersistenceCore.defaultDataRoot(), matterID: String? = nil
    ) async throws -> String {
        try await MaintenanceBackgroundWork(port: EngineBackgroundWorkPort()).cleanUpDiskHygiene(dataRoot: dataRoot, matterID: matterID)
    }
}

extension EngineBackgroundWorkPort: MaintenanceBackgroundWorkPort {
    func diskStorageOwners(dataRoot: URL) -> [DiskStorageOwner] {
        [TrustBackupPersistence.diskStorageOwner(dataRoot: dataRoot), ChatSessionRetention.diskStorageOwner,
         ContextSQLiteStore.diskStorageOwner, ExperienceStore.diskStorageOwner(dataRoot: dataRoot)]
    }

    func runAutoDoctor(checks: DoctorChecks, dataRoot: URL) async throws -> [CheckResult] {
        let doctor = NativeAgentEngine.live.doctor
        let owned = doctor.dataRoot == dataRoot
        if owned, !(await doctor.admitRun()) { throw DoctorRunInFlight() }
        do {
            let measuredAt = Date()
            let report = try await NativeAgentEngine.live.ports.backgroundWork.runAutoDoctor(checks: checks, dataRoot: dataRoot)
            try Task.checkCancellation()
            guard !report.checks.isEmpty else {
                if owned { await doctor.finishRun(nil) }
                return []
            }
            let dir = dataRoot.appendingPathComponent("doctor", isDirectory: true)
            try await DoctorReadout.persistDoctorSnapshot(
                report.checks, to: dir.appendingPathComponent("latest.json"),
                runAt: NativeTimestampFormat.plainZulu(Date()), measuredAt: NativeTimestampFormat.plainZulu(measuredAt))
            if owned { await doctor.finishRun(report) }
            return report.checks
        } catch {
            if owned { await doctor.finishRun(nil, failure: error is CancellationError ? nil : error.localizedDescription) }
            throw error
        }
    }

    func offDiskBackupParent() -> URL { TrustBackupPersistence.offDiskBackupParent() }

    func offDiskCopies(in parent: URL) throws -> OffDiskCopyReading {
        try TrustBackupPersistence.offDiskCopies(in: parent)
    }

    func createOffDiskBackup(reason: String, dataRoot: URL, parent: URL, now: Date) async throws -> URL {
        try await TrustBackupPersistence.createOffDiskBackup(
            reason: reason, dataRoot: dataRoot, parent: parent, now: now
        )
    }
}
