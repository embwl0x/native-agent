import Foundation
// Blueprint: | `PersistedAttachment.swift` | A saved attachment, the one coder of its row, there and back: its reference and preview, and where a thing the agent showed stands in the reply, its shape and its chosen Make version |

public struct PersistedAttachment: Codable, Hashable, Sendable {
    public var id: String
    public var type: String
    public var mime: String?
    public var name: String?
    public var byteSize: Int64?
    public var path: String?
    public var utterance: SpeechUtterance?
    public var preview: TranscriptAttachmentPreview?
    public var wordsBefore: Int?
    public var shape: ThingShape?
    public var made: MadeVersion?

    public init(id: String, type: String, mime: String, name: String?, byteSize: Int64, path: String? = nil,
                utterance: SpeechUtterance? = nil, wordsBefore: Int? = nil, shape: ThingShape? = nil, made: MadeVersion? = nil) {
        self.id = id; self.type = type; self.mime = mime; self.name = name; self.byteSize = byteSize; self.path = path
        self.utterance = utterance; self.wordsBefore = wordsBefore; self.shape = shape
        self.made = made
    }

    public init(_ shown: MultimodalAttachment) {
        self.init(id: shown.id, type: shown.type, mime: shown.mime, name: shown.name, byteSize: Int64(shown.byteSize), path: shown.path,
                  utterance: shown.utterance, wordsBefore: shown.wordsBefore, shape: shown.shape, made: shown.made)
    }

    public var shown: MultimodalAttachment? {
        guard let mime, let size = byteSize.flatMap({ Int(exactly: $0) }) else { return nil }
        return MultimodalAttachment(id: id, type: type, base64: "", mime: mime, name: name.flatMap { $0.isEmpty ? nil : $0 }, byteSize: size,
                                    path: path.flatMap { $0.isEmpty ? nil : $0 }, utterance: utterance, wordsBefore: wordsBefore, shape: shape, made: made)
    }

    private enum CodingKeys: String, CodingKey {
        case id, type, mime, name, byteSize, path, utterance, preview, wordsBefore, shape, made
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
        wordsBefore = try fields.decodeIfPresent(Int.self, forKey: .wordsBefore)
        shape = try fields.decodeIfPresent(ThingShape.self, forKey: .shape)
        made = try fields.decodeIfPresent(MadeVersion.self, forKey: .made)
    }
}
