import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
import DeskCore
import MindCore
import NativeAgentShared
import ProviderRouting
import MacNerves
// Blueprint: | `TurnRunner+TranscriptIngress.swift` | Save arrivals, clear queue markers, reconcile ambiguous writes and identify hidden inputs without a user row at the checked revision |

extension TurnRunner {
    static func reportTranscriptWriteFailure(
        label: String,
        path: URL,
        error: Error,
        userText: String,
        onNotice: (@Sendable (String, String) async -> Void)?,
        turn: Turn
    ) async {
        nativeLog("%@: transcript write FAILED for %@: %@",
              label, path.lastPathComponent, String(describing: error))
        let emit = onNotice ?? turn.notices
        await emit?("transcript_write_failed", userText)
    }

    func persistPartialIfNeeded(
        sessionId: String,
        runId: String,
        text: String,
        attachments: [MultimodalAttachment] = [],
        cancelled: Bool,
        failure: Error? = nil,
        terminalReason: TurnEngineResult.TerminalReason? = nil,
        source: String,
        outcomeContext: TurnContext? = nil,
        replyRowID: String?,
        onNotice: @escaping @Sendable (String, String) async -> Void,
        turn: Turn
    ) async throws -> String? {
        guard !text.isEmpty || !attachments.isEmpty else { return nil }
        guard let safeSessionId = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else { return nil }
        let refused = !cancelled && failure.flatMap { ProviderFailure.report($0)?.cause } == .refused
        let visibleText: String
        if refused {
            let route = outcomeContext?.providerId ?? "unknown route"
            let model = outcomeContext?.modelId ?? "unknown model"
            visibleText = text + "\n\noutcome unknown — inspect before retry. The \(route) route rejected this request on \(model); some steps may have run."
        } else {
            visibleText = text
        }
        do {
            try await appendMessage(sessionId: sessionId, role: "assistant", content: visibleText,
                runId: runId, attachments: attachments, source: source,
                terminalReason: terminalReason ?? (cancelled ? .cancelled : .executionFailed), outcomeContext: outcomeContext,
                responseOutcomeStatus: cancelled ? "cancelled" : "partial",
                responseFailure: cancelled ? nil : failure.map { ProviderFailure.report($0)?.userDescription ?? "The reply could not be completed." },
                providerRefusal: refused,
                messageId: replyRowID ?? UUID().uuidString,
                onNotice: onNotice, turn: turn)
        } catch {
            await Self.reportTranscriptWriteFailure(label: "persistPartialIfNeeded",
                path: DataRootPaths.liveTranscript(safeSessionId, in: dataRoot),
                error: error,
                userText: "Couldn't save this turn's partial reply - it may be missing when the conversation reloads.",
                onNotice: onNotice, turn: turn)
            throw error
        }
        return visibleText
    }

    public func appendAgentConversationSend(sessionID: String, text: String, clientUserMessageID: String? = nil,
                                            byPerson: Bool = false, reusingCompletionID: String? = nil,
                                            reusingRunID: String? = nil, messageID: String = UUID().uuidString, turn: Turn) async throws {
        let isAnswer: (@Sendable (HistoryChatMessage) -> Bool)?
        if let completionID = reusingCompletionID {
            isAnswer = { row in
                row.facts["codexCompletion"]?.objectValue?["deliveryId"] == .string(completionID)
            }
        } else if let runID = reusingRunID {
            isAnswer = { $0.savedRunID == runID }
        } else { isAnswer = nil }
        if let isAnswer {
            guard let sendID = clientUserMessageID, !byPerson else {
                throw ChatOrchestrationError.underlying("A saved contact answer needs its exact send identity.")
            }
            let session = try Self.resolveSessionId(sessionID)
            let files = try ChatSessionRetention.transcriptFiles(dataRoot: dataRoot, sessionId: session,
                archived: ChatSessionRetention.archivedTranscripts(dataRoot: dataRoot)).map(\.1)
            var answerPath: URL?
            for file in files {
                let matches = try await DurableFiles.withFileLock(file) {
                    let saved = try await StandingTranscripts.saved(at: file)
                    return saved.rows.filter { $0.role == "assistant" && isAnswer($0) }.count
                }
                guard matches <= 1, matches == 0 || answerPath == nil else {
                    throw ChatOrchestrationError.underlying("The completion has repeated contact answers; repair its transcript.")
                }
                if matches == 1 { answerPath = file }
            }
            guard let path = answerPath else {
                throw ChatOrchestrationError.underlying("The completion has no saved contact answer; nothing was held.")
            }
            let changed = try await DurableFiles.withFileLock(path) {
                let saved = try await StandingTranscripts.saved(at: path)
                let matches = saved.rows.filter { $0.role == "assistant" && isAnswer($0) }
                guard matches.count == 1, let answer = matches.first, case .object(var metadata)? = try answer.opened()["metadata"],
                      metadata["completionState"] == .string("completed") else {
                    throw ChatOrchestrationError.underlying("The completion has no unique completed contact answer; nothing was held.")
                }
                if metadata["dotClientUserMessageID"] == .string(sendID) { return false }
                guard metadata["dotClientUserMessageID"] == nil else {
                    throw ChatOrchestrationError.underlying("The contact answer already belongs to another send; nothing was held.")
                }
                metadata["dotClientUserMessageID"] = .string(sendID)
                try await saved.note(over: answer) { $0["metadata"] = .object(metadata) }
                return true
            }
            if changed { await bumpSessionTranscriptGeneration(sessionId: session) }
            return
        }
        try await holding(turn.with(\.rows.threadKind, .agent)) { turn in
        try await holding(turn.with(\.rows.ownedSessionID, sessionID)) { turn in
        _ = try await appendMessage(sessionId: sessionID, role: "assistant", content: text,
                                runId: nil, attachments: [], source: "agent-bridge", agentConversationSendID: clientUserMessageID,
                                agentConversationSendByPerson: byPerson, messageId: messageID, turn: turn)
        }
        }
    }

