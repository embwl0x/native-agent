import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `CodexCompletionTranscriptEvidence.swift` | Read exact completion, attachment and saved-input evidence |

public enum CodexCompletionTranscriptEvidence {
    public enum RecoveryError: Error, Equatable {
        case corruptBinding
        case ambiguousBinding
    }

    static func identityRow(for attachment: MultimodalAttachment) -> [String: JSONValue] {
        [
            "id": .string(attachment.id),
            "type": .string(attachment.type),
            "mime": .string(attachment.mime),
            "name": .string(attachment.name ?? ""),
            "byteSize": .int(Int64(attachment.byteSize)),
        ]
    }

    public static func responseDigest(
        sessionId: String,
        runId: String,
        content: String,
        attachments: [MultimodalAttachment],
        outboundReply: String? = nil,
        outboundWorkingCommentary: JSONValue? = nil
    ) -> String {
        let attachmentRows: [JSONValue] = attachments.map { attachment in
            var row = identityRow(for: attachment)
            if let path = attachment.path, !path.isEmpty { row["path"] = .string(path) }
            return .object(row)
        }
        var fields: [String: JSONValue] = [
            "attachments": .array(attachmentRows),
            "content": .string(content),
            "runId": .string(runId),
            "sessionId": .string(sessionId),
        ]
        if let outboundReply { fields[TurnRunner.outboundReplyKey] = .string(outboundReply) }
        fields[TurnRunner.outboundWorkingCommentaryKey] = outboundWorkingCommentary
        let payload = JSONValue.object(fields)
        let bytes = (try? payload.serializedData(pretty: false)) ?? Data()
        return SHA256Hex.of(bytes)
    }

    static func recoverRunId(
        from rows: [HistoryChatMessage],
        deliveryId: String,
        requestDigest: String?,
        sessionId: String
    ) throws -> String? {
        var matches: [String] = []
        for row in rows where row.role == "assistant" && row.row.savedSession == sessionId && row.row.hasWords {
            guard let runId = row.savedRunID, case .object(let binding)? = row.facts["codexCompletion"],
                  binding["deliveryId"] == .string(deliveryId), case .string(let rowRequestDigest)? = binding["requestDigest"],
                  requestDigest == nil || rowRequestDigest == requestDigest,
                  case .object(let metadata)? = try row.opened()["metadata"] else { continue }
            let attachments = try decodeAttachments(metadata["attachments"])
            try validateBinding(metadata, sessionId: sessionId, runId: runId, content: row.content, attachments: attachments,
                                deliveryId: deliveryId, requestDigest: requestDigest)
            matches.append(runId)
        }
        guard matches.count <= 1 else { throw RecoveryError.ambiguousBinding }
        return matches.first
    }

    static func validateBinding(
        _ metadata: [String: JSONValue], sessionId: String, runId: String, content: String,
        attachments: [MultimodalAttachment], deliveryId: String?, requestDigest: String?
    ) throws {
        guard let value = metadata["codexCompletion"] else { return }
        guard case .object(let binding) = value,
              case .string(let rowDelivery)? = binding["deliveryId"], deliveryId == nil || rowDelivery == deliveryId,
              case .string(let rowRequestDigest)? = binding["requestDigest"], requestDigest == nil || rowRequestDigest == requestDigest,
              case .string? = binding["model"], case .string(let storedDigest)? = binding["responseDigest"],
              try responseDigest(sessionId: sessionId, runId: runId, content: content, attachments: attachments,
                outboundReply: TurnRunner.savedOutboundReply(in: metadata),
                outboundWorkingCommentary: metadata[TurnRunner.outboundWorkingCommentaryKey]) == storedDigest
        else { throw RecoveryError.corruptBinding }
    }

    public struct SavedTurnInput: Sendable {
        public let runId: String
        public let content: String
        public let attribution: MessageAttribution?
        public let awaitingConsumption: Bool
        public let attachments: Result<[MultimodalAttachment], any Error>
    }

    public static func savedTurnInputs(dataRoot: URL, sessionId: String) async throws -> [SavedTurnInput] {
        try await SessionHistoryReader(dataRoot: dataRoot).savedLines(forSessionId: sessionId).compactMap { line in
            guard let message = line.message, message.role == "user", let run = message.savedRunID else { return nil }
            let awaiting = message.facts["awaitingConsumption"] == .bool(true)
            return SavedTurnInput(runId: run, content: message.content, attribution: .recorded(in: message.facts),
                                  awaitingConsumption: awaiting, attachments: !awaiting ? .success([]) : Result {
                try savedAttachments(message.passing()?.objectValue?["metadata"]?.objectValue?["attachments"], dataRoot: dataRoot)
            })
        }
    }

    public static func savedAttachments(_ value: JSONValue?, dataRoot: URL) throws -> [MultimodalAttachment] {
        try restored(decodeAttachments(value), dataRoot: dataRoot)
    }

    static func restored(_ attachments: [MultimodalAttachment], dataRoot: URL) throws -> [MultimodalAttachment] {
        for file in attachments where file.utterance?.audioReference == nil && file.base64.isEmpty {
            if try MacChatFiles.location(file, root: dataRoot) != nil { continue }
            guard let path = file.path, let facts = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  facts.isRegularFile == true, facts.fileSize == file.byteSize else {
                throw ChatOrchestrationError.underlying("I can’t find the saved attachment. Attach it again to retry.")
            }
        }
        return attachments
    }

    @concurrent static func replay(_ files: [PersistedAttachment], dataRoot: URL) async throws -> [MultimodalAttachment] {
        let values = try files.map { file in
            guard let shown = file.shown else { throw RecoveryError.corruptBinding }
            return shown
        }
        return try restored(values, dataRoot: dataRoot)
    }

    static func decodeAttachments(_ value: JSONValue?) throws -> [MultimodalAttachment] {
        guard let value else { return [] }
        guard case .array(let rows) = value else { throw RecoveryError.corruptBinding }
        return try rows.map { row in
            guard let shown = (try? row.decoded(as: PersistedAttachment.self))?.shown else { throw RecoveryError.corruptBinding }
            return shown
        }
    }
}
