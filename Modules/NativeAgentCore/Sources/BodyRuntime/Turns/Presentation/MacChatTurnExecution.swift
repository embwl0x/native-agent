import Foundation
import SenseCore
import MindCore
import NativeAgentCore
@_exported import NativeAgentShared
import ProviderRouting
import PersistenceCore
import MacNerves
import DeskCore
import CloudKit
import Observation
import Synchronization
import os
import OSLog
import Darwin
import Combine
import UserNotifications
import ImageIO
import UniformTypeIdentifiers
import AppKit
import CoreGraphics
// Blueprint: | `MacChatTurnExecution.swift` | `NativeAgentEngine`, `TurnsFacade.runtime`, `MacChatTurnPresentationPort`; Ordered stream settlement; a conversation cleared with its panes and their drawings, and let go through one door (`letGo`: its panes, drawings, messages and standing transcript), when the user archives it or when retention says it is past its time and nothing of it is in use (a live or waiting view, a running turn, the selected conversation) |

extension NativeAgentEngine {
    @MainActor
    public func runMacChatTurnBody<Port: MacChatTurnPresentationPort>(
        _ text: String,
        attachments: [NativeAgentShared.MultimodalAttachment],
        sessionId: String,
        generation: Int,
        hideUserBubble: Bool,
        activityIdentity: MacChatTurnIdentity,
        turn: Turn,
        port: Port,
        client: TurnRunner,
        errorAdvice: @escaping (Error) -> String
    ) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else { return }
        let requestSessionId = sessionId
        let bubbleId = UUID().uuidString
        let timing = turn[ReadAloud.Timing.self]
        defer { timing?.endedTurn() }
        turns.setStreamingBubbleID(bubbleId, for: requestSessionId)
        if !hideUserBubble {
            showMacChatUserBubble(text, attachments: attachments, sessionId: requestSessionId, turn: turn, port: port)
        }
        var streamingBubble = ChatMessage(sessionId: requestSessionId, role: "assistant", content: "")
        streamingBubble.id = bubbleId
        var streamingMetadata = ChatMessageMetadata()
        streamingMetadata.turnTraceId = activityIdentity.turnId
        streamingBubble.metadata = streamingMetadata
        port.animateMacChatMutation { transcripts.appendMessage(streamingBubble, to: requestSessionId) }
        turns.busySessions.insert(requestSessionId)
        defer {
            turns.busySessions.remove(requestSessionId)
            turns.replyingSessions.remove(requestSessionId)
            turns.setStreamingBubbleID(nil, for: requestSessionId)
            readAloud.ended(bubbleId)
        }
        var answer = ""

