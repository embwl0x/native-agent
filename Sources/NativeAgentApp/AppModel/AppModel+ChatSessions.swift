import Foundation
import NativeAgentShared
import NativeAgentCore
import MindCore
import BodyRuntime
import SenseCore
// Blueprint: | `AppModel+ChatSessions.swift` | `AppModel`: Checked chat session transactions |

@MainActor
extension AppModel: MacChatSessionSelectionPort {
    @discardableResult
    func loadChatState() async -> String? {
        if chatStartup == nil {
            chatStartup = Task {
                do {
                    let selected = try await engine.restoreChatSelection {
                        try await self.resolveChatSelection(startup: true)
                    }
                    activeChatSessionId = selected
                    chatStateLoadFailed = false
                    Task(priority: .utility) { await self.finishChatStartup() }
                    return true
                } catch {
                    chatStartup = nil
                    chatStateLoadFailed = true
                    setFailureStatus(error, action: "load your chats")
                    return false
                }
            }
        }
        guard await chatStartup?.value == true else { return nil }
        let selected = engine.selectedConversationID
        guard !selected.isEmpty else {
            chatStartup = nil
            statusText = "The selected conversation is no longer available."
            return nil
        }
        return selected
    }

    private func finishChatStartup() async {
        do { _ = try await engine.transcripts.readSessionIndex() }
        catch { setFailureStatus(error, action: "refresh the conversation list") }
        await settleChatIndex()
    }

    func reloadChatState() async {
        await engine.transcripts.sessionTransactions.load {
            do {
                let generation = chatSelectionGeneration
                let selected = try await resolveChatSelection(startup: false)
                guard generation == chatSelectionGeneration else { return }
                activeChatSessionId = selected
                await settleChatIndex()
                guard generation == chatSelectionGeneration, activeChatSessionId == selected else { return }
                try await engine.transcripts.refreshMessages(sessionId: selected)
                guard activeChatSessionId == selected else { return }
                chatStateLoadFailed = false
            } catch {
                chatStateLoadFailed = true
                setFailureStatus(error, action: "load your chats")
            }
        }
    }

    @MainActor
    func refreshChatSessionIndex() async {
        let transactions = engine.transcripts.sessionTransactions
        var needsReplacement = false
        var admittedIndex: [ChatSession]?
        _ = await transactions.indexRead.read({ () async -> Result<[ChatSession], Error> in
        do {
            let refreshed = try await engine.transcripts.list()
            if !engine.turns.runtime.chatTurnLifecycleRepairCompleted {
                await repairChatTurnLifecyclesIfNeeded(knownSessionIds: Set(refreshed.lazy.map(\.id))) { identity in
                    await self.readCanonicalChatTurnTerminalProof(identity: identity)
                }
            }
            return .success(refreshed)
        } catch { return .failure(error) }
        }, publish: { result in
        switch result {
        case .success(let refreshed):
            let changed = refreshed != engine.transcripts.sessions
            engine.transcripts.publishSessionIndexRead(refreshed)
            guard changed else { return }
            admittedIndex = refreshed
            if !activeChatSessionId.isEmpty, !refreshed.contains(where: { $0.id == activeChatSessionId && $0.archived != true }) {
                chatSelectionGeneration += 1
                activeChatSessionId = ""
                needsReplacement = true
            }
        case .failure(let error):
            engine.transcripts.publishSessionIndexFailure(error)
        }
        })
        if let admittedIndex, engine.transcripts.sessions == admittedIndex {
            await pruneStaleSessionChatState(knownSessionIds: Set(admittedIndex.lazy.map(\.id)))
        }
        if needsReplacement {
            do { try await selectAutomaticChatSession() }
            catch { setFailureStatus(error, action: "open your conversation") }
        }
    }

    func selectAutomaticChatSession() async throws {
        let generation = chatSelectionGeneration
        let resolved = try await engine.transcripts.sessionTransactions.reconcileStartupSession(
            store: engine.transcripts, anchorSessionId: engine.transcripts.conversationAnchor?.sessionId,
            currentSelection: activeChatSessionId)
        guard generation == chatSelectionGeneration else { return }
        await selectChatSession(resolved.session, userInitiated: false)
    }