    public func appendAnswerForAskingChat(sessionID: String, text: String, attachments: [MultimodalAttachment],
                                          surface: String, deliveryID: String, original: HistoryChatMessage? = nil,
                                          mechanicalRow: CognitiveMechanicalRowKind? = nil, turn: Turn) async throws {
        try await appendMessage(sessionId: sessionID, role: "assistant", content: text, runId: UUID().uuidString,
                                attachments: attachments, source: ChatThreadKind.transcriptSource(surface: surface), mechanicalRow: mechanicalRow,
                                answerFor: deliveryID, returnedAnswer: original, turn: turn)
    }

    public func enqueueUserMessage(
        message: String,
        sessionId: String?,
        persona: String?,
        surface: String,
        attachments: [MultimodalAttachment] = [],
        mechanicalRow: CognitiveMechanicalRowKind? = nil,
        awaitingConsumption: Bool = true,
        expectedLastMessageID: String? = nil,
        turn: Turn
    ) async throws -> EnqueuedUserMessage {
        if message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, attachments.isEmpty {
            throw ChatOrchestrationError.emptyMessage
        }
        let resolvedSession = try Self.resolveSessionId(sessionId)
        let runId = turn.run
        try await appendMessage(
            sessionId: resolvedSession,
            role: "user",
            content: message,
            runId: runId,
            attachments: attachments,
            persona: persona,
            source: ChatThreadKind.transcriptSource(surface: turn.arrivalSurface(authorizing: surface)),
            expectedLastMessageID: expectedLastMessageID,
            mechanicalRow: mechanicalRow,
            awaitingConsumption: awaitingConsumption,
            messageId: turn.rows.pinnedUserMessageID ?? UUID().uuidString,
         turn: turn)
        return EnqueuedUserMessage(sessionId: resolvedSession, runId: runId)
    }

    public func saveArrival(message: String, sessionId: String, surface: String, attachments: [MultimodalAttachment],
                            fileAccess: String, awaitingConsumption: Bool, expectedLastMessageID: String? = nil, turn: Turn) async throws {
        var turn = turn
        turn.peerSteering = turn.peerSteering ?? PeerDataTaint()
        _ = try await enqueueUserMessage(message: message, sessionId: sessionId, persona: nil, surface: surface,
                                         attachments: attachments, awaitingConsumption: awaitingConsumption,
                                         expectedLastMessageID: expectedLastMessageID, turn: turn)
        guard let root = engine.remPinsDataRoot,
              let saved = try TurnEngine.continuation(dataRoot: root, runId: turn.run, sessionId: sessionId, surface: surface,
                  userMessage: message, fileAccess: fileAccess, capabilityProfile: continuationCapabilityProfile, turn: turn) else { return }
        let checkpoint = try TurnEngine.checkpoint(saved, turnId: turn.id, sessionId: sessionId)
        _ = TurnCheckpointWriter.persist(checkpoint, dataRoot: root)
    }

    static func clearQueueMarker(of row: HistoryChatMessage, in saved: StandingTranscripts.Saved, reader: String?) async throws {
        let run = row.savedRunID
        try await saved.note(over: row) { row in
            guard case .object(var metadata)? = row["metadata"], metadata.removeValue(forKey: "awaitingConsumption") != nil else {
                throw ChatOrchestrationError.underlying("The saved message has no queue marker to clear.")
            }
            if let reader, let run, metadata[MessageDelivery.key] == nil {
                metadata[MessageDelivery.key] = MessageDelivery.receipt(turn: reader, run: run)
            }
            row["metadata"] = .object(metadata)
        }
    }

    struct HiddenInputWithoutRow: NativeAgentCore.TurnPart, Sendable {
        static let unset: Self? = nil
        let runID: String
        let path: URL
        let revision: SnapshotTailOpLog.FileStamp

