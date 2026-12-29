import Foundation
import NaturalLanguage

// Blueprint: | `TranscriptDocument+Spoken.swift` | A message as the words a voice says: the transcript's own pieces without their marks, a table read row by row, a bare link by its site, code left on the page, and a place in the phrases checked against the words already read |

extension TranscriptDocument {
    private static func spokenPiece(_ piece: TranscriptPiece) -> String? {
        let said: String
        switch piece.kind {
        case .reply(let runs, _), .heading(let runs), .quote(let runs): said = words(runs)
        case .listItem(let marker, _, let runs): said = (marker == "•" ? "" : marker + " ") + words(runs)
        case .attachment(.table(let table)):
            said = ([table.header] + table.rows).map { row in row.map { words(inline($0)) }.joined(separator: ", ") }.joined(separator: ".\n")
        default: return nil
        }
        let line = said.replacingOccurrences(of: "\u{2028}", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = line.last else { return nil }
        return last.isLetter || last.isNumber ? line + "." : line
    }

    private static func words(_ runs: [TranscriptRun]) -> String {
        runs.map { $0.text.contains("://") ? $0.link?.host() ?? $0.text : $0.text }.joined()
    }

    public static func spokenSentences(_ content: String, finished: Bool = true) -> [String] {
        let whole = replyPieces(TranscriptGrouping.readableText(finished ? content : closedCalls(content)), ink: .primary, edge: false)
        guard !finished, let growing = whole.last else { return whole.compactMap(spokenPiece).flatMap(sentences) }
        return whole.dropLast().compactMap(spokenPiece).flatMap(sentences) + growingSentences(growing)
    }

    static func spokenPhrases(in block: TranscriptBlock) -> [String] {
        guard block.role == "assistant", !block.source.isEmpty,
              let text = spokenPiece(TranscriptPiece(kind: block.kind, source: block.source)) else { return [] }
        return SpokenReading.normalized(sentences(text))
    }

    private static func growingSentences(_ piece: TranscriptPiece) -> [String] {
        switch piece.kind {
        case .reply, .quote, .listItem: break
        default: return []
        }
        let settled = settledSource(piece.source)
        guard let known = replyPieces(settled, ink: .primary, edge: false).first.flatMap(spokenPiece) else { return [] }
        return Array(sentences(known).dropLast())
    }

    private static func closedCalls(_ content: String) -> String {
        guard let open = content.range(of: "<tool_use", options: .backwards),
              !content[open.upperBound...].contains("</tool_use>") else { return content }
        return String(content[..<open.lowerBound])
    }

    private static func settledSource(_ source: String) -> String {
        var lines = source.split(separator: "\n", omittingEmptySubsequences: false)
        while let last = lines.last, last.contains("|") { lines.removeLast() }
        let text = lines.joined(separator: "\n")
        var open: [(mark: String, at: String.Index)] = []
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            let next = text.index(after: index)
            switch character {
            case "\\":
                index = next < text.endIndex ? text.index(after: next) : next
                continue
            case "`":
                let ticks = text[index...].prefix { $0 == "`" }
                guard let close = text[ticks.endIndex...].range(of: String(ticks)) else { return cut(text, open, at: index) }
                index = close.upperBound
                continue
            case "*", "_", "~":
                let run = text[index...].prefix { $0 == character }
                if character == "~", run.count == 1 { break }
                let mark = String(run)
                let before = index > text.startIndex ? text[text.index(before: index)] : " "
                let after = run.endIndex < text.endIndex ? text[run.endIndex] : " "
                let wordInside = character == "_" && (before.isLetter || before.isNumber) && (after.isLetter || after.isNumber)
                if let match = open.lastIndex(where: { $0.mark == mark }), !before.isWhitespace, !wordInside {
                    open.removeSubrange(match...)
                } else if run.endIndex == text.endIndex || (!after.isWhitespace && !wordInside) {
                    open.append((mark, index))
                }
                index = run.endIndex
                continue
            case "[":
                open.append(("[", index))
            case "]":
                if let match = open.lastIndex(where: { $0.mark == "[" }) {
                    guard next < text.endIndex else { return cut(text, open, at: open[match].at) }
                    if text[next] == "(" {
                        guard let close = text[next...].firstIndex(of: ")") else { return cut(text, open, at: open[match].at) }
                        open.removeSubrange(match...)
                        index = text.index(after: close)
                        continue
                    }
                    open.removeSubrange(match...)
                }
            case "<":
                if next == text.endIndex || text[next].isLetter || text[next] == "/", !text[next...].contains(">") {
                    return cut(text, open, at: index)
                }
            default: break
            }
            index = next
        }
        return cut(text, open, at: text.endIndex)
    }

