import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `EngineICloudIncomingTurnPort.swift` | Admit and settle incoming CloudKit turns |

@MainActor
public struct EngineICloudIncomingTurnPort: ICloudIncomingTurnPort {
    private let engine: NativeAgentEngine
    private let client: @MainActor @Sendable () -> TurnRunner
    private let presentation: @MainActor @Sendable () throws -> any MacChatTurnPresentationPort

    public init(engine: NativeAgentEngine, client: @escaping @MainActor @Sendable () -> TurnRunner,
                presentation: @escaping @MainActor @Sendable () throws -> any MacChatTurnPresentationPort) {
        self.engine = engine
        self.client = client
        self.presentation = presentation
    }
    public func residentChatClient() -> TurnRunner {
        client()
    }

    public func helperReply(message: String, sessionID: String, attachments: [NativeAgentShared.MultimodalAttachment], fileAccess: String,
                            progress: TurnEventSink?, turn: Turn) async throws -> ChatResponse {
        guard let id = BotDefinition.id(forSession: sessionID) else { throw BotRunnerError.cannotRun("invalid helper session id") }
        let bot = try BotDefinitionStore(dataRoot: engine.dataRoot).get(id)
        let reply = try await engine.standingBotSession(admitted: true, attachments: attachments, fileAccess: fileAccess, progress: progress)(
            bot, message, turn, .init(), .init())
        return StandingBotContinuity.response(reply, sessionID: sessionID,
            runID: turn.run)
    }

    public func handed(_ words: String, in sessionID: String) async -> InHand? {
        await engine.told(.handedFromPhone(words), in: sessionID)
    }

    public func pointed(_ held: InHand, in sessionID: String) async -> InHand? {
        await engine.told(fromPhone: held, in: sessionID)
    }

    public func completed(sessionID: String?) {
        ChatTurnCompleted.post(sessionID: sessionID)
    }

    public func controlHandoffGeneration(sessionID: String) -> Int {
        engine.turns.runtime.controlHandoffGenerations[sessionID] ?? 0
    }

    public func holdsMessageAfterControlHandoff(sessionID: String, receivedAtGeneration: Int, sentAt: Date) -> Bool {
        let runtime = engine.turns.runtime
        if (runtime.controlHandoffGenerations[sessionID] ?? 0) != receivedAtGeneration { return true }
        guard let handoffSentAt = runtime.phoneControlHandoffSentAt[sessionID] else { return false }
        return sentAt < handoffSentAt
    }

    public func awaitPendingChatStop(sessionID: String) async {
        while let pending = engine.turns.runtime.pendingStopWrites[sessionID] {
            await pending.value
        }
    }

    public func stopChatForControlHandoff(sessionID: String, messageDate: Date) async throws -> String {
        let appModel = try presentation()
        let turns = engine.turns
        let sync = engine.deviceSync!
        let runIDs = sync.engine.chatRunIDsForControlHandoff(for: sessionID)
        let activity = turns.lifecycle(for: sessionID)?.presentation.currentAction
        turns.runtime.phoneControlHandoffSentAt[sessionID] = max(
            turns.runtime.phoneControlHandoffSentAt[sessionID] ?? messageDate, messageDate
        )
        await appModel.releaseControlForHandoff(sessionId: sessionID) {
            if !runIDs.isEmpty { _ = sync.engine.cancelActiveChatTask(for: sessionID, runIDs: runIDs) }
        }
        return UserMessageIntentSignals.controlHandoffReply(lastActivity: activity)
    }
}
