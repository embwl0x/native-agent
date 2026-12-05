import Foundation
// Blueprint: | `PersistedAttachment.swift` | Saved attachment reference and preview |

public struct PersistedAttachment: Codable, Hashable, Sendable {
    public var id: String
    public var type: String
    public var mime: String?
    public var name: String?
    public var byteSize: Int64?
    public var path: String?
    public var utterance: SpeechUtterance?
    public var preview: TranscriptAttachmentPreview?

    public init(id: String, type: String, mime: String, name: String?, byteSize: Int64, path: String? = nil) {
        self.id = id; self.type = type; self.mime = mime; self.name = name; self.byteSize = byteSize; self.path = path
    }
    private enum CodingKeys: String, CodingKey {
        case id, type, mime, name, byteSize, path, utterance, preview
    }
    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(String.self, forKey: .id)
        type = try fields.decode(String.self, forKey: .type)
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !type.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "Attachment identity and type must be nonempty."))
        }
        mime = try fields.decodeIfPresent(String.self, forKey: .mime)
        name = try fields.decodeIfPresent(String.self, forKey: .name)
        byteSize = try fields.decodeIfPresent(Int64.self, forKey: .byteSize)
        if let byteSize, byteSize < 0 {
            throw DecodingError.dataCorruptedError(forKey: .byteSize, in: fields,
                debugDescription: "Attachment byteSize must be a nonnegative integer.")
        }
        path = try fields.decodeIfPresent(String.self, forKey: .path)
        utterance = try fields.decodeIfPresent(SpeechUtterance.self, forKey: .utterance)
        preview = try fields.decodeIfPresent(TranscriptAttachmentPreview.self, forKey: .preview)
    }
}
