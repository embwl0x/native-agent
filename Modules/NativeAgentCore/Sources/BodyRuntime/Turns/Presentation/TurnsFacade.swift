import SenseCore
import Foundation
import Observation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import DeskCore
import MacNerves
// Blueprint: | `TurnsFacade.swift` | Operational turn/Stop facade, off-main face publication and independent read-only panes |

extension TurnSessionsFace {
    struct Published: BodySignal {}
}

@MainActor
@Observable
private final class StreamingBubbleSlot {
    var messageID: String?
}

@MainActor
@Observable
public final class TurnsFacade {
    public nonisolated let dataRoot: URL
    nonisolated let jobStore: AgentJobStore
    nonisolated let bodyField: BodyField?
    private nonisolated let pages: PartFaces
    public nonisolated let runtime: MacChatTurnRuntime

    @discardableResult
    public func readAgentScreen(room: String, scope: String) async -> String {
        let invocation = ChatToolInvocation().with(\.bodyField, bodyField)
        let execution = AppActionExecution(invocation: invocation, deadlines: invocation.deadlines,
            turnWork: .init(toolInvocation: invocation))
        let host = AppToolExecutor.authoredProgramHost(dataRoot: dataRoot, jobStore: jobStore, turn: nil, execution: execution) { _, _, _, _ in
            nil
        }
        let preview = invocation.with(\.programHost, host)
        return await AgentScreenPreview.paneText(room, pages: pages, root: dataRoot, scope: scope, jobs: jobStore, invocation: preview)
    }

    public var activityDidChange: (@MainActor () -> Void)? {
        get { runtime.activityDidChange }
        set { runtime.activityDidChange = newValue }
    }
    public var busySessions: Set<String> {
        get { runtime.busySessions }
        set { runtime.busySessions = newValue }
    }
    public var streamingSessions: Set<String> {
        get { runtime.streamingSessions }
        set { runtime.streamingSessions = newValue }
    }
    public var replyingSessions: Set<String> {
        get { runtime.replyingSessions }
        set { runtime.replyingSessions = newValue }
    }
    public var tasks: [String: Task<Void, Never>] {
        get { runtime.tasks }
        set { runtime.tasks = newValue }
    }
    public var taskGenerations: [String: Int] {
        get { runtime.taskGenerations }
        set { runtime.taskGenerations = newValue }
    }
    public var lifecycleBySession: [String: MacChatTurnLifecycleState] {
        get { runtime.lifecycleBySession }
        set { runtime.lifecycleBySession = newValue }
    }
    public var screenPreviewBySession: [String: TurnFace.Preview] {
        get { runtime.screenPreviewBySession }
        set { runtime.screenPreviewBySession = newValue }
    }
    public var activeTurnIDsBySession: [String: String] {
        get { runtime.activeTurnIDsBySession }
        set { runtime.activeTurnIDsBySession = newValue }
    }
    public var lifecycleStore: MacChatTurnLifecycleStore {
        get { runtime.lifecycleStore }
        set { runtime.lifecycleStore = newValue }
    }
    @ObservationIgnored public var streamingTexts: [String: String] = [:]
    @ObservationIgnored private var streamingBubbles: [String: StreamingBubbleSlot] = [:]
    @ObservationIgnored var turnFacePublication: Task<Void, Never>?
    @ObservationIgnored var turnFaceProjection: TurnFaceProjection?
    @ObservationIgnored var pendingTurnFaceInput: TurnFaceProjection.Input?
    @ObservationIgnored var turnFlightObserver: (any NSObjectProtocol)?
    @ObservationIgnored var approvalFaceChanges: Task<Void, Never>?
    @ObservationIgnored var screenPreviewPublication: Task<Void, Never>?

    isolated deinit {
        if let turnFlightObserver { NotificationCenter.default.removeObserver(turnFlightObserver) }
        approvalFaceChanges?.cancel()
    }

    public nonisolated init(dataRoot: URL, pages: PartFaces, jobStore: AgentJobStore, bodyField: BodyField? = nil) {
        self.jobStore = jobStore
        self.bodyField = bodyField
        self.pages = pages
        self.dataRoot = dataRoot
        self.runtime = MacChatTurnRuntime(dataRoot: dataRoot)
    }


    public func streamingBubbleID(for sessionID: String) -> String? {
        streamingSlot(for: sessionID).messageID
    }

    public func setStreamingBubbleID(_ messageID: String?, for sessionID: String) {
        let slot = streamingSlot(for: sessionID)
        if slot.messageID != messageID { slot.messageID = messageID }
    }

    public var activeStreamingBubbleIDs: Set<String> {
        Set(streamingBubbles.values.compactMap(\.messageID))
    }

    private func streamingSlot(for sessionID: String) -> StreamingBubbleSlot {
        if let slot = streamingBubbles[sessionID] { return slot }
        let slot = StreamingBubbleSlot()
        streamingBubbles[sessionID] = slot
        return slot
    }

    public func lifecycle(for sessionId: String) -> MacChatTurnLifecycleState? {
        lifecycleBySession[sessionId]
    }

    public func isReplyTextSettled(_ sessionId: String) -> Bool {
        runtime.lifecycle(for: sessionId)?.replyTextSettled == true
    }

    public var visiblyWorkingSessionIDs: Set<String> {
        busySessions.union(streamingSessions).filter { !isReplyTextSettled($0) }
    }


    @discardableResult
    public func finishRuntime(sessionId: String, generation: Int) -> Bool {
        runtime.finishRuntime(sessionId: sessionId, generation: generation)
    }

    public func clearStreamingBubbleState(_ sessionId: String) {
        streamingTexts[sessionId] = nil
        setStreamingBubbleID(nil, for: sessionId)
        replyingSessions.remove(sessionId)
    }


    public nonisolated func stop(sessionId: String) async throws {
        try await ChatCancelFlag.save(ChatCancelFlag.request(dataRoot: dataRoot, sessionId: sessionId))
    }

    public nonisolated func inFlightRunIDs() -> Set<String> {
        ChatCancelFlag.inFlightRunIDs()
    }

    public nonisolated func inFlightTurns() -> [ChatCancelFlag.InFlightTurn] {
        ChatCancelFlag.inFlightTurns(dataRoot: dataRoot)
    }
}
