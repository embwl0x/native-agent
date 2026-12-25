// Blueprint: | `ContextQueryReadings.swift` | `ContextQueryReadings`: what was asked, as vectors: the message's passages and the user's own words, equal among themselves, and apart from them the readings with the names written in |

public struct ContextQueryReadings: Codable, Equatable, Sendable {
    public let message: [[Float]]
    public let messageNamed: [[Float]]
    public let ownWords: [[Float]]
    public let ownWordsNamed: [[Float]]

    public init(message: [[Float]], messageNamed: [[Float]] = [], ownWords: [[Float]] = [], ownWordsNamed: [[Float]] = []) {
        self.message = message
        self.messageNamed = messageNamed
        self.ownWords = ownWords
        self.ownWordsNamed = ownWordsNamed
    }

    public var plain: [[Float]] { message + ownWords }

    var sources: [(kind: ContextMemoryRecallScore.Reading, values: [Float])] {
        let kinds: [(kind: ContextMemoryRecallScore.Reading, vectors: [[Float]])] = [
            (.message, message), (.messageNamed, messageNamed), (.ownWords, ownWords), (.ownWordsNamed, ownWordsNamed),
        ]
        return kinds.flatMap { row in row.vectors.map { (kind: row.kind, values: $0) } }
    }

    public var areUsable: Bool {
        guard let width = plain.first?.count, width > 0 else { return false }
        return sources.allSatisfy { $0.values.count == width && $0.values.allSatisfy(\.isFinite) }
    }
}
