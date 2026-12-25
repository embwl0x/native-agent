import Foundation
// Blueprint: | `KnownWord.swift` | `KnownWord`: one alert or finished piece the user now knows, as a phone and its Mac tell each other in a letter; a letter that names neither says nothing |

public struct KnownWord: Codable, Sendable, Equatable {
    public static let messageKind = "known"
    public static let piecePrefix = "news:piece:"
    public static let conversationKey = "conversation"

    public var event: String?
    public var at: Date

    public init(event: String?, at: Date) {
        self.event = event
        self.at = at
    }

    public static func letter(_ words: [KnownWord]) throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return String(decoding: try encoder.encode(words), as: UTF8.self)
    }

    public static func words(in message: BridgeMessage) -> [KnownWord]? {
        guard message.metadata?["kind"] == messageKind else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return try? decoder.decode([KnownWord].self, from: Data(message.text.utf8))
    }
}
