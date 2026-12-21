import MindCore
import MacNerves
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import SenseCore
// Blueprint: | `BodyChatCommands.swift` | Body-owned Mac admission, selection, commands and turn presentation without a mounted window |

@MainActor
extension NativeAgentEngine {
    public var selectedConversationID: String { faceActs.chat.activeChatSessionId }

    public func restoreChatSelection(_ choose: @MainActor () async throws -> String) async throws -> String {
        try await faceActs.chat.restoreSelection(choose)
    }
}

@MainActor
public final class BodyChatCommands: MacChatTurnPresentationPort {
    private let engine: NativeAgentEngine
    public private(set) var activeChatSessionId = ""
    public var macChatTurns: MacChatTurnRuntime { engine.turns.runtime }
    public var macChatClient: TurnRunner { engine.chatClient(profile: .mac) }
    public var knownChatSessionIDs: Set<String> { Set(engine.transcripts.sessions.map(\.id)) }
    private let selection = LatestRead()

    public init(engine: NativeAgentEngine) {
        self.engine = engine
        Task { await engine.countsStatus.observeToasts(SystemToastCenter.shared) }
    }

    fileprivate func restoreSelection(_ choose: @MainActor () async throws -> String) async throws -> String {
        _ = try await selection.read({
            let id = try await choose()
            guard engine.transcripts.sessions.contains(where: { $0.id == id && $0.archived != true }) else {
                throw FaceActRouter.failure("session_unavailable", "That conversation is not in the current index.")
            }
            return id
        }, publish: { id in select(id, userInitiated: false) })
        guard !activeChatSessionId.isEmpty else {
            throw FaceActRouter.failure("session_unavailable", "The selected conversation is no longer available.")
        }
        return activeChatSessionId
    }

    private func select(_ id: String, userInitiated: Bool) {
        activeChatSessionId = id
        UserDefaults.standard.set(id, forKey: "activeChatSessionId")
        if userInitiated { MacChatSelectionIntent.noteUserChoice() }
        MacChatUnreadSessions.shared.markRead(id)
    }

