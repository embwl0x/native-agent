import Foundation
// Blueprint: | `HeardTo.swift` | `HeardTo`: where an answer spoken aloud was cut short, by the answer it was and the last phrase heard whole, and whether the user cut in or the voice was stopped: kept on the next message they send in that conversation, told to the agent in one line there and drawn in the answer where it happened. A sender that knows none sends none |

public struct HeardTo: Codable, Hashable, Sendable {
    public static let key = "heardTo"
    private static let limit = 480

    public let answer: String
    public let words: String
    public let cutIn: Bool

    public init(answer: String, heard phrase: String, cutIn: Bool) {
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
        return HeardTo(answer: sent.answer, heard: sent.words, cutIn: sent.cutIn)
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

    static func ends(_ groups: [TranscriptGroup<some TranscriptRow>]) -> [HeardTo] {
        groups.flatMap { group in group.messages.compactMap { $0.role == "user" ? $0.metadata?.heardTo : nil } }
    }

    func isOf(_ row: some TranscriptRow) -> Bool { row.role == "assistant" && (row.id == answer || row.runId == answer) }

    static func marked(_ blocks: [TranscriptBlock], with ends: [HeardTo]) -> [TranscriptBlock] {
        var blocks = blocks
        for (number, end) in ends.enumerated() {
            guard let place = end.place(in: blocks) else { continue }
            let messageID = blocks[place.beside].messageID
            blocks.insert(TranscriptBlock(id: TranscriptBlockID.heard(messageID, number), messageID: messageID, role: "assistant",
                                          kind: .reply(runs: [TranscriptRun(text: end.caption)], ink: .quiet), source: "", lead: .paragraph, foldGroup: nil),
                          at: place.at)
        }
        return blocks
    }

    private func place(in blocks: [TranscriptBlock]) -> (at: Int, beside: Int)? {
        if words.isEmpty { return blocks.firstIndex { $0.role == "assistant" }.map { ($0, $0) } }
        return blocks.firstIndex { block in
            block.role == "assistant"
                && TranscriptFindText(block).map { OpenWords.says(words, $0.pieces.map(\.text).joined(separator: " ")) } == true
        }.map { ($0 + 1, $0) }
    }
}