        func stillMissing(sessionID: String, runID: String, dataRoot: URL?) -> Bool {
            guard self.runID == runID, let safe = NativeAgentChatSessionID.normalizedPathComponent(sessionID),
                  path == DataRootPaths.liveTranscript(safe, in: dataRoot ?? PersistenceCore.defaultDataRoot())
            else { return false }
            return SnapshotTailOpLog.fileStamp(path) == revision
        }
    }

    func consumeEnqueuedMessage(sessionId: String, runId: String, reader: String?, hidden: Bool = false) async throws
        -> (origin: AfterTurnOrigin?, cleared: Bool, missing: HiddenInputWithoutRow?) {
        let path = DataRootPaths.liveTranscript(sessionId, in: dataRoot)
        return try await DurableFiles.withFileLock(path) {
            let before = hidden ? SnapshotTailOpLog.fileStamp(path) : nil
            let saved = try await StandingTranscripts.saved(at: path)
            let (user, origin) = try Self.incomingUser(in: saved.rows, sessionId: sessionId, runId: runId)
            guard let reader else {
                guard user != nil else { throw CocoaError(.fileReadCorruptFile) }
                return (origin, false, nil)
            }
            let waiting = user?.facts["awaitingConsumption"] == .bool(true) ? user : nil
            if let waiting { try await Self.clearQueueMarker(of: waiting, in: saved, reader: reader) }
            if user == nil, let before, before != .absent, before == SnapshotTailOpLog.fileStamp(path) {
                return (origin, false, HiddenInputWithoutRow(runID: runId, path: path, revision: before))
            }
            return (origin, waiting != nil, nil)
        }
    }

    public func recordControlHandoff(message: String, reply: String, sessionId: String, surface: String, runId: String = UUID().uuidString,
        turn: Turn) async throws {
        let source = ChatThreadKind.transcriptSource(surface: surface)
        let phoneRunID = surface == "ios" ? runId : nil
        try await appendMessage(sessionId: sessionId, role: "user", content: message,
                                runId: runId, attachments: [], source: source, answerFor: phoneRunID,
                                messageId: turn.rows.pinnedUserMessageID ?? UUID().uuidString, turn: turn)
        try await appendMessage(sessionId: sessionId, role: "assistant", content: reply,
                                runId: runId, attachments: [], source: source, canonicalAssistantCompletion: true,
                                answerFor: phoneRunID, messageId: phoneRunID.map { ZoneName.answer(to: $0).uuidString } ?? UUID().uuidString, turn: turn)
    }

    func enqueueSteeringMessage(
        message: String, sessionId: String, surface: String, attachments: [MultimodalAttachment],
        turn: Turn
    ) async throws -> AfterTurnOrigin? {
        guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty else {
            throw ChatOrchestrationError.emptyMessage
        }
        let resolvedSession = try Self.resolveSessionId(sessionId)
        do {
            return try await appendArrivalRow(
                message: message, sessionId: resolvedSession, surface: surface,
                runId: turn.run, attachments: attachments, persona: nil, turn: turn)
        } catch {
            let evidence = try await Self.reconcileSteeringMessage(
                message: message, sessionId: resolvedSession, runId: turn.run,
                dataRoot: dataRoot
            )
            guard evidence.committed else { throw error }
            nativeLog("Steering message committed; transcript bookkeeping failed: \(error)")
            return try evidence.origin.get()
        }
    }

    public static func reconcileSteeringMessage(
        message: String, sessionId: String, runId: String,
        dataRoot: URL
    ) async throws -> (committed: Bool, origin: Result<AfterTurnOrigin?, any Error>) {
        let resolvedSession = try resolveSessionId(sessionId)
        let path = DataRootPaths.liveTranscript(resolvedSession, in: dataRoot)
        return try await DurableFiles.withFileLock(path) {
            let saved = try await StandingTranscripts.saved(at: path)
            let committed = saved.rows.contains { row in
                row.role == "user" && row.row.savedSession == resolvedSession && row.savedRunID == runId && row.says(message)
            }
            let origin = Result<AfterTurnOrigin?, any Error> {
                try Self.incomingUser(in: saved.rows, sessionId: resolvedSession, runId: runId).origin
            }
            return (committed, origin)
        }
    }

    func appendArrivalRow(
        message: String, sessionId: String, surface: String, runId: String,
        attachments: [MultimodalAttachment], persona: String?, turn: Turn
    ) async throws -> AfterTurnOrigin? {
        try await appendMessage(
            sessionId: sessionId, role: "user", content: message,
            runId: runId, attachments: attachments, persona: persona,
            source: ChatThreadKind.transcriptSource(surface: turn.arrivalSurface(authorizing: surface)),
            mechanicalRow: turn.execution?.transcriptRowKind,
            messageId: turn.rows.pinnedUserMessageID ?? UUID().uuidString,
            turn: turn)
    }
}
