import Foundation
// Blueprint: | `HeardTo.swift` | `HeardTo`: where an answer spoken aloud was cut short, by answer and checked phrase occurrence, and whether the user cut in or the voice was stopped: kept on the next message they send in that conversation, told to the agent in one line there and drawn in the answer where it happened. A sender that knows none sends none |

public struct HeardTo: Codable, Hashable, Sendable {
    public static let key = "heardTo"
    private static let limit = 480

    public let answer: String
    public let words: String
    public let cutIn: Bool

    public let position: SpokenPosition?
    public let question: String?
    private let ordinal: Int?

    public init(answer: String, heard phrase: String, cutIn: Bool, position: SpokenPosition? = nil,
                ordinal: Int? = nil, question: String? = nil) {
        self.position = position
        self.ordinal = ordinal
        self.question = question
        self.answer = answer
        self.cutIn = cutIn
        var words = Substring(phrase.split(whereSeparator: \.isWhitespace).joined(separator: " "))
        while words.utf8.count > Self.limit {
            guard let space = words.firstIndex(of: " ") else { words = words.suffix(Self.limit / 4); break }
            words = words[words.index(after: space)...]
        }
        self.words = String(words)
    }

    public static func sent(in metadata: [String: String]) -> HeardTo? {
        guard let sent = metadata[key].flatMap({ try? JSONDecoder().decode(HeardTo.self, from: Data($0.utf8)) }), !sent.answer.isEmpty else { return nil }
        return sent.replacingWords(sent.words)
    }

    public func replacingWords(_ words: String) -> Self {
        Self(answer: answer, heard: words, cutIn: cutIn, position: position, ordinal: ordinal, question: question)
    }

    public func at(_ position: SpokenPosition?) -> Self {
        Self(answer: answer, heard: words, cutIn: cutIn, position: position, ordinal: ordinal, question: question)
    }

    public func asking(_ id: String) -> Self {
        Self(answer: answer, heard: words, cutIn: cutIn, position: position, ordinal: ordinal, question: id)
    }

    public struct Return: Codable, Hashable, Sendable {
        public let question: String
        public let answer: String
        private let digest: String

        public init(question: String, answer: String, reply: String) {
            self.question = question
            self.answer = answer
            digest = SHA256Hex.of(utf8: reply)
        }

        public func matches(_ reply: String) -> Bool { SHA256Hex.of(utf8: reply) == digest }
    }

    public func send(in metadata: inout [String: String]) throws {
        metadata[Self.key] = String(decoding: try JSONEncoder().encode(self), as: UTF8.self)
    }

    public var told: String {
        let what = cutIn ? "The user cut in on my spoken answer" : "My voice was stopped"
        return words.isEmpty ? "[\(what) before a full phrase.]" : "[\(what) after \u{201C}\(words)\u{201D}.]"
    }

    private var caption: String {
        if words.isEmpty { return cutIn ? "You cut in as I started" : "My voice stopped as I started" }
        return cutIn ? "You cut in here" : "My voice stopped here"
    }

    static func ends(_ groups: [TranscriptGroup<some TranscriptRow>]) -> [Int: [HeardTo]] {
        let ends: [HeardTo] = groups.lazy.flatMap(\.messages).compactMap { $0.role == "user" ? $0.metadata?.heardTo : nil }
        guard !ends.isEmpty else { return [:] }
        var hosts: [String: [Int]] = [:], matches: [Int: [HeardTo]] = [:]
        for end in ends { hosts[end.answer] = [] }
        for (index, group) in groups.enumerated() where !group.isToolGroup {
            for row in group.messages where row.role == "assistant" {
                if hosts[row.id]?.last != index { hosts[row.id]?.append(index) }
                if let run = row.runId, run != row.id, hosts[run]?.last != index { hosts[run]?.append(index) }
            }
        }
        for end in ends {
            for index in hosts[end.answer] ?? [] { matches[index, default: []].append(end) }
        }
        return matches
    }

    static func marked(_ blocks: [TranscriptBlock], with ends: [HeardTo]) -> [TranscriptBlock] {
        guard !ends.isEmpty else { return blocks }
        let phrases = blocks.indices.flatMap { index in TranscriptDocument.spokenPhrases(in: blocks[index]).map { (index, $0) } }
        var result = blocks
        var seen = Set<Int>()
        for (number, end) in ends.enumerated().reversed() {
            guard let place = end.place(in: blocks, phrases: phrases), seen.insert(place.at).inserted else { continue }
            let messageID = blocks[place.beside].messageID
            result.insert(TranscriptBlock(id: TranscriptBlockID.heard(messageID, number), messageID: messageID, role: "assistant",
                                          kind: .reply(runs: [TranscriptRun(text: end.caption)], ink: .quiet), source: "", lead: .paragraph, foldGroup: nil),
                          at: place.at + seen.filter { $0 < place.at }.count)
        }
        return result
    }

    private func place(in blocks: [TranscriptBlock], phrases: [(Int, String)]) -> (at: Int, beside: Int)? {
        if let position {
            guard position.matches(phrases.map { $0.1 }) else { return nil }
            guard !words.isEmpty else { return phrases.first.map { ($0.0, $0.0) } }
            let heard = ordinal ?? position.count - 1
            guard phrases.indices.contains(heard), heard < position.count || position.completed.contains(heard) else { return nil }
            let index = phrases[heard].0
            return (index + 1, index)
        }
        if words.isEmpty { return blocks.firstIndex { $0.role == "assistant" }.map { ($0, $0) } }
        return blocks.firstIndex { block in
            block.role == "assistant"
                && TranscriptFindText(block).map { OpenWords.says(words, $0.pieces.map(\.text).joined(separator: " ")) } == true
        }.map { ($0 + 1, $0) }
    }
}
