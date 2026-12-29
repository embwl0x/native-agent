import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import DeskCore
import MacNerves
import MindCore
// Blueprint: | `TurnRunner+InteractionTranscript.swift` | `TurnRunner`; Card rows and redacted receipts, and the views the call showed, named on its row |

extension TurnRunner {
    private static let persistedToolInputMaximumCharacters = 4_000
    private static let persistedToolResultMaximumCharacters = 8_000

    nonisolated static func replayToolResult(in metadata: [String: JSONValue]) -> (payload: JSONValue, isError: Bool) {
        let payload: JSONValue
        if case .string(let raw)? = metadata["resultSummary"], let saved = try? JSONValue.parse(Data(raw.utf8)) {
            payload = saved
        } else {
            payload = .object(["status": .string("unknown"), "effects": .string("unknown"),
                "reason": .string("The saved receipt could not be read after the restart; check the effect before repeating the call.")])
        }
        let isError = metadata["ok"] == .bool(false) || ToolResult(payload).carriesFailureEvidence
        guard case .object(var fields) = payload else { return (payload, isError) }
        if let images = metadata["generatedImages"] { fields["generatedImages"] = images }
        for key in [ActDid.key, "landedEffect"] { if let said = metadata[key] { fields[key] = said } }
        return (.object(fields), isError)
    }

