import Foundation
import NativeAgentShared
import NativeAgentCore
import BodyRuntime
import SenseCore
import MindCore
// Blueprint: | `AppModel+ChatActions.swift` | Chat mutations, regeneration and turn admission through `MacChatTurnRuntime`. |

struct AppMutationResult: Equatable, Sendable {
    let succeeded: Bool
    let userMessage: String
    var cause: String?

    var agentMessage: String { UserFacingError.forAgent(userMessage, cause: cause) }

    static func success(_ message: String) -> Self {
        Self(succeeded: true, userMessage: message)
    }

    static func failure(_ message: String, cause: String? = nil) -> Self {
        Self(succeeded: false, userMessage: message, cause: cause)
    }
}

@MainActor
extension AppModel {
    @discardableResult
    func clearActiveChatMessages(sessionId: String? = nil) async -> AppMutationResult {
        let clearingSessionID = sessionId ?? activeChatSessionId
        guard !clearingSessionID.isEmpty else {
            statusText = "Clear failed: no active chat session"
            return .failure(statusText, cause: statusCause)
        }
        var transcriptCleared = false
        defer {
            if transcriptCleared {
                NativeAgentEngine.liveDeviceSync.engine.requestChatTranscriptSnapshotPublication()
            }
        }
        do {
            try await engine.clearMacChatTranscript(
                sessionId: clearingSessionID,
                didClear: { transcriptCleared = true }
            )
            statusText = "Chat messages cleared"
            publishChatSnapshot()
            return .success(statusText)
        } catch let error as ChatMessageClearError {
            switch error {
            case .transcriptClearedMetadataNotSaved:
                ModuleLog.app("%@", "[chat] clear: \(error.localizedDescription)")
                setFailureStatus("Messages were cleared, but the chat list didn't save. Try again in a moment.", cause: error)
            case .transcriptVersionExhausted:
                statusText = error.localizedDescription
            }
            publishChatSnapshot()
            return .failure(statusText, cause: statusCause)
        } catch {
            if transcriptCleared { ModuleLog.app("%@", "[chat] reload after clear failed: \(error)") }
            setFailureStatus(transcriptCleared
                ? "Messages were cleared, but the chat couldn't reload. " + UserFacingError.advice(for: error)
                : UserFacingError.message(error, action: "clear this chat"), cause: error)
            return .failure(statusText, cause: statusCause)
        }
    }


    func regenerateChatResponse(_ message: ChatMessage, parent: Turn?) async {
        let sessionId = message.sessionId ?? activeChatSessionId
        await engine.regenerateMacChatResponse(
            port: self,
            target: message, sessionId: sessionId, parent: parent,
            syntheticPrefix: Self.syntheticErrorIDPrefix,
            client: macChatClient,
            presentFailure: { [self] in setFailureStatus($0, action: "try that again") },
            didComplete: {
                ChatTurnCompleted.post(sessionID: sessionId)
            }
        )
    }

    func writeScratch(key: String, value: String, sessionId: String? = nil) async -> AppMutationResult {
        do {
            let sessionId = sessionId ?? (activeChatSessionId.isEmpty ? nil : activeChatSessionId)
            let outcome = try await macChatTurns.writeMacChatScratch(key: key, value: value, sessionId: sessionId)
            statusText = outcome.message
            return outcome.succeeded ? .success(statusText) : .failure(statusText, cause: statusCause)
        } catch {
            setFailureStatus(error, action: "write that scratch note")
            return .failure(statusText, cause: statusCause)
        }
    }

    @MainActor
    @discardableResult
    func archiveActiveChat(sessionId: String? = nil) async -> AppMutationResult {
        let archivingId = sessionId ?? activeChatSessionId
        guard !archivingId.isEmpty else {
            statusText = "Archive failed: no active chat session"
            return .failure(statusText, cause: statusCause)
        }
        do {
            guard try await engine.archiveMacChatTranscript(
                port: self,
                sessionId: archivingId,
                prunePresentation: { [self] sessionId in
                    await pruneSessionChatState(sessionId)
                }
            ) else {
                statusText = "Archive failed: that chat session is no longer available"
                return .failure(statusText, cause: statusCause)
            }
            if activeChatSessionId == archivingId {
                chatSelectionGeneration += 1
                activeChatSessionId = ""
                try await selectAutomaticChatSession()
            }
            statusText = "Chat archived"
            publishChatSnapshot()
            return .success(statusText)
        } catch {
            setFailureStatus(error, action: "archive this chat")
            return .failure(statusText, cause: statusCause)
        }
    }

