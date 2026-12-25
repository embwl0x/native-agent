import Foundation
import NativeAgentCore
import Synchronization
// Blueprint: | `ConversationWire.swift` | One turn's provider attempts and encoded pictures, shared by the rounds of a resident turn or standing helper |

package final class ConversationWire: Sendable, LLMCallPart {
    package static let unset: ConversationWire? = nil
    let attempt: Mutex<(started: Bool, wire: WireBody.Receipt?)>

    enum Format: Hashable { case anthropic, responses }

    private struct Picture: Hashable {
        let media: String
        let base64: String
    }

    private let images = Mutex<[Picture: [Format: Data]]>([:])

    package init(resuming: Bool = false) {
        attempt = Mutex((started: resuming, wire: nil))
    }

    func image(_ format: Format, media: String, base64: String, encode: () throws -> Data) throws -> Data {
        let key = Picture(media: media, base64: base64)
        return try images.withLock { held in
            if let bytes = held[key]?[format] { return bytes }
            let bytes = try encode()
            held[key, default: [:]][format] = bytes
            return bytes
        }
    }

    package func keepPictures(in messages: [LLMMessage]) {
        var carried = Set<Picture>()
        for message in messages {
            for case .image(let media, let base64, _, _) in message.content {
                carried.insert(Picture(media: media, base64: base64))
            }
        }
        images.withLock { held in held = held.filter { carried.contains($0.key) } }
    }
}