    @discardableResult
    func appendToolMessage(
        sessionId: String,
        runId: String?,
        toolName: String,
        invocationID: String,
        input: JSONValue,
        ranCall: (tool: String, input: [String: JSONValue]),
        result: JSONValue,
        ok: Bool,
        cognitiveResult: ChatToolOutcome.CognitiveResult? = nil,
        source: String,
        turn: Turn
    ) async throws -> Bool {
        guard let safeSessionId = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else {
            throw ChatOrchestrationError.underlying("invalid chat session id")
        }
        let messageSource = ChatThreadKind.normalizedSource(source)
        let messageSurface = ChatThreadKind.surface(transcriptSource: messageSource)
        let originalResult = result
        let reply = ToolResult(originalResult)
        let redactedInput = MacInjectionArgRedaction.redactedPayload(tool: toolName, payload: input, turn: turn)
        let safeInputJSON = Self.boundedRedactedToolReceipt(
            try redactedInput.serialize(pretty: false),
            maximumCharacters: Self.persistedToolInputMaximumCharacters, label: "tool input")
        let ranTool = ranCall.tool
        let safeResult = MacInjectionResultRedaction.redacted(tool: ranTool,
            result: MacScreenViewResultRedaction.redacted(tool: ranTool, result: result), turn: turn)
        let safeResultJSON = try safeResult.serialize(pretty: false)
        let safeResultSummary = PersistedToolReceipt.project(tool: ranTool, value: safeResult, json: safeResultJSON,
            maximumCharacters: Self.persistedToolResultMaximumCharacters)
            ?? Self.boundedRedactedToolReceipt(safeResultJSON,
                maximumCharacters: Self.persistedToolResultMaximumCharacters, label: "tool result")
        let callInput = input.objectValue ?? [:]
        let appraisalExpectsEffect = SecurityCenter.appraisalExpectsEffect(
            tool: toolName,
            input: callInput,
            dataRoot: dataRoot,
            turn: turn
        )
        let path = DataRootPaths.liveTranscript(safeSessionId, in: dataRoot)
        let messageId = UUID().uuidString
        let persistedAt = clock()
        let createdAt = NativeTimestampFormat.fractionalZulu(persistedAt)
        var record: [String: JSONValue] = [
            "id": .string(messageId),
            "sessionId": .string(sessionId),
            "role": .string("tool"),
            "content": .string(""),
            "createdAt": .string(createdAt),
            "source": .string(messageSource),
        ]
        if let runId { record["runId"] = .string(runId) }
        let pendingApprovalID = ChatTranscriptToolMessageKind.pendingApprovalID(in: originalResult)
        let askTakenBack = pendingApprovalID.flatMap { id in
            try? ApprovalInbox(root: dataRoot).recordsUnlocked().contains { $0.id == id && $0.takenBack }
        } ?? false
        if pendingApprovalID != nil,
           let asked = ChatTranscriptToolMessageKind.pendingApprovalReason(in: originalResult) {
            record["content"] = .string(asked)
        }
        let requestedInteraction = InlineInteractionNeed.interaction(in: originalResult)
        let raisedInteraction = requestedInteraction.map { Self.scrubbedCardDisplay($0) }
        let origin = TurnEnvelope.current(turn: turn, surface: messageSurface)
        var metadata: [String: JSONValue] = [
            "kind": .string(
                raisedInteraction != nil
                    ? InlineInteractionWire.transcriptKind
                    : pendingApprovalID == nil
                        ? ChatTranscriptToolMessageKind.toolUse
                        : askTakenBack ? ChatTranscriptToolMessageKind.approvalTakenBack : ChatTranscriptToolMessageKind.approvalPending
            ),
            "toolName": .string(toolName),
            CrossedMessage.invocation: .string(invocationID),
            "inputJSON": .string(safeInputJSON),
            "resultSummary": .string(safeResultSummary),
            "ok": .bool(ok),
            "envelope": origin.persistedMetadata(),
        ]
        metadata["ranCall"] = try savedCall(ranTool, input: ranCall.input, turn: turn)
        let generated = ChatGeneratedImageArtifacts.generatedImages(ranTool, ranCall.input, originalResult)
        if !generated.isEmpty { metadata["generatedImages"] = .array(generated) }
        let shown = StepSights.shown(turn: turn, step: invocationID, tool: ranTool, input: ranCall.input,
            result: originalResult, generated: generated)
        if !shown.isEmpty { metadata["shown"] = .array(shown) }
        metadata[ActDid.key] = originalResult.objectValue.flatMap { ActDid(in: $0) }.map { .string($0.rawValue) }
        if let id = ChatTranscriptEvidenceRendering.returnedIdentifier(originalResult) {
            metadata["resultReturnedID"] = .string(ChatSecretRedactor.redactText(id))
        }
        if let effects = ChatTranscriptEvidenceRendering.receiptField("effects", in: originalResult) {
            metadata["resultEffects"] = .string(ChatSecretRedactor.redactText(
                String(ChatTranscriptEvidenceRendering.receiptValue(effects).prefix(512))
            ))
        }
        let call = ChatTranscriptEvidenceRendering.callName(toolName, callInput)
        let steps = ReceiptSteps(call: call, input: redactedInput.objectValue ?? [:], result: safeResult.objectValue ?? [:])
        var evidence = ChatTranscriptEvidenceRendering.receiptEvidence(call: call, result: safeResult, steps: steps)
        let steered = call == "app script" || originalResult.objectValue?["ability_run"] != nil
        let sources = steered ? turn.peerSteering?.checkpointSources ?? [] : PeerDataTaintDispatcher.remoteProvenances(in: originalResult)
        if case .object(var fields) = evidence {
            let whose = WhoseWords.labels(originalResult.objectValue?[WhoseWords.key]).map { JSONValue.string(ChatSecretRedactor.redactText($0)) }
            fields[WhoseWords.key] = whose.isEmpty && steered && ToolResult(originalResult).outcome != .succeeded ? .string(WhoseWords.notRecorded) : .array(whose)
            if steered || !sources.isEmpty { fields["peer_sources"] = .array(sources.map { .string(ChatSecretRedactor.redactText($0)) }) }
            evidence = .object(ChatTranscriptEvidenceRendering.restoringReceiptBoundaries(fields))
        }
        metadata["receiptEvidence"] = evidence
        metadata[CrossedMessage.trace] = .string(turn.id)
        let crossed = ReceiptSteps.crossed(tool: toolName, input: redactedInput.objectValue ?? [:], result: safeResult.objectValue ?? [:],
                                           steps: steps, invocation: invocationID, turn: turn)
        metadata[CrossedMessage.act] = try crossed.map { try JSONValue.fromEncodable($0) }
        if let raisedInteraction {
            try stampInteraction(raisedInteraction, requested: requestedInteraction, in: &metadata,
                sessionId: sessionId, runId: runId, toolName: toolName, ranTool: ranTool, input: input,
                safeInputJSON: safeInputJSON, messageSurface: messageSurface, origin: origin, turn: turn)
        }
        if let pendingApprovalID {
            metadata["approvalId"] = .string(pendingApprovalID)
        }
        if case .object(let object) = originalResult,
           case .string(let recordedStatus)? = object["status"] {
            metadata["resultClass"] = .string(reply.outcome.rawValue)
            metadata["resultStatus"] = .string(recordedStatus)
        }
        let views = turn.shownViews?.take(session: sessionId) ?? []
        if !views.isEmpty {
            metadata["views"] = .array(views.map(\.view).map {
                .object(["pane": .string($0.pane), "showing": .string($0.showing), "title": .string($0.title)])
            })
        }
        let receipts = steps?.rows.compactMap(\.receipt) ?? [safeResult.objectValue?["undo"]?.objectValue?["args"]?.objectValue?["receipt"]?.stringValue].compactMap { $0 }
        try UndoEndings.attach(receipts, to: &metadata, session: sessionId, root: dataRoot, turn: turn)
        record["metadata"] = .object(metadata)
        let toolRow: JSONValue = .object(record)
        let filed: (card: InlineInteraction?, changed: Bool)
        do {
            filed = try await Self.appendTranscriptRow(toolRow,
                raisedBy: originalResult.objectValue?["dispatch_receipt_id"]?.stringValue ?? turn.act, to: path, turn: turn)
        } catch {
            await NativeAgentCore.settle {
                if !views.isEmpty, !(await Self.mayHold(messageId, at: path)) { for view in views { await view.end() } }
            }
            throw error
        }
        if raisedInteraction != nil, filed.changed {
            InlineInteractionDelivery.notify(sessionID: sessionId, dataRoot: dataRoot)
        }
        await observeCognitiveTool(
            sessionId: sessionId,
            runId: runId,
            toolName: ranTool,
            invocationID: invocationID,
            resultSummary: safeResultSummary,
            receipt: safeResult,
            ok: ok,
            cognitiveResult: cognitiveResult,
            appraisalExpectsEffect: appraisalExpectsEffect,
            effects: { if case .string(let value)? = metadata["resultEffects"] { value } else { nil } }(),
            source: messageSource,
            createdAt: createdAt,
            messageId: messageId
        )
        return safeResultJSON.count <= Self.persistedToolResultMaximumCharacters
    }