    private func resolveChatSelection(startup: Bool) async throws -> String {
        let generation = chatSelectionGeneration
        if engine.doctor.health?.reachable != true {
            Task { [engine] in await engine.doctor.refreshHealth() }
        }
        let transcripts = engine.transcripts
        _ = try await transcripts.readSessionIndex(identitiesOnly: startup)
        let current = startup ? engine.selectedConversationID : ""
        let remembered = current.isEmpty ? activeChatSessionId : current
        if generation != chatSelectionGeneration { return activeChatSessionId }
        if (!current.isEmpty || MacChatSelectionIntent.userChoseThisLaunch),
           transcripts.sessions.contains(where: { $0.id == remembered && $0.archived != true }) {
            return remembered
        }
        let reconciled = try await transcripts.sessionTransactions.reconcileStartupSession(
            store: transcripts, anchorSessionId: transcripts.conversationAnchor?.sessionId,
            currentSelection: remembered.isEmpty ? UserDefaults.standard.string(forKey: "activeChatSessionId") : remembered)
        return generation == chatSelectionGeneration ? reconciled.session.id : activeChatSessionId
    }

    private func settleChatIndex() async {
        let generation = chatSelectionGeneration
        let index = engine.transcripts.sessions
        let knownSessionIds = Set(index.lazy.map(\.id))
        await repairChatTurnLifecyclesIfNeeded(knownSessionIds: knownSessionIds) { identity in
            await self.readCanonicalChatTurnTerminalProof(identity: identity)
        }
        guard generation == chatSelectionGeneration, engine.transcripts.sessions == index else { return }
        await pruneStaleSessionChatState(knownSessionIds: knownSessionIds)
    }

    func selectChatSession(_ session: ChatSession) async {
        await selectChatSession(session, userInitiated: true)
    }

    @MainActor
    func selectChatSession(_ session: ChatSession, userInitiated: Bool) async {
        await engine.transcripts.sessionTransactions.select(
            session.id, userInitiated: userInitiated, port: self,
            store: engine.transcripts, presentStatus: { statusText = $0 }
        ) { [engine] requestedId in
            let pulledDot = await engine.agents.refreshDotSession(requestedId)
            try await engine.transcripts.refreshMessages(sessionId: requestedId, cached: !pulledDot)
        }
    }

    @MainActor
    func commitChatSessionSelection(_ requestedId: String) {
        activeChatSessionId = requestedId
    }

    @MainActor
    func newChatSession() async {
        let activityAt = Date()
        do {
            let session = try await engine.transcripts.sessionTransactions.create(store: engine.transcripts)
            publishConversationAnchor(sessionId: session.id, conversationKind: .direct, activityAt: activityAt)
            MacChatSelectionIntent.noteUserChoice()
            chatSelectionGeneration += 1
            engine.transcripts.setMessages([], for: session.id)
            activeChatSessionId = session.id
            await refreshChatSessionIndex()
            statusText = "New chat session ready"
        } catch {
            setFailureStatus(error, action: "start a new chat")
        }
    }

    @MainActor
    func renameChatSession(id sessionId: String, title: String) async {
        await engine.transcripts.sessionTransactions.rename(id: sessionId, title: title, store: engine.transcripts) { [self] in
            statusText = $0
        }
    }
}

extension AppModel: QuietChatSessionCommandPort {
    var dataRootOverride: URL? { engine.dataRoot }
    var chatSessionTransactions: MacChatSessionTransactions { engine.transcripts.sessionTransactions }
    var chatCommandTranscripts: TranscriptsFacade { engine.transcripts }
    var quietPinnedChatSessionIDs: [String] { engine.transcripts.pinnedSessionIDs }
    func unpinQuietChatSession(_ sessionId: String) async -> Bool? {
        do {
            switch try await engine.transcripts.closePinnedTab(sessionId) {
            case .closed: return true
            case .refusedAlreadyUnpinned: return false
            case .refusedInvalidSessionID: return nil
            }
        } catch { return nil }
    }

    func clearQuietChatMessages(sessionId: String) async -> (succeeded: Bool, agentMessage: String) {
        let result = await clearActiveChatMessages(sessionId: sessionId)
        return (result.succeeded, result.agentMessage)
    }
    func archiveQuietChat(sessionId: String) async -> (succeeded: Bool, agentMessage: String) {
        let result = await archiveActiveChat(sessionId: sessionId)
        return (result.succeeded, result.agentMessage)
    }
    func exportQuietChat(session: NativeAgentShared.ChatSession?, sessionId: String, messages: [ChatMessage]) async throws -> ChatExportResult {
        try await ChatExport.export(session: session, sessionId: sessionId, messages: messages,
                                    gap: try await engine.transcripts.loadTranscript(sessionId: sessionId, cached: true).gap,
                                    views: await engine.panes.drawings(session: sessionId, views: messages.flatMap { $0.metadata?.views ?? [] }))
    }
    func isQuietSyntheticNotice(_ message: ChatMessage) -> Bool {
        message.id.hasPrefix(Self.syntheticErrorIDPrefix)
    }
    func regenerateAssistantMessage(_ message: ChatMessage, parent: Turn) async {
        await regenerateChatResponse(message, parent: parent)
    }
}
