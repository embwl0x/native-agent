import Foundation
import CryptoKit
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import DeskCore
import MacNerves
import MindCore
// Blueprint: | `TurnRunner+LivedObservations.swift` | `TurnRunner`; Explicit provenance and bounded cognitive events |

extension TurnRunner {
    static func incomingUser(in rows: [HistoryChatMessage], sessionId: String, runId: String) throws
        -> (row: HistoryChatMessage?, origin: AfterTurnOrigin?) {
        var matches = rows.lazy.filter { SentTurnContext.matches($0, runID: runId, userMessageID: nil) }.makeIterator()
        guard let row = matches.next() else { return (nil, nil) }
        guard matches.next() == nil else {
            throw ChatOrchestrationError.underlying("incoming turn identity is ambiguous")
        }
        guard row.row.hasWords, let id = row.savedMessageID else { return (row, nil) }
        return (row, AfterTurnOrigin(sessionId: sessionId, runId: runId,
            messageId: id, occurredAt: row.recordedDate, userMessage: row.content,
            attribution: .recorded(in: row.facts)))
    }

    func observeCognitiveMessage(
        sessionId: String,
        role: String,
        content: String,
        runId: String?,
        source: String,
        createdAt: String,
        messageId: String,
        origin: ChatMessageOrigin? = nil,
        messageMetadata: [String: JSONValue],
        recalledMemoryIds: [String] = [],
        mechanicalRow: CognitiveMechanicalRowKind? = nil
    ) async {
        guard let cognitiveRuntime, let event = Self.cognitiveMessageEvent(
            sessionId: sessionId, role: role, content: content, runId: runId, source: source,
            occurredAt: NativeTimestampFormat.parseISO8601FractionalFirst(createdAt) ?? clock(),
            messageId: messageId, origin: origin, messageMetadata: messageMetadata, recalledMemoryIds: recalledMemoryIds,
            mechanicalRow: mechanicalRow, providerLifecycleObserverInstalled: providerLifecycleObserverInstalled
        ) else { return }
        await cognitiveRuntime.observe(event)
    }

    public static func savedUserRowEvent(dataRoot: URL, sessionId: String, messageId: String) async -> CognitiveEvent? {
        guard let safeSession = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else { return nil }
        let path = dataRoot.appendingPathComponent("chat/messages/\(safeSession).jsonl")
        let found = try? await DurableFiles.withFileLock(path) { () -> [String: JSONValue]? in
            let matches = try await StandingTranscripts.saved(at: path).rows.filter { $0.savedMessageID == messageId }
            return matches.count == 1 ? try matches[0].opened() : nil
        }
        guard let row = found,
              row["role"] == .string("user"), row["sessionId"] == .string(sessionId),
              case .string(let content)? = row["content"], case .string(let source)? = row["source"],
              case .string(let createdAt)? = row["createdAt"],
              let occurredAt = NativeTimestampFormat.parseISO8601FractionalFirst(createdAt) else { return nil }
        let runId: String?
        switch row["runId"] {
        case nil, .null?: runId = nil
        case .string(let id)?: runId = id
        default: return nil
        }
        var origin: ChatMessageOrigin?
        var mechanicalRow: CognitiveMechanicalRowKind?
        switch row["metadata"] {
        case nil, .null?: break
        case .object(let metadata)?:
            if let recorded = metadata["origin"] {
                guard let read = try? JSONDecoder().decode(ChatMessageOriginMetadata.self, from: recorded.serializedData(pretty: false)),
                      let surface = read.surface else { return nil }
                var authored: ChatMessageAuthorship?
                if let raw = read.authored {
                    guard let parsed = ChatMessageAuthorship(rawValue: raw) else { return nil }
                    authored = parsed
                }
                origin = ChatMessageOrigin(surface: surface, agent: read.agent, authored: authored)
            }
            if let stamp = metadata[CognitiveMechanicalRowKind.metadataKey] {
                guard case .string(let raw) = stamp, let kind = CognitiveMechanicalRowKind(rawValue: raw) else { return nil }
                mechanicalRow = kind
            }
        default: return nil
        }
        return cognitiveMessageEvent(
            sessionId: sessionId, role: "user", content: content, runId: runId, source: source,
            occurredAt: occurredAt, messageId: messageId, origin: origin, messageMetadata: row["metadata"]?.objectValue ?? [:],
            mechanicalRow: mechanicalRow, providerLifecycleObserverInstalled: false)
    }