    private func savedCall(_ ranTool: String, input: [String: JSONValue], turn: Turn) throws -> JSONValue {
        let ranInput = ChatSecretRedactor.redactValue(
            MacInjectionArgRedaction.redactedPayload(tool: ranTool, payload: .object(input), turn: turn))
        let encodedInput = try ranInput.serialize(pretty: false)
        let savedInput: JSONValue
        if encodedInput.count > Self.persistedToolInputMaximumCharacters {
            savedInput = .object(["_transcript_input": .string("Tool input truncated in transcript.")])
        } else if ChatSecretRedactor.redactText(encodedInput) != encodedInput {
            savedInput = .object(["_transcript_input": .string("Tool input redacted in transcript.")])
        } else {
            savedInput = ranInput
        }
        return .object(["tool": .string(ranTool), "input": savedInput])
    }

    private func stampInteraction(_ raisedInteraction: InlineInteraction, requested requestedInteraction: InlineInteraction?,
                                  in metadata: inout [String: JSONValue], sessionId: String, runId: String?, toolName: String,
                                  ranTool: String, input: JSONValue, safeInputJSON: String, messageSurface: String,
                                  origin: TurnEnvelope, turn: Turn) throws {
        metadata["choiceSubject"] = try requestedInteraction.flatMap { try Self.choiceSubject($0) }
        var stamped = raisedInteraction
        if stamped.continuation == nil {
            let inputJSON = try input.serialize(pretty: false)
            let exactArguments = safeInputJSON == inputJSON ? inputJSON : nil
            stamped.continuation = try InlineInteraction.Continuation.stamped(
                for: stamped, sessionID: sessionId, originRunId: runId,
                toolName: toolName,
                toolArgumentsJSON: ranTool == InlineInteractionWire.toolName
                    ? nil
                    : exactArguments,
                mode: ranTool == InlineInteractionWire.toolName
                    ? .continueTurn
                    : .retryBlockedTool,
                peerSurface: messageSurface, originEnvelope: origin, dataRoot: dataRoot,
                turn: turn)
        }
        metadata[InlineInteractionWire.metadataKey] = try Self.encoded(stamped)
        metadata["interactionId"] = .string(stamped.id)
    }

