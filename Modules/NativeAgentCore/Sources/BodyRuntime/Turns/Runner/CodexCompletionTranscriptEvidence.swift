import Foundation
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

    public static func recoverRunId(
        from rows: [JSONValue],
        deliveryId: String,
        requestDigest: String?,
        sessionId: String
    ) throws -> String? {
        var matches: [String] = []
        for row in rows {
            guard case .object(let object) = row,
                  case .string(let role)? = object["role"], role == "assistant",
                  case .string(let rowSession)? = object["sessionId"], rowSession == sessionId,
                  case .string(let content)? = object["content"],
                  case .string(let runId)? = object["runId"],
                  case .object(let metadata)? = object["metadata"],
                  case .object(let binding)? = metadata["codexCompletion"],
                  case .string(let rowDelivery)? = binding["deliveryId"],
                  rowDelivery == deliveryId,
                  case .string(let rowRequestDigest)? = binding["requestDigest"],
                  requestDigest == nil || rowRequestDigest == requestDigest
            else { continue }
            let attachments = try decodeAttachments(metadata["attachments"])
            try validateBinding(metadata, sessionId: sessionId, runId: runId, content: content, attachments: attachments,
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
        let messages = try await SessionHistoryReader(dataRoot: dataRoot).checkedSavedMessages(forSessionId: sessionId)
        return messages.compactMap { message in
            guard message.role == "user", let fields = message.extras?.objectValue,
                  case .string(let run)? = fields["runId"] else { return nil }
            let metadata: [String: JSONValue] = if case .object(let value)? = fields["metadata"] { value } else { [:] }
            let awaiting = metadata["awaitingConsumption"] == .bool(true)
            return SavedTurnInput(runId: run, content: message.content, attribution: .recorded(in: metadata),
                                  awaitingConsumption: awaiting,
                                  attachments: awaiting ? Result { try savedAttachments(metadata["attachments"]) } : .success([]))
        }
    }

    public static func savedAttachments(_ value: JSONValue?) throws -> [MultimodalAttachment] {
        var attachments = try decodeAttachments(value)
        for index in attachments.indices {
            if attachments[index].utterance?.audioReference != nil { continue }
            guard let path = attachments[index].path else {
                throw ChatOrchestrationError.underlying("The resumed turn's attachment has no saved file; restore it before resuming.")
            }
            attachments[index].base64 = try Data(contentsOf: URL(fileURLWithPath: path)).base64EncodedString()
        }
        return attachments
    }

    static func decodeAttachments(_ value: JSONValue?) throws -> [MultimodalAttachment] {
        guard let value else { return [] }
        guard case .array(let rows) = value else { throw RecoveryError.corruptBinding }
        return try rows.map { row in
            guard case .object(let object) = row,
                  case .string(let id)? = object["id"],
                  case .string(let type)? = object["type"],
                  case .string(let mime)? = object["mime"],
                  case .string(let name)? = object["name"],
                  case .int(let byteSize)? = object["byteSize"],
                  byteSize >= 0, byteSize <= Int64(Int.max)
            else { throw RecoveryError.corruptBinding }
            let path: String?
            if case .string(let value)? = object["path"], !value.isEmpty { path = value }
            else { path = nil }
            return MultimodalAttachment(
                id: id,
                type: type,
                base64: "",
                mime: mime,
                name: name.isEmpty ? nil : name,
                byteSize: Int(byteSize),
                path: path,
                utterance: try object["utterance"].map { try JSONDecoder().decode(SpeechUtterance.self, from: $0.serializedData(pretty: false)) }
            )
        }
    }
}
