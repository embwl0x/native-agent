import Foundation
import Observation
import NativeAgentShared
import NativeAgentCore
import SenseCore
// Blueprint: | `MacChatTurnRuntime.swift` | Canonical Mac admission, lifecycle and preview state |

@MainActor
@Observable
public final class MacChatTurnRuntime {
    public func runAdmittedTurn<T>(sessionID: String, arrival: TurnArrival,
                                   turn: Turn, operation: (Turn) async throws -> T) async throws -> TurnAdmission.Admitted<T> {
        try Task.checkCancellation()
        return try await TurnAdmission.shared.run(dataRoot: dataRoot, sessionID: sessionID, arrival: arrival, waitForCapacity: true,
                                                  turn: turn, operation: operation)
    }

    public nonisolated let dataRoot: URL
    @ObservationIgnored public var activityDidChange: (@MainActor () -> Void)?
    @ObservationIgnored public var faceDidChange: (@MainActor () -> Void)?
    @ObservationIgnored private var slotWaits: [UUID: Task<Void, Never>] = [:]
    public var busySessions: Set<String> = [] {
        didSet { if busySessions != oldValue { activityDidChange?(); faceDidChange?() } }
    }
    @ObservationIgnored public var streamingSessions: Set<String> = [] {
        didSet { if streamingSessions != oldValue { activityDidChange?(); faceDidChange?() } }
    }
    public var tasks: [String: Task<Void, Never>] = [:]
    public var taskGenerations: [String: Int] = [:]
    @ObservationIgnored private var nextTaskGeneration = 0

    public func reserveTurn(sessionId: String) -> Int? {
        guard tasks[sessionId] == nil, !busySessions.contains(sessionId) else { return nil }
        nextTaskGeneration += 1
        taskGenerations[sessionId] = nextTaskGeneration
        busySessions.insert(sessionId)
        return nextTaskGeneration
    }
    @ObservationIgnored public var replyingSessions: Set<String> = [] {
        didSet { if replyingSessions != oldValue { activityDidChange?(); faceDidChange?() } }
    }
    @ObservationIgnored public var screenPreviewBySession: [String: TurnFace.Preview] = [:] {
        didSet { if screenPreviewBySession != oldValue { faceDidChange?() } }
    }
    @ObservationIgnored public var nowOnBySession: [String: String] = [:] {
        didSet { if nowOnBySession != oldValue { faceDidChange?() } }
    }
    @ObservationIgnored public var lifecycleBySession: [String: MacChatTurnLifecycleState] = [:] {
        didSet {
            guard lifecycleBySession != oldValue else { return }
            for reads in lifecycleRepairReads.values {
                for (sessionId, read) in reads where lifecycleBySession[sessionId] != oldValue[sessionId] {
                    read.write {}
                }
            }
            faceDidChange?()
        }
    }
    @ObservationIgnored var lifecycleRepairReads: [UUID: [String: LatestRead]] = [:]

    func invalidateLifecycleRepairReads(for sessionId: String) {
        for reads in lifecycleRepairReads.values { reads[sessionId]?.write {} }
    }

    @ObservationIgnored public var activeTurnIDsBySession: [String: String] = [:] {
        didSet { if activeTurnIDsBySession != oldValue { faceDidChange?() } }
    }
    @ObservationIgnored public var lifecycleStore: MacChatTurnLifecycleStore
    public var pendingStopWrites: [String: Task<Void, Never>] = [:]
    public var pendingStopWriteGenerations: [String: Int] = [:]
    @ObservationIgnored public var controlHandoffGenerations: [String: Int] = [:]
    @ObservationIgnored public var phoneControlHandoffSentAt: [String: Date] = [:]
    @ObservationIgnored public let chatTurnTranscriptProofReader: MacChatTurnTranscriptProofReader
    @ObservationIgnored public var chatTurnLifecycleRepairCompleted = false

    public nonisolated init(dataRoot: URL) {
        self.dataRoot = dataRoot
        self.lifecycleStore = MacChatTurnLifecycleStore(
            fileURL: dataRoot.appendingPathComponent("chat", isDirectory: true)
                .appendingPathComponent("mac_turn_lifecycle.json")
        )
        self.chatTurnTranscriptProofReader = MacChatTurnTranscriptProofReader(dataRoot: dataRoot)
    }