    private static func mayHold(_ row: String, at path: URL) async -> Bool {
        guard let read = try? await DurableFiles.withFileLock(path, { try await StandingTranscripts.saved(at: path) }) else { return true }
        return read.rows.contains { $0.savedMessageID == row }
    }

    public enum InlineInteractionResolveError: LocalizedError {
        case notFound
        case staleRevision(expected: Int, actual: Int)
        case alreadySettled(String)
        case noControl(String)
        case usersCard

        public var errorDescription: String? {
            switch self {
            case .notFound:
                return "That request is no longer in this conversation."
            case .staleRevision(let expected, let actual):
                return "This card moved on (expected \(expected), found \(actual)). Reopen it."
            case .alreadySettled(let state):
                return "That was already \(state)."
            case .usersCard:
                return "That card is in the user's conversation waiting for them, so answering it is theirs. "
                    + "Nothing was changed; Not now still withdraws your ask."
            case .noControl(let detail):
                return detail
            }
        }
    }

    package static func checkedInlineInteraction(in row: JSONValue, lifeID: String? = nil) throws -> InlineInteraction? {
        try InlineInteractionWire.checkedCard(in: row, lifeID: lifeID)
    }

    @discardableResult
    @concurrent package static func persistInlineInteraction(
        _ interaction: InlineInteraction, at file: URL,
        ifRevision expected: Int? = nil, expecting: (@Sendable (InlineInteraction) -> Bool)? = nil
    ) async throws -> InlineInteraction {
        let lifeID = try DataRootLife.current(in: file.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent())
        return try await DurableFiles.withFileLock(file) { () async throws -> InlineInteraction in
            let read = try await StandingTranscripts.saved(at: file)
            guard let row = read.rows.first(where: { $0.isCard && $0.row.interactionID == interaction.id }) else {
                throw read.cardMayBeUnread ?? InlineInteractionResolveError.notFound
            }
            let object = try row.opened()
            guard let persisted = try checkedInlineInteraction(in: .object(object), lifeID: lifeID) else {
                throw InlineInteractionResolveError.notFound
            }
            if let expected {
                guard persisted.revision == expected else {
                    throw InlineInteractionResolveError.staleRevision(
                        expected: expected, actual: persisted.revision
                    )
                }
            }
            if let expecting {
                guard expecting(persisted) else {
                    throw InlineInteractionResolveError.staleRevision(
                        expected: interaction.revision, actual: persisted.revision
                    )
                }
            }
            guard case .object(let metadata)? = object["metadata"] else { throw InlineInteractionResolveError.notFound }
            var written = interaction
            if persisted.state == .running, let newest = persisted.continuation, newest.askedBy != written.continuation?.askedBy {
                let letGo = written.continuation?.state == .invalidated
                written.continuation = newest
                written.declineConsequence = persisted.declineConsequence
                if letGo { written.continuation?.state = .invalidated }
            }
            let saved = persisted.receiptIDs ?? []
            let joined = saved + (written.receiptIDs ?? []).filter { !saved.contains($0) }
            written.receiptIDs = joined.isEmpty ? nil : joined
            let receipt = try receipted(written, in: metadata)
            try await read.note(over: row) { $0["metadata"] = .object(receipt) }
            return written
        }
    }

    static func receipted(_ card: InlineInteraction, in metadata: [String: JSONValue]) throws -> [String: JSONValue] {
        var metadata = metadata
        metadata[InlineInteractionWire.metadataKey] = try encoded(card)
        let reply = ToolResult(inlineInteractionReceiptEnvelope(card))
        metadata["resultSummary"] = .string(try reply.payload.serialize(pretty: false))
        metadata["resultStatus"] = .string(card.state.name)
        metadata["resultClass"] = .string(reply.outcome.rawValue)
        if let summary = card.state.outcome?.summary, !summary.isEmpty { metadata["resultBody"] = .string(summary) }
        metadata["ok"] = .bool(card.state.outcome != nil)
        return metadata
    }

