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
                runId: runId, attachments: attachments, source: source, outcomeContext: outcomeContext,
                responseOutcomeStatus: cancelled ? "cancelled" : "partial",
                responseFailure: cancelled ? nil : failure.map { ProviderFailure.report($0)?.userDescription ?? "The reply could not be completed." },
                providerRefusal: refused,
                messageId: replyRowID ?? UUID().uuidString,
                onNotice: onNotice, turn: turn)
        } catch {
            await Self.reportTranscriptWriteFailure(label: "persistPartialIfNeeded",
                path: dataRoot.appendingPathComponent("chat/messages/\(safeSessionId).jsonl"),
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
        let isAnswer: (@Sendable ([String: JSONValue]) -> Bool)?
        if let completionID = reusingCompletionID {
            isAnswer = { row in
                guard case .object(let metadata)? = row["metadata"], case .object(let binding)? = metadata["codexCompletion"] else { return false }
                return binding["deliveryId"] == .string(completionID)
            }
        } else if let runID = reusingRunID {
            isAnswer = { row in row["runId"] == .string(runID) }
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
                    let (rows, report) = try await DurableFiles.readJSONLReporting(file)
                    guard report.isClean else { throw ChatOrchestrationError.underlying("The contact answer's transcript needs repair.") }
                    return rows.filter { value in
                        guard case .object(let row) = value, row["role"] == .string("assistant") else { return false }
                        return isAnswer(row)
                    }.count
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
                let (read, report) = try await DurableFiles.readJSONLReporting(path)
                guard report.isClean else { throw ChatOrchestrationError.underlying("The contact answer's transcript needs repair.") }
                let matches = read.indices.filter { index in
                    guard case .object(let row) = read[index], row["role"] == .string("assistant") else { return false }
                    return isAnswer(row)
                }
                guard matches.count == 1, let index = matches.first,
                      case .object(var row) = read[index], case .object(var metadata)? = row["metadata"],
                      metadata["completionState"] == .string("completed") else {
                    throw ChatOrchestrationError.underlying("The completion has no unique completed contact answer; nothing was held.")
                }
                if metadata["dotClientUserMessageID"] == .string(sendID) { return false }
                guard metadata["dotClientUserMessageID"] == nil else {
                    throw ChatOrchestrationError.underlying("The contact answer already belongs to another send; nothing was held.")
                }
                metadata["dotClientUserMessageID"] = .string(sendID)
                row["metadata"] = .object(metadata)
                var rows = read
                rows[index] = .object(row)
                try ContactThread.replace(rows, to: path)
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

    @discardableResult
    public static func recordAgentConversationSendState(dataRoot: URL, sessionID: String, sendID: String, status: String) async throws -> Bool {
        let sessionId = try Self.resolveSessionId(sessionID)
        let files = try ChatSessionRetention.transcriptFiles(dataRoot: dataRoot, sessionId: sessionId,
            archived: ChatSessionRetention.archivedTranscripts(dataRoot: dataRoot)).map(\.1)
        for path in files where FileManager.default.fileExists(atPath: path.path) {
            let found = try await DurableFiles.withFileLock(path) {
                let (read, report) = try await DurableFiles.readJSONLReporting(path)
                guard report.isClean else { throw ChatOrchestrationError.underlying("\(path.lastPathComponent) has unreadable rows") }
                var rows = read
                guard let index = rows.lastIndex(where: { row in
                    guard case .object(let object) = row, case .object(let metadata)? = object["metadata"] else { return false }
                    return metadata["dotClientUserMessageID"] == .string(sendID)
                }), case .object(var row) = rows[index], case .object(var metadata)? = row["metadata"] else { return false }
                guard metadata["sendState"] != .string(status) else { return true }
                metadata["sendState"] = .string(status)
                row["metadata"] = .object(metadata)
                rows[index] = .object(row)
                try ContactThread.replace(rows, to: path)
                return true
            }
            if found { return true }
        }
        return false
    }

    public func appendAnswerForAskingChat(sessionID: String, text: String, attachments: [MultimodalAttachment],
                                          surface: String, deliveryID: String, turn: Turn) async throws {
        try await appendAnswerForAskingChat(sessionID: sessionID, text: text, attachments: attachments,
            surface: surface, deliveryID: deliveryID, mechanicalRow: nil, turn: turn)
    }

    public func appendAnswerForAskingChat(sessionID: String, text: String, attachments: [MultimodalAttachment],
                                          surface: String, deliveryID: String,
                                          mechanicalRow: CognitiveMechanicalRowKind?, turn: Turn) async throws {
        try await appendMessage(sessionId: sessionID, role: "assistant", content: text, runId: UUID().uuidString,
                                attachments: attachments, source: ChatThreadKind.transcriptSource(surface: surface), mechanicalRow: mechanicalRow,
                                answerFor: deliveryID, turn: turn)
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
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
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
        if let unwritten = TurnCheckpointWriter.persist(checkpoint, dataRoot: root) {
            throw ChatOrchestrationError.underlying(unwritten)
        }
    }

    static func clearQueueMarker(in rows: [JSONValue], index: Int, at path: URL) throws {
        let fromEnd = rows.count - 1 - index
        let counts = ChatTranscriptLineCountCache.shared
        let before = counts.verifiedStamp(at: path)
        let saved = try ContactThread.editRow(at: path, revision: before, matching: { row, distance in
            distance == fromEnd && JSONValue.object(row) == rows[index]
        }, edit: { row in
            guard case .object(var metadata)? = row["metadata"], metadata.removeValue(forKey: "awaitingConsumption") != nil else {
                throw ChatOrchestrationError.underlying("The saved message has no queue marker to clear.")
            }
            row["metadata"] = .object(metadata)
        })
        guard let saved else {
            throw ChatOrchestrationError.underlying("The queued message changed before it could be consumed.")
        }
        if let before, let written = saved.written {
            _ = counts.carryCount(at: path, from: before, to: written)
        }
    }

    struct HiddenInputWithoutRow: NativeAgentCore.TurnPart, Sendable {
        static let unset: Self? = nil
        let runID: String
        let path: URL
        let revision: SnapshotTailOpLog.FileStamp

        func stillMissing(sessionID: String, runID: String, dataRoot: URL?) -> Bool {
            guard self.runID == runID, let safe = NativeAgentChatSessionID.normalizedPathComponent(sessionID),
                  path == (dataRoot ?? PersistenceCore.defaultDataRoot()).appendingPathComponent("chat/messages/\(safe).jsonl")
            else { return false }
            return SnapshotTailOpLog.fileStamp(path) == revision
        }
    }

    func consumeEnqueuedMessage(sessionId: String, runId: String, hidden: Bool = false) async throws
        -> (origin: AfterTurnOrigin?, cleared: Bool, missing: HiddenInputWithoutRow?) {
        let path = dataRoot.appendingPathComponent("chat/messages/\(sessionId).jsonl")
        return try await DurableFiles.withFileLock(path) {
            let before = hidden ? SnapshotTailOpLog.fileStamp(path) : nil
            let (rows, report) = try await DurableFiles.readJSONLReporting(path)
            guard report.isClean else {
                throw ChatOrchestrationError.underlying("Queued input cannot be consumed until its transcript is repaired")
            }
            let origin = try Self.afterTurnOrigin(in: rows, sessionId: sessionId, runId: runId)
            var foundUser = false
            let index = rows.firstIndex { value in
                guard case .object(let row) = value, SentTurnContext.matches(row, runID: runId, userMessageID: nil) else { return false }
                foundUser = true
                return row["metadata"]?.objectValue?["awaitingConsumption"] == .bool(true)
            }
            if let index { try Self.clearQueueMarker(in: rows, index: index, at: path) }
            if !foundUser, let before, before != .absent, before == SnapshotTailOpLog.fileStamp(path) {
                return (origin, false, HiddenInputWithoutRow(runID: runId, path: path, revision: before))
            }
            return (origin, index != nil, nil)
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
                                answerFor: phoneRunID, messageId: phoneRunID ?? UUID().uuidString, turn: turn)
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
        let path = dataRoot.appendingPathComponent("chat/messages/\(resolvedSession).jsonl")
        return try await DurableFiles.withFileLock(path) {
            let (rows, report) = try await DurableFiles.readJSONLReporting(path)
            let committed = rows.contains { row in
                guard case .object(let object) = row else { return false }
                return object["role"] == .string("user")
                    && object["sessionId"] == .string(resolvedSession)
                    && object["runId"] == .string(runId)
                    && object["content"] == .string(message)
            }
            guard committed || report.isClean else {
                throw ChatOrchestrationError.underlying("Steering enqueue reconciliation is unavailable")
            }
            let origin = Result<AfterTurnOrigin?, any Error> {
                guard report.isClean else {
                    throw ChatOrchestrationError.underlying("Steering origin reconciliation is unavailable")
                }
                return try Self.afterTurnOrigin(in: rows, sessionId: resolvedSession, runId: runId)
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
