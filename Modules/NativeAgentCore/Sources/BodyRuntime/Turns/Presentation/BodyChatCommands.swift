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

    public var unsentSpeech: UnsentSpeech { faceActs.chat.unsentSpeech }

    public var readAloud: ReadAloud { faceActs.chat.readAloud }

    public func restoreChatSelection(_ choose: @MainActor () async throws -> String) async throws -> String {
        try await faceActs.chat.restoreSelection(choose)
    }
}

@MainActor
public final class BodyChatCommands: MacChatTurnPresentationPort {
    private let engine: NativeAgentEngine
    public private(set) var activeChatSessionId = "" {
        didSet { if oldValue != activeChatSessionId { readAloud.leavingConversation() } }
    }
    public var macChatTurns: MacChatTurnRuntime { engine.turns.runtime }
    public var macChatClient: TurnRunner { engine.chatClient(profile: .mac) }
    public var knownChatSessionIDs: Set<String> { Set(engine.transcripts.sessions.map(\.id)) }
    private let selection = LatestRead()
    let unsentSpeech: UnsentSpeech
    let readAloud: ReadAloud

    public init(engine: NativeAgentEngine) {
        self.engine = engine
        unsentSpeech = UnsentSpeech(engine: engine)
        readAloud = ReadAloud(engine: engine)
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
    }

    public func handle(_ act: FaceAct, renderer: UUID? = nil, expectedStopRun: String? = nil) async throws -> FaceActReply {
        switch act {
        case .createConversation(let asked):
            guard UUID(uuidString: asked) != nil else {
                throw FaceActRouter.failure("invalid_session", "That conversation id is invalid.")
            }
            let session = try await selection.read({
                if let made = try await engine.transcripts.readSessionIdentity(asked) {
                    guard made.archived != true else {
                        throw FaceActRouter.failure("session_unavailable", "That conversation is archived.")
                    }
                    return made
                }
                let made = try await engine.transcripts.sessionTransactions.create(store: engine.transcripts, id: asked)
                engine.transcripts.setMessages([], for: made.id)
                return made
            }, publish: { select($0.id, userInitiated: false) })
            return .accepted(session: session.id, turn: nil, operation: nil)
        case .selectConversation(let session, let userInitiated):
            let selected = try await selection.read({
                var found = try await engine.transcripts.readSessionIdentity(session)
                if found == nil, session.count >= 8 {
                    let matches = try await engine.transcripts.readSessionIndex().filter { $0.id.lowercased().hasPrefix(session.lowercased()) }
                    if matches.count == 1 { found = matches.first }
                }
                guard let row = found, row.archived != true else {
                    throw FaceActRouter.failure("session_unavailable", "That conversation is not in the current index.")
                }
                return row.id
            }, publish: { select($0, userInitiated: userInitiated) })
            return .accepted(session: selected, turn: nil, operation: nil)
        case .renameConversation(let session, let title):
            let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { throw FaceActRouter.failure("empty_title", "Enter a conversation title.") }
            let rows = try await engine.transcripts.readSessionIndex()
            guard rows.contains(where: { $0.id == session }) else {
                throw FaceActRouter.failure("session_unavailable", "That conversation is not in the current index.")
            }
            let saved = try await engine.transcripts.update(id: session, title: clean)
            return await publishSessionMutation(saved)
        case .archiveConversation(let session):
            let changed = try await engine.archiveMacChatTranscript(port: self, sessionId: session)
            if changed, activeChatSessionId == session {
                selection.write {
                    activeChatSessionId = ""
                    UserDefaults.standard.removeObject(forKey: "activeChatSessionId")
                }
            }
            return .result(.bool(changed))
        case .clearConversation(let session):
            var cleared = false, unpublished: WireFailure?
            do { try await engine.clearMacChatTranscript(sessionId: session) { cleared = true } }
            catch {
                let failure = WireFailure(code: "clear_conversation", message: "The conversation clear did not fully settle.",
                    cause: error.localizedDescription, effects: cleared ? .known : .unknown)
                guard cleared else { throw failure }
                unpublished = failure
            }
            return .committed(.init(identities: [session], value: .null, revision: nil, effects: .known, publicationFailure: unpublished))
        case .pinConversation(let session):
            return .result(.object(["changed": .bool(try await engine.transcripts.pinSession(session))]))
        case .unpinConversation(let session):
            switch try await engine.transcripts.closePinnedTab(session) {
            case .closed: return .result(.object(["changed": .bool(true)]))
            case .refusedAlreadyUnpinned: return .result(.object(["changed": .bool(false)]))
            case .refusedInvalidSessionID: throw FaceActRouter.failure("invalid_session", "That conversation id is invalid.")
            }
        case .send(let request): return try await send(request, renderer: renderer)
        case .followMessage(let session, let message, let after):
            return try await MessageDelivery.follow(message, in: session, after: after, root: engine.dataRoot, recovery: engine.abandonedTurns)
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
            await engine.openings.end(in: session)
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
        case .revise(let session, let message, let from, let text, let inHand):
            let target = try await messageRow(message, session: session)
            let original = from.trimmingCharacters(in: .whitespacesAndNewlines)
            guard target.role == "assistant", !target.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !original.isEmpty else {
                throw FaceActRouter.failure("revision_unavailable", "Only the agent's messages with words can be revised.")
            }
            guard text.trimmingCharacters(in: .whitespacesAndNewlines) != original else {
                throw FaceActRouter.failure("revision_unchanged", "The words are unchanged. Edit them, then send the revision.")
            }
            let request = SendRequest(session: session, text: text, attachments: [],
                expectedSelection: nil, options: .init(hideUserBubble: false), inHand: inHand)
            return try await send(request, renderer: renderer, draftRevision: DraftRevision(answer: target.id, original: original))
        case .appendSlashHelp(let session):
            engine.transcripts.appendMessage(ChatMessage(sessionId: session, role: "assistant", content: ChatSlashCommandRegistry.helpText()), to: session)
            return .acknowledged
        default: throw FaceActRouter.failure("wrong_owner", "This act does not belong to the body chat owner.")
        }
    }

