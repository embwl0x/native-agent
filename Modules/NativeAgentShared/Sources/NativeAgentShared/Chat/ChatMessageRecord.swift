import Foundation
// Blueprint: | `ChatMessageRecord.swift` | Persisted transcript row, metadata and card references |

public struct ChatMessageRecord: Identifiable, Codable, Hashable, Sendable {
    public enum TextExtent: String, Codable, Sendable {
        case complete, snapshotExcerpt, historyExcerpt

        public var isExcerpt: Bool { self != .complete }

        public var suffix: String {
            switch self {
            case .complete: ""
            case .snapshotExcerpt: "\n[truncated for iPhone snapshot]"
            case .historyExcerpt: "\n\nThe rest is on the Mac."
            }
        }

        public func excerptText(_ text: String) -> String {
            text.hasSuffix(suffix) ? String(text.dropLast(suffix.count)) : text
        }
    }

    public var id: String = UUID().uuidString
    public var sessionId: String? = nil
    public var role: String
    public var content: String
    public var textExtent: TextExtent? = .complete
    public var createdAt: String = NativeTimestampFormat.plainZulu(Date())
    public var runId: String? = nil
    public var source: String? = nil
    public var metadata: ChatMessageMetadata? = nil
    public var interactionJSON: String? = nil
    public var interactionDescriptorJSON: String? = nil
    public var interactionSessionID: String? = nil
    public var cardFaceJSON: String? = nil
    public var toolEvents: [ToolEvent]? = nil
    public var face: TranscriptRowFace? = nil
    public init(id: String, sessionId: String?, role: String, content: String, createdAt: String,
                runId: String?, source: String?, metadata: ChatMessageMetadata?) {
        self.id = id; self.sessionId = sessionId; self.role = role; self.content = content
        self.createdAt = createdAt; self.runId = runId; self.source = source; self.metadata = metadata
    }
    private enum CodingKeys: String, CodingKey {
        case id, sessionId, role, content, textExtent, createdAt, runId, source, metadata
        case interactionJSON, interactionDescriptorJSON, interactionSessionID, cardFaceJSON, toolEvents, face
    }

    public func resolvedTextExtent(legacyExcerpt: TextExtent) -> TextExtent {
        if let textExtent { return textExtent }
        return content.hasSuffix(legacyExcerpt.suffix) ? legacyExcerpt : .complete
    }

    public mutating func setExcerpt(_ text: String, extent: TextExtent) {
        content = text + extent.suffix
        textExtent = extent
    }

    public mutating func omitAttachmentPreviews() {
        guard let attachments = metadata?.attachments else { return }
        metadata?.attachments = attachments.map { value in
            var copy = value; copy.preview = nil; return copy
        }
    }
}