    package static func inlineInteractionReceiptEnvelope(_ interaction: InlineInteraction) -> JSONValue {
        .object(inlineInteractionReceiptFields(interaction))
    }

    package static func inlineInteractionReceiptFields(_ interaction: InlineInteraction) -> [String: JSONValue] {
        if let reason = interaction.continuationFailure {
            return ["status": .string("failed"), "ok": .bool(false), "error": .string(reason),
                "consent": .string(interaction.state.outcome?.summary ?? interaction.declineConsequence)]
        }
        switch interaction.state {
        case .stopped(let reason):
            return ["status": .string("stopped"), "reason": .string(reason)]
        case .settled(let outcome):
            return [
                "status": .string("succeeded"),
                "ok": .bool(true),
                "detail": .string(outcome.summary),
            ]
        case .declined:
            return [
                "status": .string("cancelled"),
                "detail": .string(interaction.declineConsequence),
            ]
        case .superseded:
            return [
                "status": .string("cancelled"),
                "detail": .string("I asked this again, and the newer card took this one's place. This call did not run."),
            ]
        case .failed(let reason):
            return [
                "status": .string("failed"),
                "ok": .bool(false),
                "error": .string(reason),
            ]
        default:
            return [
                "status": .string(InlineInteractionWire.waitingStatus),
                "detail": .string(interaction.why),
            ]
        }
    }

    @concurrent package static func fileInlineInteraction(
        _ interaction: InlineInteraction, sessionID: String,
        resumable: Bool = true, toolName: String? = nil, toolArgumentsJSON: String? = nil,
        toolCallId: String? = nil, requestingTool: String? = nil,
        origin: TurnEnvelope, dataRoot: URL,
        turn: Turn
    ) async throws -> (card: InlineInteraction, changed: Bool) {
        guard let safeSession = NativeAgentChatSessionID.normalizedPathComponent(sessionID) else {
            throw ChatOrchestrationError.underlying("invalid chat session id")
        }
        var stamped = scrubbedCardDisplay(interaction)
        if stamped.continuation == nil {
            stamped.continuation = try InlineInteraction.Continuation.stamped(
                for: stamped, sessionID: sessionID, originRunId: turn.run, toolCallId: toolCallId,
                toolName: toolName, toolArgumentsJSON: toolArgumentsJSON,
                mode: toolName == nil ? .continueTurn : .retryBlockedTool,
                state: resumable ? .waiting : .invalidated,
                peerSurface: origin.surface, originEnvelope: origin, dataRoot: dataRoot, turn: turn)
        }
        let envelope = inlineInteractionReceiptEnvelope(stamped)
        var metadata: [String: JSONValue] = [
            "kind": .string(InlineInteractionWire.transcriptKind),
            "toolName": .string(requestingTool ?? toolName ?? InlineInteractionWire.toolName),
            "inputJSON": .string("{}"), "resultSummary": .string(try envelope.serialize(pretty: false)),
            "resultStatus": .string(stamped.state.name), "ok": .bool(false),
            InlineInteractionWire.metadataKey: try encoded(stamped), "interactionId": .string(stamped.id),
            "envelope": origin.persistedMetadata(),
        ]
        metadata["choiceSubject"] = try choiceSubject(interaction)
        let row: JSONValue = .object([
            "id": .string(UUID().uuidString.lowercased()), "sessionId": .string(sessionID),
            "role": .string("tool"), "content": .string(""),
            "createdAt": .string(NativeTimestampFormat.plainZulu(Date())),
            "source": .string(ChatThreadKind.transcriptSource(surface: origin.surface)),
            "runId": .string(stamped.continuation?.resumeRunId ?? stamped.id),
            "metadata": .object(metadata),
        ])
        let path = DataRootPaths.liveTranscript(safeSession, in: dataRoot)
        let filed = try await appendTranscriptRow(row, raisedBy: turn.act, to: path)
        guard let retained = filed.card else {
            throw ChatOrchestrationError.underlying("The interaction append returned no card.")
        }
        return (retained, filed.changed)
    }