    private func send(_ request: SendRequest, renderer: UUID?, draftRevision: DraftRevision? = nil,
                      stillCurrent: (@MainActor () async throws -> String?)? = nil) async throws -> FaceActReply {
        let sent = ContinuousClock.now
        ModuleLog.app("[face-act] send received")
        let rows = try await engine.transcripts.readSessionIndex()
        let target = request.session ?? activeChatSessionId
        guard rows.contains(where: { $0.id == target && $0.archived != true }) else {
            throw FaceActRouter.failure("session_unavailable", "This conversation is not available.")
        }
        guard target != Happening.stream else {
            throw FaceActRouter.failure("thoughts_are_mine", "This is my Thoughts stream, which only I write in. Choose your conversation to send this.")
        }
        guard !request.options.hasUnsupportedOptions else {
            throw FaceActRouter.failure("send_options_unavailable", "Save the chat choice before sending; a continuation must enter through its owner.")
        }
        let expectedSelection = request.expectedSelection
        if let id = request.messageID, !request.options.hideUserBubble,
           expectedSelection != nil || !request.attachments.isEmpty,
           let standing = try await MessageDelivery.replay(id, words: request.text, in: target, root: engine.dataRoot) {
            return .accepted(session: target, turn: standing.turnID, operation: nil)
        }
        if let expected = expectedSelection, expected != activeChatSessionId {
            throw FaceActRouter.failure("selection_changed", "The selected conversation changed before this was sent.")
        }
        await engine.openings.end(in: target)
        let attachments = try await Self.readAttachments(request.attachments, session: target, root: engine.dataRoot)
        var exchange = attachments.lazy.compactMap { VoiceInputCapture.exchanges[$0.id] }.first
        exchange?.sent = sent
        let heardTo = request.options.hideUserBubble ? nil : readAloud.heardTo(in: target)
        let clip = attachments.first { $0.utterance != nil }
        let aloud = clip != nil && readAloud.isOn(in: target)
        let pause = readAloud.interruption(heardTo, clip: aloud ? clip?.id : nil)
        let started = await startChatTurn(request.text, attachments: attachments,
            sessionId: target, hideUserBubble: request.options.hideUserBubble, requireActiveSession: request.session == nil,
            expectedSelection: expectedSelection, renderer: renderer, inHand: await engine.told(request.inHand, in: target),
            heardTo: heardTo?.withoutSecrets, draftRevision: draftRevision,
            answerIsHeard: aloud, interruptedReading: pause,
            spokenExchange: exchange, cardShown: request.cardShown, viewpoint: request.viewpoint,
            stillCurrent: stillCurrent, userMessageID: request.messageID)
        switch started.acceptance {
        case .rejected(let message): return .refused(FaceActRouter.failure("send_refused", message))
        case .accepted(let session):
            for attachment in attachments { VoiceInputCapture.exchanges[attachment.id] = nil }
            if let heardTo { readAloud.told(heardTo, in: target) }
            if let task = started.task {
                Task { [readAloud] in
                    await task.value
                    readAloud.wordsJoined(in: target)
                }
            }
            ModuleLog.app("[face-act] send accepted session=\(session)")
            if started.task != nil { publishAnchor(session, at: Date()) }
            return .accepted(session: session, turn: started.turnId, operation: nil)
        }
    }