        let execution = ChatStreamExecution.macChatStream(
            client: client, text: trimmed, attachments: attachments,
            sessionId: requestSessionId, replyRowId: bubbleId,
            hideUserBubble: hideUserBubble,
            onScreenPreview: { [turns] in await turns.receiveScreenPreview($0, identity: activityIdentity) },
            helperSession: { progress, _ in self.standingBotSession(admitted: true, attachments: attachments, progress: progress) },
            dataRoot: dataRoot, turn: turn
        )
        let outcome: Result<Bool, any Error>
        var consumerWasCancelled = false
        do {
            let streamedText = try await consumeMacChatStream(
                execution.events, port: port, sessionId: requestSessionId, bubbleId: bubbleId,
                generation: generation, activityIdentity: activityIdentity,
                grows: { [readAloud] in readAloud.grow(bubbleId, in: requestSessionId, text: $0, kept: $1, timing: timing) }
            )
            guard let completion = try await port.completeMacChatStream(
                execution: execution, sessionId: requestSessionId,
                generation: generation, streamedText: streamedText
            ) else { return }
            let finalStreamText = completion.text
            answer = finalStreamText
            let finalTrimmed = finalStreamText.trimmingCharacters(in: .whitespacesAndNewlines)
            let streamProducedNoContent = finalTrimmed.isEmpty
            if !streamProducedNoContent {
                transcripts.updateMessageContent(id: bubbleId, in: requestSessionId, content: finalStreamText)
                if let commentary = completion.workingCommentaryCharacters {
                    port.animateMacChatMutation { transcripts.setWorkingCommentary(commentary, id: bubbleId, in: requestSessionId) }
                }
            }
            if streamProducedNoContent {
                transcripts.removeEmptyLive(id: bubbleId, from: requestSessionId)
                turns.clearStreamingBubbleState(requestSessionId)
            }
            outcome = .success(streamProducedNoContent)
        } catch {
            guard await port.joinFailedMacChatStream(
                execution: execution, sessionId: requestSessionId, generation: generation
            ) else { return }
            consumerWasCancelled = Task.isCancelled
            transcripts.removeEmptyLive(id: bubbleId, from: requestSessionId)
            outcome = .failure(error)
        }
        let produced = await execution.waitForProducerTermination()
        let settlement = await port.settleMacChatStream(identity: activityIdentity, result: produced)
        let stopped = consumerWasCancelled || settlement.state?.presentation.phase == .canceled
        transcripts.settleLive(requestSessionId)
        let phase = settlement.state?.presentation.phase
        if !stopped, case .success = produced, phase == .completed || phase == .waitingOnPerson {
            readAloud.grow(bubbleId, in: requestSessionId, text: answer, finished: true, timing: timing)
        }
        await Task { [self] in
        switch stopped ? nil : outcome {
            case nil: break
            case .success(let producedNoContent)?:
                if producedNoContent, !settlement.hasAssistantReceipt {
                    let notice = ChatMessage(
                        id: MacChatTurnRuntime.syntheticErrorIDPrefix + UUID().uuidString,
                        sessionId: requestSessionId, role: "assistant",
                        content: "No reply came back. Use Try again to retry.",
                        metadata: .syntheticError("stream_produced_no_content", inputHadAttachments: !attachments.isEmpty)
                    )
                    port.animateMacChatMutation { transcripts.appendMessage(notice, to: requestSessionId, leads: false) }
                }
            case .failure(let error)?:
                if settlement.state?.presentation.phase == .outcomeUnknown {
                    port.presentMacChatTurn(.status("Turn stopped; its outcome could not be confirmed"))
                } else if !settlement.hasAssistantReceipt {
                    let isRefusal = ProviderFailure.classify(error) == .refused
                    var metadata = ChatMessageMetadata.syntheticError(
                        error.localizedDescription, inputHadAttachments: !attachments.isEmpty
                    )
                    if isRefusal { metadata.providerRefusal = true }
                    metadata.failureWork = ChatTurnFailure.work(for: error)
                    var notice = ChatMessage(
                        id: MacChatTurnRuntime.syntheticErrorIDPrefix + UUID().uuidString,
                        sessionId: requestSessionId, role: "assistant",
                        content: MacChatTurnRuntime.normalizeStreamErrorForChat(error, advice: errorAdvice)
                            + (isRefusal ? " outcome unknown — inspect before retry." : ""),
                        metadata: metadata
                    )
                    if !hideUserBubble, case let pinned = turn.rows.pinnedUserMessageID,
                       let saved = try? await transcripts.savedMessages(in: requestSessionId, where: { $0.savedMessageID == pinned }), saved.isEmpty {
                        notice.metadata?.syntheticUserRowPersisted = false
                    }
                    port.animateMacChatMutation { transcripts.appendMessage(notice, to: requestSessionId, leads: false) }
                }
            }
        }.value
        ChatTurnCompleted.post(sessionID: requestSessionId)
        refreshConversationList(port)
        if case .success = outcome { Task { [persona] in _ = try? await persona.loadDocuments() } }
    }

    @MainActor
    private func refreshConversationList(_ port: any MacChatTurnPresentationPort) {
        Task { [transcripts] in
            if await transcripts.refreshSessionIndex() == false, let detail = transcripts.sessionIndexError {
                port.presentMacChatTurn(.status(detail))
            }
        }
    }

    @MainActor
    public func showMacChatUserBubble<Port: MacChatTurnPresentationPort>(
        _ text: String, attachments: [NativeAgentShared.MultimodalAttachment], sessionId: String, turn: Turn, port: Port
    ) {
        guard let id = turn.rows.pinnedUserMessageID,
              !transcripts.displayedTranscript(for: sessionId).messages.contains(where: { $0.id == id }) else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var bubble = ChatMessage(id: id, sessionId: sessionId, role: "user", content: trimmed)
        var metadata = ChatMessageMetadata()
        metadata.attribution = turn.messageAttribution
        metadata.inHand = turn.rows.inHand
        metadata.heardTo = turn.rows.heardTo
        metadata.draftRevision = turn.rows.draftRevision
        if !attachments.isEmpty {
            metadata.attachments = attachments.enumerated().map { index, attachment in
                var held = PersistedAttachment(attachment)
                if attachment.mime == ChatAttachmentTypeResolver.folderMIME { return held }
                held.path = attachment.path.flatMap { $0.isEmpty ? nil : $0 }
                    ?? TurnRunner.attachmentURL(attachment, chatRoot: dataRoot.appendingPathComponent("chat"), runId: turn.run, index: index).path
                return held
            }
        }
        if let origin = turn.origin {
            var recorded = ChatMessageOriginMetadata(surface: origin.surface, agent: origin.agent)
            recorded.authored = origin.authored?.rawValue
            recorded.peerSources = turn.peerSteering?.checkpointSources ?? []
            recorded.elevatedPeerSources = turn.peerSteering?.elevatedSources ?? []
            metadata.origin = recorded
            metadata.envelope = ChatMessageOriginMetadata(surface: origin.surface, agent: origin.agent)
        }
        bubble.metadata = metadata
        port.animateMacChatMutation { transcripts.appendMessage(bubble, to: sessionId) }
    }

}