    nonisolated static func redactedProgressEvent(_ event: TurnStreamEvent) -> TurnStreamEvent {
        switch event {
        case .toolUse(let id, let name, let input):
            return .toolUse(id: id, name: name, input: ChatSecretRedactor.redactValue(input))
        case .toolResult(let id, let name, let output):
            return .toolResult(id: id, name: name, output: ChatSecretRedactor.redactValue(output))
        case .error(let message):
            return .error(ChatSecretRedactor.redactText(message))
        default:
            return event
        }
    }

    public nonisolated static func redactedPersistedToolResult(
        tool: String, json: String, turn: Turn?
    ) -> String {
        let safeResult = ChatToolJSONRedaction.redactedResultJSON(tool: tool, json: json, turn: turn)
        if let value = try? JSONValue.parse(Data(safeResult.utf8)),
           let receipt = PersistedToolReceipt.project(
            tool: tool, value: value, json: safeResult, maximumCharacters: persistedToolResultMaximumCharacters
        ) { return receipt }
        return boundedRedactedToolReceipt(
            safeResult,
            maximumCharacters: persistedToolResultMaximumCharacters,
            label: "tool result"
        )
    }

    public nonisolated static func redactedPersistedToolInput(tool: String, json: String, turn: Turn?) -> String {
        boundedRedactedToolReceipt(
            ChatToolJSONRedaction.injectionRedactedArgJSON(tool: tool, json: json, turn: turn),
            maximumCharacters: persistedToolInputMaximumCharacters,
            label: "tool input"
        )
    }

    package static func scrubbedCardDisplay(_ interaction: InlineInteraction) -> InlineInteraction {
        var copy = interaction
        copy.title = Self.scrubbedCardText(copy.title, maximumCharacters: 120)
        copy.why = Self.scrubbedCardText(copy.why, maximumCharacters: 400)
        copy.primaryActionLabel = Self.scrubbedCardText(
            copy.primaryActionLabel, maximumCharacters: 80)
        copy.secondaryActionLabel = copy.secondaryActionLabel.map {
            Self.scrubbedCardText($0, maximumCharacters: 80)
        }
        copy.declineConsequence = Self.scrubbedCardText(
            copy.declineConsequence, maximumCharacters: 400)
        copy.persistenceNote = copy.persistenceNote.map {
            Self.scrubbedCardText($0, maximumCharacters: 240)
        }
        copy.cardProse = copy.cardProse.map { Self.scrubbedCardText($0, maximumCharacters: 400) }
        copy.options = copy.options.map { option in
            var option = option
            option.label = Self.scrubbedCardText(option.label, maximumCharacters: 120)
            option.detail = option.detail.map {
                Self.scrubbedCardText($0, maximumCharacters: 240)
            }
            return option
        }
        if case .settled(var outcome) = copy.state {
            outcome.summary = Self.scrubbedCardText(outcome.summary, maximumCharacters: 240)
            copy.state = .settled(outcome)
        }
        if case .failed(let reason) = copy.state {
            copy.state = .failed(
                reason: Self.scrubbedCardText(reason, maximumCharacters: 240))
        }
        return copy
    }

    private nonisolated static func scrubbedCardText(
        _ value: String, maximumCharacters: Int
    ) -> String {
        let window = String(value.prefix(maximumCharacters + 512))
        return String(TurnSecretRedactor.redactDisplayText(window).prefix(maximumCharacters))
    }

    private nonisolated static func boundedRedactedToolReceipt(
        _ value: String,
        maximumCharacters: Int,
        label: String
    ) -> String {
        guard maximumCharacters > 0 else { return "" }
        let sourceCount = value.count
        guard sourceCount > maximumCharacters else {
            return ChatSecretRedactor.redactText(value)
        }
        let redactionWindow = String(value.prefix(maximumCharacters + 512))
        let redacted = ChatSecretRedactor.redactText(redactionWindow)
        let omitted = sourceCount - maximumCharacters
        return String(redacted.prefix(maximumCharacters))
            + "\n[... \(label) truncated in transcript; \(omitted) characters omitted ...]"
    }

}