    @concurrent public nonisolated static func readAttachments(_ values: [FaceAttachment], session: String, root: URL) async throws -> [MultimodalAttachment] {
        var attachments: [MultimodalAttachment] = []
        for value in values {
            if value.local != nil || value.resource != nil {
                attachments.append(try await MacChatFiles.shared.send(value, session: session, root: root))
            } else {
                guard let bytes = value.bytes, value.byteCount == bytes.count else {
                    throw FaceActRouter.failure("attachment_unavailable", "I couldn’t read that attachment. Attach it again.")
                }
                attachments.append(MultimodalAttachment(id: value.id, type: value.transcriptType, base64: bytes.base64EncodedString(),
                    mime: value.mimeType, name: value.name, byteSize: bytes.count, utterance: value.utterance))
            }
        }
        return attachments
    }

    private func messageRow(_ id: String, session: String) async throws -> ChatMessage {
        guard let row = try await engine.transcripts.savedMessage(id, in: session) else {
            throw FaceActRouter.failure("message_unavailable", "That message is absent from the checked transcript.")
        }
        return row
    }

    private func publishAnchor(_ session: String, at instant: Date) {
        let root = engine.dataRoot
        Task {
            do {
                _ = try await settle {
                    let kind = try SessionConversation.checkedKind(session, dataRoot: root) ?? .unclassified
                    return try await ConversationAnchor.publish(sessionId: session, source: "app", conversationKind: kind,
                                                                dataRoot: root, now: instant)
                }
            } catch {
                ModuleLog.app("[chat] anchor publication failed: %@", error.localizedDescription)
                presentMacChatTurn(.status("I accepted your message, but I couldn’t update the conversation shared with other devices."))
            }
        }
    }

    private func publishSessionMutation(_ session: NativeAgentShared.ChatSession) async -> FaceActReply {
        let issue: WireFailure?
        do { _ = try await engine.transcripts.readSessionIndex(); issue = nil }
        catch { issue = WireFailure(code: "session_publication", message: "The title was saved, but the conversation index could not be read.",
            cause: error.localizedDescription, effects: .known) }
        let shown = engine.transcripts.sessions.first { $0.id == session.id } ?? session
        return .committed(.init(identities: [session.id], value: .string(ChatShellConversationRow.faceTitle(shown.displayTitle)), revision: nil, effects: .known, publicationFailure: issue))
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
        try await engine.chatClient(profile: .mac).recordControlHandoff(message: text, reply: reply, sessionId: sessionId, surface: "chat", runId: turn.run, turn: turn)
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
            errorAdvice: UserFacingError.advice)
    }
}
