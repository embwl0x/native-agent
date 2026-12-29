// Blueprint: | `ChatMessageRecord.swift` | Persisted transcript row, metadata, card references and, for the phone, the last drawings of the views shown on it |

public struct ChatMessageRecord: Identifiable, Codable, Hashable, Sendable {
    public enum TextExtent: String, Codable, Sendable {
        case complete
        case excerpt = "historyExcerpt"

        public var suffix: String { self == .complete ? "" : "\n\nThe rest is in the file with this message." }
    }

    public static let wholeName = "The whole message.txt"

    public var id: String
    public var sessionId: String? = nil
    public var role: String
    public var content: String
    public var retryQuestion: String?
    public var textExtent: TextExtent? = .complete
    public var createdAt: String
    public var runId: String? = nil
    public var source: String? = nil
    public var metadata: ChatMessageMetadata? = nil
    public var interactionJSON: String? = nil
    public var interactionDescriptorJSON: String? = nil
    public var interactionSessionID: String? = nil
    public var cardFaceJSON: String? = nil
    public var viewFacesJSON: String? = nil
    public var face: TranscriptRowFace? = nil
    public init(id: String, sessionId: String?, role: String, content: String, createdAt: String,
                runId: String?, source: String?, metadata: ChatMessageMetadata?) {
        self.id = id; self.sessionId = sessionId; self.role = role; self.content = content
        self.createdAt = createdAt; self.runId = runId; self.source = source; self.metadata = metadata
    }

    public mutating func omitAttachmentPreviews() {
        viewFacesJSON = nil
        guard let attachments = metadata?.attachments else { return }
        metadata?.attachments = attachments.map { value in
            var copy = value; copy.preview = nil; return copy
        }
    }
}