extension NativeAgentEngine {
    @MainActor
    public func resumeMacChatTurn<Port: MacChatTurnPresentationPort>(_ checkpoint: TurnCheckpoint,
        port: Port,
        operation: @escaping @Sendable (Turn) async throws -> Void) async throws {
        let macChatTurns = turns.runtime
        let session = checkpoint.sessionId
        let identity = MacChatTurnIdentity(sessionId: session, turnId: checkpoint.turnId)
        guard let generation = macChatTurns.reserveTurn(sessionId: session) else {
            throw MacChatTurnLifecycleStoreError.invalidRecord
        }
        let work = Task { @MainActor in
            try await runReservedMacChatResume(checkpoint, port: port, identity: identity, generation: generation, operation: operation)
        }
        macChatTurns.tasks[session] = Task {
            _ = await withTaskCancellationHandler { await work.result } onCancel: { work.cancel() }
        }
        try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    @MainActor
    private func runReservedMacChatResume<Port: MacChatTurnPresentationPort>(_ checkpoint: TurnCheckpoint,
        port: Port, identity: MacChatTurnIdentity, generation: Int,
        operation: @escaping @Sendable (Turn) async throws -> Void) async throws {
        let macChatTurns = turns.runtime
        let session = identity.sessionId
        @MainActor func checkReservation() throws {
            guard !Task.isCancelled, macChatTurns.taskGenerations[session] == generation,
                  macChatTurns.pendingStopWrites[session] == nil else { throw CancellationError() }
        }
        let ingress = Turn(dataRoot: dataRoot, id: checkpoint.turnId, run: checkpoint.runId, session: session)
        let registration = Result { try TurnAdmission.registerStop(ingress, sessionID: session) }
        defer {
            if macChatTurns.taskGenerations[session] == generation {
                turns.setStreamingBubbleID(nil, for: session)
                turns.replyingSessions.remove(session)
                _ = macChatTurns.finishRuntime(sessionId: session, generation: generation)
            }
            if case .success(let held) = registration { TurnAdmission.releaseStop(held) }
        }
        let held = try registration.get()
        await macChatTurns.pendingStopWrites[session]?.value
        try checkReservation()
        let records = try await macChatTurns.lifecycleStore.records()
        try checkReservation()
        if let restored = records.first(where: { $0.identity == identity && !$0.isTerminal })?.restoredState() {
            macChatTurns.activeTurnIDsBySession[session] = identity.turnId
            macChatTurns.lifecycleBySession[session] = restored
        } else if !(await port.beginChatTurnLifecycle(identity: identity, generation: generation, at: Date()).persisted) {
            if macChatTurns.taskGenerations[session] == generation {
                port.discardChatTurnLifecycleIntake(sessionId: session, turnId: identity.turnId)
            }
            throw MacChatTurnLifecycleStoreError.invalidRecord
        }
        let rows: [ChatMessage]
        do {
            try checkReservation()
            rows = try await transcripts.loadMessages(sessionId: session)
            try checkReservation()
        } catch {
            await settleMacChatResume(port: port, identity: identity, result: nil)
            throw error
        }
        let bubble = ChatMessage(sessionId: session, runId: checkpoint.runId)
        let replaced = Set(rows.filter { $0.runId == checkpoint.runId && $0.metadata?.partial == true }.map(\.id))
        transcripts.appendLive(bubble, to: session, replacing: replaced)
        macChatTurns.streamingSessions.insert(session)
        turns.setStreamingBubbleID(bubble.id, for: session)

        let events = AsyncThrowingStream<TurnStreamEvent, Error>.makeStream()
        let turn = held.with(\.replyStreamRendersCards, true)
            .with(\.replyRow, .init(turnId: checkpoint.turnId, sessionId: session, messageId: bubble.id))
            .with(\.screenPreview, { [turns] in await turns.receiveScreenPreview($0, identity: identity) })
            .with(\.stepSights, StepSights(dataRoot: dataRoot))
        let producer = Task { @MainActor () -> (Result<Void, any Error>, started: Bool) in
            defer { events.continuation.finish() }
            var started = false
            do {
                try checkReservation()
                started = true
                let lease = SessionTurnDelivery.mount(dataRoot: dataRoot, sessionID: session, runID: checkpoint.runId,
                    recipient: .init(progress: { events.continuation.yield($0) }))
                defer { SessionTurnDelivery.unmount(dataRoot: dataRoot, sessionID: session, runID: checkpoint.runId, lease: lease) }
                try await operation(turn)
                return (.success(()), started)
            } catch {
                events.continuation.finish(throwing: error)
                return (.failure(error), started)
            }
        }
        let consumer = Task {
            try await self.consumeMacChatStream(events.stream, port: port, sessionId: session, bubbleId: bubble.id,
                generation: generation, activityIdentity: identity)
        }
        let (outcome, started) = await withTaskCancellationHandler { await producer.value } onCancel: { producer.cancel() }
        let rendered = await consumer.result
        let result: Result<ChatResponse, any Error>? = switch outcome {
        case .success: nil
        case .failure(let error): started ? .failure(error) : nil
        }
        await settleMacChatResume(port: port, identity: identity, result: result)
        transcripts.settleLive(session)
        try outcome.get()
        _ = try rendered.get()
    }

    @MainActor
    private func settleMacChatResume(port: any MacChatTurnPresentationPort, identity: MacChatTurnIdentity,
                                     result: Result<ChatResponse, any Error>?) async {
        let session = identity.sessionId
        guard turns.runtime.activeTurnIDsBySession[session] == identity.turnId else { return }
        _ = await port.settleMacChatStream(identity: identity, result: result)
        _ = port.closeChatTurnLifecycleIntake(sessionId: session, turnId: identity.turnId, at: Date())
    }

}

@MainActor
public extension NativeAgentEngine {
    func clearMacChatTranscript(
        sessionId: String,
        didClear: () -> Void
    ) async throws {
        await openings.end(in: sessionId)
        let clearError: (any Error)?
        do {
            try await transcripts.clear(sessionId: sessionId)
            clearError = nil
        } catch let error as ChatMessageClearError {
            guard case .transcriptClearedMetadataNotSaved = error else { throw error }
            clearError = error
        }
        await panes.cleared(session: sessionId)
        didClear()
        do { try await transcripts.refreshMessages(sessionId: sessionId) }
        catch { throw clearError ?? error }
        if let clearError { throw clearError }
        _ = try await transcripts.readSessionIndex()
    }