    nonisolated static func cognitiveMessageEvent(
        sessionId: String,
        role: String,
        content: String,
        runId: String?,
        source: String,
        occurredAt: Date,
        messageId: String,
        origin: ChatMessageOrigin?,
        messageMetadata: [String: JSONValue],
        recalledMemoryIds: [String] = [],
        mechanicalRow: CognitiveMechanicalRowKind?,
        providerLifecycleObserverInstalled: Bool
    ) -> CognitiveEvent? {
        let normalizedRole = role.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let author = normalizedRole == "user" ? MessageAttribution.recorded(in: messageMetadata) : nil
        let sender = normalizedRole == "user" && author == nil ? TurnEnvelope.fromPersistedMetadata(messageMetadata["envelope"])?.otherSender : nil
        let kind: CognitiveEventKind
        let sourceClass: CognitiveSourceClass
        let importance: Double
        switch normalizedRole {
        case "user":
            kind = .userMessageReceived
            sourceClass = author?.observationSource ?? (origin == nil && sender == nil ? .userStated : .imported)
            importance = 0.65
        case "assistant":
            if mechanicalRow == .systemRow {
                kind = .providerFailure
                sourceClass = .observed
                importance = 0.85
            } else {
                kind = .assistantTurnCompleted
                sourceClass = .selfReported
                importance = 0.55
            }
        default:
            return nil
        }
        let redactedSummary = ChatSecretRedactor.redactText(content)
        var metadata: [String: JSONValue] = [
            "sessionId": .string(sessionId),
            "messageId": .string(messageId),
            "role": .string(normalizedRole),
            "source": .string(source),
        ]
        if normalizedRole == "user", let origin {
            var cognitiveOrigin: [String: JSONValue] = [
                "surface": .string(String(origin.surface.unicodeScalars.prefix(80))),
            ]
            if let agent = origin.agent {
                let boundedAgent = String(agent.unicodeScalars.prefix(80))
                if !boundedAgent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    cognitiveOrigin["agent"] = .string(boundedAgent)
                }
            }
            if let authored = origin.authored {
                cognitiveOrigin["authored"] = .string(authored.rawValue)
            }
            metadata["origin"] = .object(cognitiveOrigin)
        }
        if let runId { metadata["runId"] = .string(runId) }
        if author != nil { metadata["attribution"] = messageMetadata["attribution"] }
        if normalizedRole == "user", origin == nil, let sender { metadata[CognitiveCareProvenance.senderMetadataKey] = .string(sender) }
        if kind == .providerFailure, providerLifecycleObserverInstalled {
            metadata[CognitiveSomaticSignals.somaticOwnerMetadataKey] = .string(
                CognitiveSomaticSignals.providerLifecycleSomaticOwner
            )
        }
        if normalizedRole == "assistant", kind == .assistantTurnCompleted, !recalledMemoryIds.isEmpty {
            let bounded = Array(Set(recalledMemoryIds)).sorted().prefix(32)
            metadata["memoryRecordIds"] = .array(bounded.map { .string($0) })
        }
        if normalizedRole == "assistant", kind == .assistantTurnCompleted {
            metadata[CognitiveSubstrate.replyCharacterCountMetadataKey] =
                .int(Int64(redactedSummary.count))
            if redactedSummary.count > 500 {
                metadata[CognitiveSubstrate.replyTailMetadataKey] =
                    .string(String(redactedSummary.suffix(300)))
            }
        }
        if let mechanicalRow {
            metadata[CognitiveMechanicalRowKind.metadataKey] = .string(mechanicalRow.rawValue)
        }
        let turnKind = Self.cognitiveMessageTurnKind(
            mechanicalRow: mechanicalRow
        )
        let subject: CognitiveSubjectReference
        if normalizedRole == "assistant", kind == .assistantTurnCompleted {
            subject = CognitiveSubjectReference(
                type: "chat.assistant_turn",
                id: "\(sessionId):\(messageId)"
            )
        } else if kind == .userMessageReceived || kind == .userCorrection {
            subject = CognitiveSubjectReference(
                type: "chat.user_turn",
                id: "\(sessionId):\(messageId)"
            )
        } else {
            subject = CognitiveSubjectReference(type: "chat.session", id: sessionId)
        }
        return CognitiveEvent(
            id: "chat:\(sessionId):\(messageId)",
            kind: kind,
            subject: subject,
            sourceClass: sourceClass,
            occurredAt: occurredAt,
            summary: String(redactedSummary.prefix(500)),
            importance: importance,
            turnKind: turnKind,
            metadata: metadata
        )
    }

    nonisolated static func cognitiveMessageTurnKind(
        mechanicalRow: CognitiveMechanicalRowKind? = nil
    ) -> CognitiveTurnKind {
        mechanicalRow == nil ? .live : .mechanical
    }

    func observeCognitiveTool(
        sessionId: String,
        runId: String?,
        toolName: String,
        invocationID: String,
        resultSummary: String,
        receipt: JSONValue,
        ok: Bool,
        cognitiveResult: ChatToolOutcome.CognitiveResult?,
        appraisalExpectsEffect: Bool,
        effects: String? = nil,
        source: String,
        createdAt: String,
        messageId: String
    ) async {
        guard let cognitiveRuntime else { return }
        let exactCognitiveResult = cognitiveResult ?? (ok ? .succeeded : .failed)
        guard exactCognitiveResult != .unknown else { return }
        var metadata: [String: JSONValue] = [
            "sessionId": .string(sessionId),
            "messageId": .string(messageId),
            "toolName": .string(toolName),
            "toolInvocationId": .string(invocationID),
            "ok": .bool(ok),
            "source": .string(source),
            "appraisalExpectsEffect": .bool(appraisalExpectsEffect),
        ]
        if let runId { metadata["runId"] = .string(runId) }
        if let effects { metadata["effects"] = .string(effects) }
        let succeeded = exactCognitiveResult == .succeeded
        let status = succeeded ? "ok" : "failed"
        let words = succeeded ? resultSummary : ChatToolOutcome.failureDetail(receipt) ?? ""
        let summary = words.isEmpty ? "\(toolName) \(status)" : "\(toolName) \(status): \(words)"
        await cognitiveRuntime.observeBeside(CognitiveEvent(
            id: "chat-tool:\(sessionId):\(messageId)",
            kind: succeeded ? .toolSucceeded : .toolFailed,
            subject: CognitiveSubjectReference(type: "tool", id: toolName, label: toolName),
            sourceClass: .observed,
            occurredAt: NativeTimestampFormat.parseISO8601FractionalFirst(createdAt) ?? clock(),
            summary: String(summary.prefix(500)),
            importance: succeeded ? 0.55 : 0.8,
            metadata: metadata
        ))
    }

    nonisolated func observeCognitiveProgressEvent(
        sessionId: String,
        runId: String?,
        surface: String,
        event: TurnStreamEvent,
        invocationID: String?,
        turn: Turn
    ) async {
        guard let cognitiveRuntime else { return }
        switch event {
        case .toolUse(_, let name, let input):
            let safeName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !safeName.isEmpty else { return }
            let ranInput: [String: JSONValue] = if case .object(let fields) = input { fields } else { [:] }
            let ranTool = ToolNameAliases.ranTool(safeName, input: ranInput)
            guard !ToolCausalBoundary.hasCanonicalMotorOwner(tool: ranTool),
                  let invocationID else { return }
            let inputPreview = Self.compactCognitiveJSON(
                MacInjectionArgRedaction.redactedPayload(tool: safeName, payload: input, turn: turn.with(\.invocationID, invocationID))
            )
            var metadata: [String: JSONValue] = [
                "sessionId": .string(sessionId),
                "toolName": .string(ranTool),
                "toolInvocationId": .string(invocationID),
                "surface": .string(surface),
                "phase": .string("started"),
                "inputPreview": .string(inputPreview),
            ]
            if let runId { metadata["runId"] = .string(runId) }
            await cognitiveRuntime.observeBeside(CognitiveEvent(
                id: "chat-tool-start:\(invocationID)",
                kind: .toolStarted,
                subject: CognitiveSubjectReference(type: "tool", id: ranTool, label: ranTool),
                sourceClass: .observed,
                occurredAt: clock(),
                summary: inputPreview.isEmpty
                    ? "\(safeName) started"
                    : "\(safeName) started: \(inputPreview)",
                importance: 0.45,
                metadata: metadata
            ))

        case .error(let message):
            guard !providerLifecycleObserverInstalled else { return }
            let safe = ChatSecretRedactor.redactText(message)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !safe.isEmpty else { return }
            var metadata: [String: JSONValue] = [
                "sessionId": .string(sessionId),
                "surface": .string(surface),
                "phase": .string("progress_error"),
            ]
            if let runId { metadata["runId"] = .string(runId) }
            await cognitiveRuntime.observe(CognitiveEvent(
                id: "chat-provider-progress-error:\(sessionId):\(runId ?? "no-run"):\(Self.cognitiveDigest(safe))",
                kind: .providerFailure,
                subject: CognitiveSubjectReference(type: "chat.surface", id: surface, label: surface),
                sourceClass: .observed,
                occurredAt: clock(),
                summary: String(safe.prefix(500)),
                importance: 0.85,
                metadata: metadata
            ))

        case .toolResult, .unstartedStep, .delta, .final, .notice, .replyTextSettled, .proseKept, .shown, .writing, .thinking:
            return
        }
    }

    nonisolated private static func compactCognitiveJSON(_ value: JSONValue) -> String {
        do { return String(try value.serialize(pretty: false).prefix(240)) }
        catch { return "[Observation unavailable: JSON encoding failed (\(error.localizedDescription)). Repair its producing owner.]" }
    }

    nonisolated private static func cognitiveDigest(_ value: String) -> String {
        let digest = SHA256.hash(data: Data(value.utf8))
        return SHA256Hex.encode(digest).prefix(12).description
    }

}