    @MainActor
    func startActiveChatTurn(
        _ text: String,
        attachments: [MultimodalAttachment] = [],
        expectedSessionId: String? = nil
    ) async -> MacChatTurnAcceptance {
        let activityAt = Date()
        guard let targetSessionId = readyActiveChatSessionId() else {
            return rejectChatTurn(activeChatReadinessFailureMessage())
        }
        if let expectedSessionId,
           expectedSessionId.isEmpty || expectedSessionId != targetSessionId {
            return rejectChatTurn("The active chat changed before send. Your message was not sent.")
        }
        return publishConversationAnchor(for: await startChatTurn(
            text,
            attachments: ChatAttachmentTypeResolver.submittingSpeech(attachments, text: text),
            sessionId: targetSessionId,
            hideUserBubble: false,
            requireActiveSession: true
        ).acceptance, activityAt: activityAt)
    }

    @discardableResult
    func publishConversationAnchor(for acceptance: MacChatTurnAcceptance, activityAt: Date = Date()) -> MacChatTurnAcceptance {
        let sessionId: String
        switch acceptance {
        case .accepted(let id): sessionId = id
        case .rejected: return acceptance
        }
        publishConversationAnchor(sessionId: sessionId, conversationKind: nil, activityAt: activityAt)
        return acceptance
    }

    func publishConversationAnchor(sessionId: String, conversationKind: ChatThreadKind?, activityAt: Date) {
        let dataRoot = engine.dataRoot
        Task { @MainActor in
            do {
                _ = try await settle {
                    let kind = try conversationKind ?? SessionConversation.checkedKind(sessionId, dataRoot: dataRoot) ?? .unclassified
                    return try await ConversationAnchor.publish(sessionId: sessionId, source: "app",
                        conversationKind: kind, dataRoot: dataRoot, now: activityAt)
                }
            } catch {
                let line = "Your chat is ready, but its shared conversation couldn't be updated. Other surfaces may still open the previous conversation."
                setFailureStatus(line, cause: error)
                systemToasts.push(error: UserFacingError.forAgent(line, cause: error.localizedDescription))
            }
        }
    }

    @MainActor
    @discardableResult
    func sendChat(
        _ text: String,
        attachments: [MultimodalAttachment] = [],
        sessionId: String? = nil,
        hideUserBubble: Bool = false,
        requireIdleAndEmpty: Bool = false
    ) async -> MacChatTurnAcceptance {
        let activityAt = Date()
        let started: MacChatStartedTurn
        if let sessionId, !sessionId.isEmpty {
            started = await startChatTurn(
                text,
                attachments: attachments,
                sessionId: sessionId,
                hideUserBubble: hideUserBubble,
                requireActiveSession: false,
                requireIdleAndEmpty: requireIdleAndEmpty
            )
        } else {
            guard let targetSessionId = readyActiveChatSessionId() else {
                return rejectChatTurn(activeChatReadinessFailureMessage())
            }
            started = await startChatTurn(
                text,
                attachments: attachments,
                sessionId: targetSessionId,
                hideUserBubble: hideUserBubble,
                requireActiveSession: true,
                requireIdleAndEmpty: requireIdleAndEmpty
            )
        }
        if !hideUserBubble { publishConversationAnchor(for: started.acceptance, activityAt: activityAt) }
        await started.task?.value
        return started.acceptance
    }

    @MainActor
    private func readyActiveChatSessionId() -> String? {
        let sessionId = activeChatSessionId
        guard !sessionId.isEmpty,
              engine.transcripts.sessions.contains(where: { $0.id == sessionId })
        else { return nil }
        return sessionId
    }

    @MainActor
    private func activeChatReadinessFailureMessage() -> String {
        if engine.transcripts.sessionTransactions.loadInFlight || engine.transcripts.sessions.isEmpty {
            return "Chat is still starting. Your message was not sent."
        }
        return "No active chat session. Your message was not sent."
    }

    @MainActor
    private func rejectChatTurn(_ message: String) -> MacChatTurnAcceptance {
        statusText = message
        return .rejected(message: message)
    }

    static let syntheticErrorIDPrefix = MacChatTurnRuntime.syntheticErrorIDPrefix

}