    func archiveMacChatTranscript(
        port: any MacChatTurnPresentationPort,
        sessionId: String
    ) async throws -> Bool {
        let runningTask = turns.runtime.tasks[sessionId]
        if runningTask != nil || turns.runtime.streamingSessions.contains(sessionId) || turns.runtime.busySessions.contains(sessionId) {
            port.stopChatStream(sessionId: sessionId)
        }
        await runningTask?.value
        guard try await letGo(of: sessionId) else { return false }
        if runningTask == nil, turns.runtime.activeTurnIDsBySession[sessionId] == nil {
            turns.runtime.taskGenerations[sessionId] = nil
        }
        turns.setStreamingBubbleID(nil, for: sessionId)
        return true
    }

    private func letGo(of session: String, past: ChatSessionRetention.Past? = nil) async throws -> Bool {
        await openings.end(in: session)
        await panes.archives(session)
        do {
            guard try await transcripts.archive(id: session, past: past) != nil else {
                await panes.stays(session)
                return false
            }
        } catch {
            await panes.stays(session)
            throw error
        }
        _ = transcripts.removeMessages(for: session)
        turns.runtime.pruneSessionState(session)
        await panes.retire(session: session)
        transcripts.sessions.removeAll { $0.id == session }
        return true
    }

    internal func letGoOfPast() async {
        do {
            let contacts = AgentPeerStore(dataRoot: dataRoot)
            for past in try await ChatSessionRetention.pastTheirTime(dataRoot: dataRoot, sparing: await inUse,
                                                                    contacts: { try contacts.list().map(\.id) }) {
                guard !(await inUse.contains(past.id)) else { continue }
                do { _ = try await letGo(of: past.id, past: past) }
                catch { nativeLog("[retention] conversation %@ stays: %@", past.id, error.localizedDescription) }
            }
        } catch { nativeLog("[retention] no conversation was let go: %@", error.localizedDescription) }
    }