    private static func cut(_ text: String, _ open: [(mark: String, at: String.Index)], at end: String.Index) -> String {
        String(text[..<min(end, open.first?.at ?? end)])
    }

    private static func sentences(_ text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var out: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let sentence = text[range].trimmingCharacters(in: .whitespacesAndNewlines)
            if !sentence.isEmpty { out.append(sentence) }
            return true
        }
        return out
    }
}

public struct SpokenBoundary: Codable, Equatable, Sendable {
    private let bytes: Int
    fileprivate let position: SpokenPosition

    public init(stream: String, kept: String) {
        bytes = stream.utf8.count
        position = SpokenPosition(through: kept)
    }

    fileprivate func split(_ text: String) -> (String, String)? {
        guard bytes > 0, bytes <= text.utf8.count,
              let end = String.Index(text.utf8.index(text.utf8.startIndex, offsetBy: bytes), within: text) else { return nil }
        return (String(text[..<end]), String(text[end...]))
    }
}

public struct SpokenReading: Sendable {
    private var boundary: SpokenBoundary?
    private var retained = ""
    public private(set) var phrases: [String] = []

    public init(_ content: String = "") {
        if !content.isEmpty { phrases = Self.words(content, finished: true) }
    }

    private static func words(_ text: String, finished: Bool) -> [String] {
        normalized(TranscriptDocument.spokenSentences(text, finished: finished))
    }

    fileprivate static func normalized(_ sentences: [String]) -> [String] {
        sentences.map {
            $0.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }.filter { $0.contains { $0.isLetter || $0.isNumber } }
    }

    mutating func take(_ content: String, kept: SpokenBoundary?, finished: Bool, after position: SpokenPosition?) -> Bool {
        let sentences: [String]
        if !finished, let mark = kept ?? boundary {
            guard let (prefix, rest) = mark.split(content) else { return true }
            let complete: [String]
            if mark == boundary, prefix == retained {
                complete = Array(phrases.prefix(mark.position.count))
            } else {
                complete = Self.words(prefix, finished: true)
                guard mark.position.count == complete.count, mark.position.matches(complete) else { return true }
            }
            sentences = complete + Self.words(rest, finished: false)
            guard complete.count >= (boundary?.position.count ?? 0) else { return true }
            if sentences.count >= (position?.count ?? 0) {
                boundary = mark
                retained = prefix
            }
        } else {
            sentences = Self.words(content, finished: finished)
        }
        if phrases.isEmpty, let position {
            if sentences.count < position.count { return !finished }
            guard position.matches(sentences) else { return !finished }
        }
        guard sentences.starts(with: phrases.prefix(sentences.count)) else { return false }
        guard sentences.count >= phrases.count else { return !finished }
        phrases = sentences
        return true
    }
}

public struct SpokenPosition: Codable, Hashable, Sendable {
    public let count: Int
    private let digest: String
    private let interrupted: String?

    public let total: Int?
    private let extent: Int?
    private let whole: String?
    private let beyond: [Int]?
    var completed: Set<Int> { Set(beyond ?? []) }

    init(_ phrases: ArraySlice<String>, interrupted: String? = nil, source: [String]? = nil, growing: Bool = false, beyond: Set<Int> = []) {
        total = growing ? nil : source?.count
        extent = growing ? source?.count : nil
        whole = source.map { SHA256Hex.of(utf8: $0.joined(separator: "\n")) }
        self.beyond = beyond.isEmpty ? nil : beyond.sorted()
        count = phrases.count
        self.interrupted = interrupted.map { SHA256Hex.of(utf8: $0) }
        digest = SHA256Hex.of(utf8: phrases.joined(separator: "\n"))
    }

    public init(through text: String) {
        self.init(SpokenReading(text).phrases[...])
    }

    public func matches(_ phrases: [String]) -> Bool {
        guard count >= 0, count <= phrases.count else { return false }
        let prefix = Self(phrases.prefix(count), interrupted: interrupted == nil ? nil : phrases.dropFirst(count).first)
        guard digest == prefix.digest, interrupted == prefix.interrupted else { return false }
        if let size = total ?? extent, let whole {
            return size >= count && size <= phrases.count && (total == nil || total == phrases.count)
                && whole == SHA256Hex.of(utf8: phrases.prefix(size).joined(separator: "\n"))
                && (beyond ?? []).allSatisfy { $0 > count && $0 < size }
        }
        return whole == nil && total == nil && extent == nil && beyond == nil
    }
}
