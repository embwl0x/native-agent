import Foundation
import NativeAgentShared
// Blueprint: | `BotArtifact.swift` | What a helper's reply shows, as its run keeps it: the attachment itself, with its identity, its place in the words, its speech and its shape, there and back |

public struct BotArtifact: Codable, Equatable, Sendable {
    public let name: String
    public let path: String
    public var type: String? = nil
    public var mime: String? = nil
    public var base64: String? = nil
    public var byteSize: Int? = nil
    public var id: String? = nil
    public var wordsBefore: Int? = nil
    public var utterance: SpeechUtterance? = nil
    public var shape: ThingShape? = nil

    public init(_ shown: MultimodalAttachment) {
        name = shown.name ?? "Artifact"
        path = shown.path ?? ""
        (type, mime, byteSize) = (shown.type, shown.mime, shown.byteSize)
        (id, wordsBefore, utterance, shape) = (shown.id, shown.wordsBefore, shown.utterance, shown.shape)
    }

    public var attachment: MultimodalAttachment {
        MultimodalAttachment(id: id ?? UUID().uuidString, type: type ?? "file", base64: base64 ?? "", mime: mime ?? "application/octet-stream",
                             name: name, byteSize: byteSize ?? 0, path: path, utterance: utterance, wordsBefore: wordsBefore, shape: shape)
    }
}