    private var inUse: Set<String> {
        get async {
            let open = await panes.sessionsOpen
            return open.union(turns.inFlightTurns().map(\.sessionId)).union(turns.runtime.busySessions).union(turns.runtime.streamingSessions)
                .union([selectedConversationID])
        }
    }

    @discardableResult func regenerateMacChatResponse(
        port: any MacChatTurnPresentationPort,
        target: ChatMessage,
        sessionId: String,
        parent: Turn?,
        syntheticPrefix: String,
        client: TurnRunner,
        presentFailure: @escaping @MainActor (Error) -> Void,
        didComplete: @MainActor () -> Void,
        renderer: UUID? = nil
    ) async -> MacChatRegenerationOutcome {
        guard !sessionId.isEmpty, transcripts.sessions.contains(where: { $0.id == sessionId }) else {
            port.presentMacChatTurn(.status("Regenerate failed: that chat session is no longer available"))
            return .refused("That chat session is no longer available.")
        }
        let isSyntheticNotice = target.id.hasPrefix(syntheticPrefix)
        let completeMessages: [ChatMessage]
        do { completeMessages = try await transcripts.loadMessages(sessionId: sessionId, cached: true) }
        catch {
            presentFailure(error)
            return .refused(error.localizedDescription)
        }
        guard let retrySnapshot = MacChatRetrySnapshot.capture(
            target: target, messages: completeMessages,
            sessionId: sessionId, isSyntheticNotice: isSyntheticNotice
        ) else {
            port.presentMacChatTurn(.status("Regenerate failed: that response is no longer the current retry target"))
            return .refused("That response is no longer the current retry target.")
        }
        let attachments: [MultimodalAttachment]
        do { attachments = try await CodexCompletionTranscriptEvidence.replay(retrySnapshot.attachments, dataRoot: dataRoot) }
        catch {
            presentFailure(error)
            return .refused(error.localizedDescription)
        }
        let priorText = retrySnapshot.priorUserText
        let envelope: TurnEnvelope?
        if let parent { envelope = parent.envelope }
        else { envelope = .personOnMac("mac_ui:chat.regenerate") }
        let currentAsk = parent.map { turn in
            let steering = PeerDataTaint.carried(turn: turn, surface: "chat")
            return turn.with(\.peerSteering, PeerDataTaint(dataRoot: turn.dataRoot, restoring: steering.sources, elevated: steering.elevated))
        }
        let prior = completeMessages.last { $0.role == "user" && $0.id == retrySnapshot.priorUserMessageId }
        var priorAttribution = prior?.retryAttribution
        var retryTurn = TurnRequest(message: priorText, sessionID: sessionId, attachments: attachments, surface: "chat",
            envelope: .some(envelope), origin: .some(retrySnapshot.priorUserOrigin),
            attribution: priorAttribution ?? .unknown, pinnedRunID: UUID().uuidString,
            replacementAssistantMessageID: .some(isSyntheticNotice ? nil : target.id))
            .turn(dataRoot: dataRoot, id: TurnTraceContext.mintTurnId(), parent: currentAsk)
        if let renderer { retryTurn[FacePresentationPart.self] = renderer }
        retryTurn.rows.replacementUserMessageID = retrySnapshot.userRowPersisted ? retrySnapshot.priorUserMessageId : nil
        if retrySnapshot.userRowPersisted {
            retryTurn.rows.hiddenInput = TurnCheckpoint.HiddenInput(
                origin: retrySnapshot.priorUserOrigin.flatMap { try? JSONValue.fromEncodable($0) }, attachments: attachments, completion: nil,
                queryUserMessage: nil, threadKind: nil, ownedSessionID: nil, questionRunID: nil, verifiedSessionID: nil,
                attribution: priorAttribution)
        }
        if !retrySnapshot.userRowPersisted {
            (retryTurn.rows.inHand, retryTurn.rows.heardTo) = (prior?.metadata?.inHand, prior?.metadata?.heardTo)
        }
        retryTurn.rows.draftRevision = prior?.metadata?.draftRevision
        retryTurn.rows.pinnedUserMessageID = retrySnapshot.userRowPersisted ? nil : retrySnapshot.priorUserMessageId
        guard let admission = await port.admitMacChatRetry(
            sessionId: sessionId,
            turn: retryTurn,
            matchesCanonical: {
                let messages = try? await self.transcripts.loadMessages(sessionId: sessionId, cached: true)
                if retrySnapshot.userRowPersisted {
                    priorAttribution = messages?.last { $0.role == "user" && $0.id == retrySnapshot.priorUserMessageId }?.retryAttribution
                }
                return messages.map { retrySnapshot.matchesCanonical($0) } == true
            },
            stillMatchesLocal: {
                retrySnapshot.stillMatchesLocal(self.transcripts.displayedTranscript(for: sessionId).messages)
            }
        ) else { return .refused("The retry was not admitted; inspect the conversation's current state before retrying.") }
        let lifecycleIdentity = admission.identity
        await port.runAdmittedMacChatRetry(admission, operation: { [self, priorAttribution] admitted in
            var replay = admitted
            replay.messageAttribution = priorAttribution
            replay.rows.hiddenInput?.attribution = priorAttribution
            let retryTurn = replay
            turns.runtime.busySessions.insert(sessionId)
            defer { turns.runtime.busySessions.remove(sessionId) }
            let result: Result<ChatResponse, any Error>
            do {
                let reply = try await TurnTraceContext.$turnId.withValue(retryTurn.id) {
                    try await client.chatExecution(message: priorText, sessionId: sessionId,
                        model: "", reasoningEffort: "", fileAccess: "auto", attachments: attachments,
                        persona: nil, surface: "chat", suppressUserAppend: retrySnapshot.userRowPersisted,
                        progress: nil, turn: retryTurn, serviceTier: nil).response
                }
                result = .success(reply)
            } catch {
                turns.runtime.busySessions.remove(sessionId)
                result = .failure(error)
            }
            let settlement = await port.settleMacChatStream(identity: lifecycleIdentity, result: result)
            transcripts.settleLive(sessionId)
            if isSyntheticNotice, settlement.hasCanonicalReceipt {
                transcripts.removeMessage(id: target.id, from: sessionId)
                if !retrySnapshot.userRowPersisted { transcripts.removeMessage(id: retrySnapshot.priorUserMessageId, from: sessionId) }
            }
            switch settlement.state?.presentation.phase {
            case .completed:
                port.presentMacChatTurn(.status("Regenerated response"))
                if case .success(let reply) = result { readAloud.completed(reply, in: sessionId) }
            case .canceled:
                break
            case .outcomeUnknown:
                port.presentMacChatTurn(.status("Regenerate outcome could not be confirmed"))
            case .waitingOnPerson:
                port.presentMacChatTurn(.status("Regenerated response · waiting on you"))
            default:
                switch result {
                case .success:
                    port.presentMacChatTurn(.status(settlement.state?.presentation.phase == .failed
                        ? "Regenerate failed" : "Regenerate outcome could not be confirmed"))
                case .failure(let error):
                    if !Task.isCancelled { presentFailure(error) }
                }
            }
            if case .success = result { refreshConversationList(port) }
            return settlement.state?.presentation.phase == .completed
        }, didComplete: didComplete)
        let state = turns.runtime.lifecycleBySession[sessionId]
        return .outcome(lifecycleIdentity, phase: state?.identity == lifecycleIdentity ? state?.presentation.phase : nil)
    }
}

public enum MacChatRegenerationOutcome: Sendable {
    case refused(String)
    case outcome(MacChatTurnIdentity, phase: TurnPresentationPhase?)
}

@MainActor
public extension NativeAgentEngine {
    func consumeMacChatStream(
        _ stream: AsyncThrowingStream<TurnStreamEvent, Error>,
        port: any MacChatTurnPresentationPort,
        sessionId requestSessionId: String,
        bubbleId: String,
        generation: Int,
        activityIdentity: MacChatTurnIdentity,
        grows: @escaping @MainActor (String, String?) -> Void = { _, _ in }
    ) async throws -> String {
        let accumulator = ChatStreamAccumulator()
        return try await accumulator.consume(
            stream, interval: ChatStreamAccumulator.publishInterval,
            activityIdentity: activityIdentity,
            onTurnActivity: { [weak port] activity in
                guard let port else { return }
                await self.receiveChatTurnActivity(activity, port: port)
            },
            onMovement: { [weak port] movement in
                guard let port else { return }
                await self.receiveChatTurnMovement(movement, identity: activityIdentity, port: port)
            },
            onShown: { @MainActor [self, requestSessionId] things in
                try Task.checkCancellation()
                guard turns.runtime.taskGenerations[requestSessionId] == generation else { return }
                transcripts.show(things, id: bubbleId, in: requestSessionId)
            }
        ) { @MainActor [self, requestSessionId] snapshot, length, settled, kept in
            try Task.checkCancellation()
            guard turns.runtime.taskGenerations[requestSessionId] == generation else { return }
            if !snapshot.isEmpty, !turns.runtime.replyingSessions.contains(requestSessionId) {
                turns.runtime.replyingSessions.insert(requestSessionId)
            }
            transcripts.updateMessageContent(id: bubbleId, in: requestSessionId, content: snapshot)
            grows(snapshot, kept)
            _ = port.recordChatTurnStreamProgress(
                identity: activityIdentity,
                accumulatedUTF16Length: length,
                at: Date()
            )
            if let settled {
                _ = port.applyChatTurnLifecycleInput(MacChatTurnLifecycleInput(
                    identity: activityIdentity,
                    kind: .replyTextSettled(settled),
                    occurredAt: Date()
                ))
            }
        }
    }
}

@MainActor
extension NativeAgentEngine {
    func receiveChatTurnActivity(_ activity: MacChatTurnActivity, port: any MacChatTurnPresentationPort) {
        _ = port.applyChatTurnLifecycleInput(MacChatTurnLifecycleInput(
            identity: activity.identity,
            kind: .activity(activity),
            occurredAt: activity.occurredAt
        ))
    }

    func receiveChatTurnMovement(_ movement: MacChatTurnLifecycleInput.Kind, identity: MacChatTurnIdentity,
                                 port: any MacChatTurnPresentationPort) {
        _ = port.applyChatTurnLifecycleInput(MacChatTurnLifecycleInput(identity: identity, kind: movement, occurredAt: Date()))
    }

}
