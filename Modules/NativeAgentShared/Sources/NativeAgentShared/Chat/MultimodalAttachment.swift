import Foundation
// Blueprint: | `MultimodalAttachment.swift` | Live attachment identity, media, speech, place in the reply and the shape it was measured to have as it was shown |

public struct MultimodalAttachment: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var type: String
    public var base64: String
    public var mime: String
    public var name: String?
    public var byteSize: Int
    public var path: String?
    public var utterance: SpeechUtterance?
    public var wordsBefore: Int?
    public var shape: ThingShape?
    public var made: MadeVersion?

    public init(
        id: String = UUID().uuidString,
        type: String,
        base64: String,
        mime: String,
        name: String? = nil,
        byteSize: Int = 0,
        path: String? = nil,
        utterance: SpeechUtterance? = nil,
        wordsBefore: Int? = nil,
        shape: ThingShape? = nil, made: MadeVersion? = nil
    ) {
        self.id = id
        self.type = type
        self.base64 = base64
        self.mime = mime
        self.name = name
        self.byteSize = byteSize
        self.path = path
        self.utterance = utterance
        self.wordsBefore = wordsBefore
        self.shape = shape
        self.made = made
    }
}
