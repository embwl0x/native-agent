import Foundation
// Blueprint: | `FaceAttachment.swift` | Attachment identity, local preview, bytes or granted resource, and the transcript type its kind is saved as |

public struct FaceAttachment: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var mimeType: String
    public var byteCount: Int
    public var resource: ResourceGrant?
    public var bytes: Data?
    public var local: LocalPreview?
    public var utterance: SpeechUtterance?
    public init(id: String, name: String, mimeType: String, byteCount: Int, resource: ResourceGrant?, bytes: Data?,
                utterance: SpeechUtterance? = nil) {
        self.id = id
        self.name = name
        self.mimeType = mimeType
        self.byteCount = byteCount
        self.resource = resource
        self.bytes = bytes
        self.utterance = utterance
    }

    public struct LocalPreview: Codable, Equatable, Sendable {
        public let png: Data?
        public let items: Int?
        public init(png: Data?, items: Int?) { self.png = png; self.items = items }
    }

    public var transcriptType: String {
        if mimeType.hasPrefix("image/") { return "image" }
        if mimeType.hasPrefix("audio/") { return "audio" }
        return "file"
    }
}