    public func handle(_ act: FaceAct, renderer: UUID? = nil, expectedStopRun: String? = nil) async throws -> FaceActReply {
        switch act {
        case .createConversation:
            let session = try await engine.transcripts.sessionTransactions.create(store: engine.transcripts)
            engine.transcripts.setMessages([], for: session.id)
            selection.write {
                activeChatSessionId = session.id
                UserDefaults.standard.set(session.id, forKey: "activeChatSessionId")
            }
            engine.deviceSync?.engine.requestChatTranscriptSnapshotPublication()
            return .accepted(session: session.id, turn: nil, operation: nil)
        case .selectConversation(let session, let userInitiated):
            let result: Result<String, Error> = await selection.read({
                do {
                    var found = try await engine.transcripts.readSessionIdentity(session)
                    if found == nil, session.count >= 8 {
                        let matches = try await engine.transcripts.readSessionIndex().filter { $0.id.lowercased().hasPrefix(session.lowercased()) }
                        if matches.count == 1 { found = matches.first }
                    }
                    guard let row = found, row.archived != true else {
                        throw FaceActRouter.failure("session_unavailable", "That conversation is not in the current index.")
                    }
                    return .success(row.id)
                } catch { return .failure(error) }
            }, publish: { read in
                if case .success(let id) = read { select(id, userInitiated: userInitiated) }
            })
            return .accepted(session: try result.get(), turn: nil, operation: nil)
        case .renameConversation(let session, let title):
            let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { throw FaceActRouter.failure("empty_title", "Enter a conversation title.") }
            let rows = try await engine.transcripts.readSessionIndex()
            guard let current = rows.first(where: { $0.id == session }) else {
                throw FaceActRouter.failure("session_unavailable", "That conversation is not in the current index.")
            }
            if current.title == clean { return try FaceActRouter.committed(current, identities: [session]) }
            let saved = try await engine.transcripts.update(id: session, title: clean)
            return await publishSessionMutation(saved)
        case .archiveConversation(let session):
            let changed = try await engine.archiveMacChatTranscript(port: self, sessionId: session) { id in
                _ = self.engine.transcripts.removeMessages(for: id)
            }
            if changed, activeChatSessionId == session {
                selection.write {
                    activeChatSessionId = ""
                    UserDefaults.standard.removeObject(forKey: "activeChatSessionId")
                }
            }
            return .result(.bool(changed))
        case .clearConversation(let session):
            var cleared = false
            defer { if cleared { engine.deviceSync?.engine.requestChatTranscriptSnapshotPublication() } }
            do { try await engine.clearMacChatTranscript(sessionId: session) { cleared = true } }
            catch {
                throw WireFailure(code: "clear_conversation", message: "The conversation clear did not fully settle.",
                    cause: error.localizedDescription, effects: cleared ? .known : .unknown)
            }
            return .committed(.init(identities: [session], value: .null, revision: nil, effects: .known, publicationFailure: nil))
        case .pinConversation(let session):
            let result = try await engine.transcripts.pinSession(session)
            return .result(.object(["changed": .bool(result.changed), "shared": .bool(result.shared)]))
        case .unpinConversation(let session):
            switch try await engine.transcripts.closePinnedTab(session) {
            case .closed(let encoded):
                let shared = await engine.transcripts.publishPins(encoded, includeTranscripts: false)
                return .result(.object(["changed": .bool(true), "shared": .bool(shared)]))
            case .refusedAlreadyUnpinned: return .result(.object(["changed": .bool(false)]))
            case .refusedInvalidSessionID: throw FaceActRouter.failure("invalid_session", "That conversation id is invalid.")
            }
        case .send(let request): return try await send(request, renderer: renderer)
        case .stop(let session, let expected):
            let sessions = try await engine.transcripts.readSessionIndex()
            let flights = await Task.detached { [engine] in engine.turns.inFlightTurns() }.value
            guard sessions.contains(where: { $0.id == session }) || macChatTurns.tasks[session] != nil
                || macChatTurns.busySessions.contains(session) || flights.contains(where: { $0.sessionId == session }) else {
                throw FaceActRouter.failure("session_unavailable", "That conversation has no checked session or running turn to stop.")
            }
            let runID: String?
            if let expected {
                guard macChatTurns.activeTurnIDsBySession[session] == expected,
                      let lifecycle = macChatTurns.lifecycle(for: session), lifecycle.identity.turnId == expected,
                      !lifecycle.presentation.isTerminal,
                      let flight = flights.first(where: {
                          $0.sessionId == session && $0.turnId == expected && (expectedStopRun == nil || $0.runId == expectedStopRun)
                      }) else {
                    return .result(.string("That turn had already finished, so nothing was stopped."))
                }
                runID = flight.runId
            } else {
                runID = nil
            }
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                stopChatStream(sessionId: session, runID: runID, didWrite: { done.resume(with: $0) })
            }
            ModuleLog.app("[face-act] stop request saved session=\(session)")
            return .acknowledged
        case .regenerate(let session, let message, let choice):
            let target = try await messageRow(message, session: session)
            if choice == .continueFromResults {
                let failed: @MainActor () async throws -> String? = { [engine, client = macChatClient] in
                    let tail = try await client.lastMessageID(sessionId: session)
                    let messages = try await engine.transcripts.loadMessages(sessionId: session, cached: false)
                    guard ChatTurnFailure.read(messages)?.message.id == target.id else {
                        throw FaceActRouter.failure("retry_target_changed",
                            "That failed reply is no longer the conversation's latest, so nothing was sent.")
                    }
                    return tail
                }
                _ = try await failed()
                return try await send(SendRequest(session: session, text: ChatTurnFailure.continuePrompt, attachments: [],
                    expectedSelection: nil, options: .init(hideUserBubble: false)), renderer: renderer, stillCurrent: failed)
            }
            if target.metadata?.providerRefusal == true {
                throw FaceActRouter.failure("outcome_unknown", "Inspect this rejected turn before sending another request.")
            }
            var failure: Error?
            let result = await engine.regenerateMacChatResponse(port: self, target: target, sessionId: session, parent: nil,
                syntheticPrefix: MacChatTurnRuntime.syntheticErrorIDPrefix, client: engine.chatClient(profile: .mac),
                presentFailure: { failure = $0 }, didComplete: {}, renderer: renderer)
            if let failure { throw failure }
            switch result {
            case .refused(let detail): return .refused(FaceActRouter.failure("retry_refused", detail))
            case .outcome(let identity, let phase):
                return .result(.object(["session": .string(identity.sessionId), "turn": .string(identity.turnId),
                    "phase": phase.map { .string($0.rawValue) } ?? .null]))
            }
        case .revise(let session, let message, let from, let text):
            let target = try await messageRow(message, session: session)
            let hers = from.trimmingCharacters(in: .whitespacesAndNewlines)
            guard target.role == "assistant", !target.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !hers.isEmpty else {
                throw FaceActRouter.failure("revision_unavailable", "Only the agent's messages with words can be revised.")
            }
            guard text.trimmingCharacters(in: .whitespacesAndNewlines) != hers else {
                throw FaceActRouter.failure("revision_unchanged", "The words are unchanged. Edit them, then send the revision.")
            }
            let revision = UserEye.Revision(message: message, hers: hers, theirs: text)
            try UserEye.hold(revision, dataRoot: engine.dataRoot, sessionID: session)
            do {
                let reply = try await send(SendRequest(session: session, text: text, attachments: [],
                    expectedSelection: nil, options: .init(hideUserBubble: false)), renderer: renderer)
                if case .refused = reply { UserEye.release(revision, dataRoot: engine.dataRoot, sessionID: session) }
                return reply
            } catch {
                UserEye.release(revision, dataRoot: engine.dataRoot, sessionID: session)
                throw error
            }
        case .appendSlashHelp(let session):
            engine.transcripts.appendMessage(ChatMessage(sessionId: session, role: "assistant", content: ChatSlashCommandRegistry.helpText()), to: session)
            return .acknowledged
        default: throw FaceActRouter.failure("wrong_owner", "This act does not belong to the body chat owner.")
        }
    }

    private func send(_ request: SendRequest, renderer: UUID?, stillCurrent: (@MainActor () async throws -> String?)? = nil) async throws -> FaceActReply {
        ModuleLog.app("[face-act] send received")
        let rows = try await engine.transcripts.readSessionIndex()
        let target = request.session ?? activeChatSessionId
        guard rows.contains(where: { $0.id == target && $0.archived != true }) else {
            throw FaceActRouter.failure("session_unavailable", "Choose an available conversation before sending. The draft is preserved.")
        }
        if let expected = request.expectedSelection, expected != activeChatSessionId {
            throw FaceActRouter.failure("selection_changed", "The selected conversation changed before send. The draft is preserved.")
        }
        guard target != Happening.stream else {
            throw FaceActRouter.failure("thoughts_are_mine", "This is my Thoughts stream, which only I write in. Choose your conversation to send this. The draft is preserved.")
        }
        guard !request.options.hasUnsupportedOptions else {
            throw FaceActRouter.failure("send_options_unavailable", "Save the chat choice before sending; a continuation must enter through its owner.")
        }
        let attachments = try await Self.readAttachments(request.attachments)
        let started = await startChatTurn(request.text, attachments: ChatAttachmentTypeResolver.submittingSpeech(attachments, text: request.text),
            sessionId: target, hideUserBubble: request.options.hideUserBubble, requireActiveSession: request.session == nil,
            expectedSelection: request.expectedSelection, renderer: renderer, awaitAdmission: request.options.awaitsAdmission == true,
            stillCurrent: stillCurrent, userMessageID: request.messageID)
        switch started.acceptance {
        case .rejected(let message): return .refused(FaceActRouter.failure("send_refused", message))
        case .accepted(let session):
            ModuleLog.app("[face-act] send accepted session=\(session)")
            return try await anchor(session: session, turn: started.turnId)
        }
    }

    @concurrent public nonisolated static func readAttachments(_ values: [FaceAttachment]) async throws -> [MultimodalAttachment] {
        try values.map { value in
            let bytes: Data
            if let carried = value.bytes { bytes = carried }
            else if let resource = value.resource {
                let url: URL
                do { url = try resource.resolveURL() }
                catch ResourceGrant.ResolutionError.stale {
                    throw FaceActRouter.failure("attachment_grant_stale", "Choose the attachment again; its file grant is stale.")
                }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                bytes = try Data(contentsOf: url)
            } else { throw FaceActRouter.failure("attachment_unavailable", "The attachment contains neither bytes nor a file grant.") }
            guard value.byteCount == bytes.count else { throw FaceActRouter.failure("attachment_changed", "The attachment changed before send.") }
            var made = MultimodalAttachment(id: value.id, type: value.transcriptType, base64: bytes.base64EncodedString(), mime: value.mimeType,
                name: value.name, byteSize: bytes.count)
            made.utterance = value.utterance
            return made
        }
    }

    private func messageRow(_ id: String, session: String) async throws -> ChatMessage {
        let messages = try await engine.transcripts.loadMessages(sessionId: session, cached: false)
        guard let row = messages.first(where: { $0.id == id }) else {
            throw FaceActRouter.failure("message_unavailable", "That message is absent from the checked transcript.")
        }
        return row
    }

    private func anchor(session: String, turn: String? = nil) async throws -> FaceActReply {
        var issue: WireFailure?
        do {
            let root = engine.dataRoot
            try await Task.detached {
                let checked = try SessionConversation.checkedKind(session, dataRoot: root) ?? .unclassified
                _ = try await ConversationAnchor.publish(sessionId: session, source: "app", conversationKind: checked, dataRoot: root)
            }.value
        } catch {
            issue = WireFailure(code: "anchor_publication", message: "The conversation was accepted, but its shared anchor could not be published.",
                cause: error.localizedDescription, effects: .known)
        }
        if let issue {
            return .committed(.init(identities: [session], value: .object(["session": .string(session),
                "turn": turn.map(PartFace.Value.string) ?? .null]), revision: nil, effects: .known, publicationFailure: issue))
        }
        engine.deviceSync?.engine.requestChatTranscriptSnapshotPublication()
        return .accepted(session: session, turn: turn, operation: nil)
    }

    private func publishSessionMutation(_ session: NativeAgentShared.ChatSession) async -> FaceActReply {
        let issue: WireFailure?
        do { _ = try await engine.transcripts.readSessionIndex(); issue = nil }
        catch { issue = WireFailure(code: "session_publication", message: "The title was saved, but the conversation index could not be read.",
            cause: error.localizedDescription, effects: .known) }
        engine.deviceSync?.engine.requestChatTranscriptSnapshotPublication()
        return .committed(.init(identities: [session.id], value: .string(session.title), revision: nil, effects: .known, publicationFailure: issue))
    }

    public func chatHasConversationRows(sessionId: String) throws -> Bool {
        FirstRunWelcomeTransaction.hasConversationRows(try engine.transcripts.completeDisplayedMessages(for: sessionId),
            syntheticErrorIDPrefix: MacChatTurnRuntime.syntheticErrorIDPrefix)
    }
    public func captureMacWorkContinuation(_ text: String, taskReference: String) async -> MacWorkContinuation? {
        guard UserMessageIntentSignals.isTakeOver(text) else { return nil }
        guard let capture = MacWorkContinuation.capture else { return .unsupported("continuation_capture_unavailable", taskReference: taskReference) }
        return await capture(text, taskReference)
    }
    public func animateMacChatMutation(_ mutation: () -> Void) { mutation() }
    public func presentMacChatTurn(_ event: MacChatTurnPresentationEvent) {
        switch event {
        case .status(let text): SystemToastCenter.shared.push(info: text)
        }
    }
    public func recordMacControlHandoff(text: String, reply: String, sessionId: String, turn: Turn) async throws {
        try await engine.chatClient(profile: .mac).recordControlHandoff(message: text, reply: reply, sessionId: sessionId, surface: "chat", turn: turn)
        _ = try await engine.transcripts.refreshMessages(sessionId: sessionId, cached: false)
    }
    public func cancelICloudChatTurnForControlHandoff(sessionId: String) { _ = engine.deviceSync?.engine.cancelActiveChatTask(for: sessionId) }
    public func showMacChatUserBubble(_ text: String, attachments: [MultimodalAttachment], sessionId: String, turn: Turn) {
        engine.showMacChatUserBubble(text, attachments: attachments, sessionId: sessionId, turn: turn, port: self)
    }
    public func runMacChatTurnBody(_ text: String, attachments: [MultimodalAttachment], sessionId: String, generation: Int,
        hideUserBubble: Bool, activityIdentity: MacChatTurnIdentity, turn: Turn) async {
        await engine.runMacChatTurnBody(text, attachments: attachments, sessionId: sessionId, generation: generation,
            hideUserBubble: hideUserBubble, activityIdentity: activityIdentity, turn: turn, port: self, client: macChatClient,
            missingProviderGuidance: nil, errorAdvice: UserFacingError.advice, finishReplyPresentation: {})
    }
}