    public func lifecycle(for sessionId: String) -> MacChatTurnLifecycleState? {
        lifecycleBySession[sessionId]
    }

    public func pruneSessionState(_ sessionId: String) {
        let activeTurnId = activeTurnIDsBySession[sessionId]
        let retainedTurnId = activeTurnId == nil ? lifecycleBySession[sessionId]?.identity.turnId : nil
        if activeTurnId == nil {
            invalidateLifecycleRepairReads(for: sessionId)
            lifecycleBySession.removeValue(forKey: sessionId)
            activeTurnIDsBySession.removeValue(forKey: sessionId)
        }
        if let retainedTurnId {
            Task { [lifecycleStore] in
                try? await lifecycleStore.remove(sessionId: sessionId, turnId: retainedTurnId)
            }
        }
    }

    public func staleSessionIDs(
        cached: Set<String>, known: Set<String>, keepVisible: (String) -> Bool
    ) -> Set<String> {
        let candidates = cached.union(lifecycleBySession.keys).union(activeTurnIDsBySession.keys)
        return candidates.filter {
            !known.contains($0) && !streamingSessions.contains($0)
                && !busySessions.contains($0) && !keepVisible($0)
        }
    }
    deinit { for wait in slotWaits.values { wait.cancel() } }

    public func sessionSlotChange() async {
        let id = UUID()
        let changes = Observations { [weak self, tasks, busySessions] in
            self?.tasks != tasks || self?.busySessions != busySessions
        }
        let wait = Task {
            var readings = changes.makeAsyncIterator()
            if await readings.next() == false { _ = await readings.next() }
        }
        slotWaits[id] = wait
        await wait.value
        slotWaits.removeValue(forKey: id)
    }

    public func finishRuntime(sessionId: String, generation: Int) -> Bool {
        guard taskGenerations[sessionId] == generation else { return false }
        streamingSessions.remove(sessionId)
        busySessions.remove(sessionId)
        tasks[sessionId] = nil
        taskGenerations[sessionId] = nil
        return true
    }

    @discardableResult
    public func requestStop(
        sessionId: String,
        runID: String? = nil,
        revokeDriverControl: (@MainActor @Sendable () async -> Void)? = nil,
        didWrite: (@MainActor @Sendable (Result<Void, Error>) -> Void)? = nil
    ) -> Task<Void, Never> {
        let activeTask = tasks[sessionId]
        if activeTask == nil, let reserved = taskGenerations[sessionId] {
            _ = finishRuntime(sessionId: sessionId, generation: reserved)
        }
        let request = Result { try ChatCancelFlag.request(dataRoot: dataRoot, sessionId: sessionId, runIDs: runID.map { [$0] } ?? []) }
        let generation = (pendingStopWriteGenerations[sessionId] ?? 0) + 1
        pendingStopWriteGenerations[sessionId] = generation
        let previousWrite = pendingStopWrites[sessionId]
        if revokeDriverControl == nil {
            activeTask?.cancel()
            streamingSessions.remove(sessionId)
        }
        let write = Task { @MainActor in
            if let revokeDriverControl {
                await revokeDriverControl()
                activeTask?.cancel()
                if tasks[sessionId] == activeTask {
                    streamingSessions.remove(sessionId)
                }
            }
            await previousWrite?.value
            let result: Result<Void, Error>
            do { try await ChatCancelFlag.save(request.get()); result = .success(()) }
            catch { result = .failure(error) }
            if pendingStopWriteGenerations[sessionId] == generation {
                pendingStopWrites[sessionId] = nil
                pendingStopWriteGenerations[sessionId] = nil
            }
            if let didWrite { didWrite(result) }
            else if case .failure(let error) = result {
                SystemToastCenter.shared.push(error: "Stop could not be saved: " + error.localizedDescription)
            }
        }
        pendingStopWrites[sessionId] = write
        return write
    }

}
