import Foundation
import MindCore
import NativeAgentCore
// Blueprint: | `HistoryPassages.swift` | `HistoryPassages`: the one measure of what was said. Texts are cut into short passages and counted once under their words, so a question ranks every passage it may ask without walking a text. A word says less the more passages hold it, and the last exchange, asked with a message, says together no more than a short message does. A word asked for in part answers by the share of the found word it covers. New texts join as their own run and small runs fold together, and what stood before a change is cut from the run it is in, never counted again |

struct HistoryPassages: Sendable {
    typealias Asked = (passages: HistoryPassages, rows: [Bool])
    typealias Found = (source: Int, row: Int, passage: Int, score: Double)

    struct Words: Sendable {
        let lengths: [Int32]
        let terms: [String: [(passage: Int32, count: Int32)]]
        let cutsAWord: Bool

        var count: Int { lengths.reduce(0) { $0 + Int($1) } }

        init(_ text: String) {
            var lengths: [Int32] = [], terms: [String: [(passage: Int32, count: Int32)]] = [:]
            let ranges = HistoryPassages.ranges(in: text)
            for (passage, range) in ranges.enumerated() {
                let tokens = HistoryPassages.terms(String(text[range]))
                lengths.append(Int32(tokens.count))
                let counts = tokens.reduce(into: [String: Int32]()) { $0[$1, default: 0] += 1 }
                for (term, count) in counts { terms[term, default: []].append((Int32(passage), count)) }
            }
            (self.lengths, self.terms) = (lengths, terms)
            cutsAWord = ranges.dropLast().contains { [text[text.index(before: $0.upperBound)], text[$0.upperBound]].allSatisfy { $0.isLetter || $0.isNumber } }
        }
    }

    private struct Run: Sendable {
        var end: Int
        var documents: [(row: Int32, passage: Int32, length: Int32)] = []
        var postings: [String: [(document: Int32, count: Int32)]] = [:]
        var cut: [Int32] = []

        mutating func admit(_ words: Words) {
            let row = Int32(end), first = Int32(documents.count)
            end += 1
            if words.cutsAWord { cut.append(row) }
            for (passage, length) in words.lengths.enumerated() { documents.append((row, Int32(passage), length)) }
            for (term, counts) in words.terms {
                postings[term, default: []].append(contentsOf: counts.map { (document: first + $0.passage, count: $0.count) })
            }
        }

        func front(_ count: Int) -> Run {
            var front = self
            let kept = documents.firstIndex { $0.row >= count } ?? documents.count
            front.end = count
            front.documents.removeSubrange(kept...)
            front.cut.removeAll { $0 >= count }
            for (term, entries) in postings {
                guard let last = entries.last, last.document >= kept else { continue }
                front.postings[term] = entries.lastIndex { $0.document < kept }.map { Array(entries[...$0]) }
            }
            return front
        }

        mutating func join(_ next: Run) {
            let base = Int32(documents.count)
            end = next.end
            documents += next.documents
            cut += next.cut
            for (term, entries) in next.postings {
                postings[term, default: []].append(contentsOf: entries.map { (document: $0.document + base, count: $0.count) })
            }
        }
    }

    static let rule: String = {
        let sample = Words(String(repeating: "Boxes, classes and Straße: CAFÉS don't ﬁt 東京 at 3pm, naïve buses pass on. ", count: 12))
        let words = sample.terms.sorted { $0.key < $1.key }.map { word, counts in word + counts.map { ":\($0.passage).\($0.count)" }.joined() }
        return (sample.lengths.map { String($0) } + words).joined(separator: " ")
    }()

    private var runs: [Run] = []

    init() {}

    init(_ said: SaidLines, _ postings: [String: [HistoryPosting]]) {
        var run = Run(end: said.lines.count), first: [Int32] = []
        for (row, line) in said.lines.enumerated() {
            first.append(Int32(run.documents.count))
            if line.cutsAWord { run.cut.append(Int32(row)) }
            for (passage, length) in line.lengths.enumerated() { run.documents.append((Int32(row), Int32(passage), length)) }
        }
        for (word, postings) in postings {
            run.postings[word] = postings.compactMap { posting in
                said.place(of: posting.line).map { (document: first[$0] + Int32(posting.passage), count: Int32(posting.count)) }
            }
        }
        runs = [run]
    }

    var rows: Int { runs.last?.end ?? 0 }

    var heldBytes: Int {
        runs.reduce(0) { total, run in
            total + run.documents.count * 12 + run.postings.reduce(0) { $0 + 64 + $1.key.heldBytes + $1.value.capacity * 8 }
        }
    }

    func front(_ count: Int) -> HistoryPassages {
        var front = self
        while let last = front.runs.popLast() {
            let start = front.rows
            if start >= count, count < last.end { continue }
            front.runs.append(last.end > count ? last.front(count) : last)
            break
        }
        return front
    }

    mutating func admit(_ words: [Words]) {
        guard !words.isEmpty else { return }
        runs.append(words.reduce(into: Run(end: rows)) { $0.admit($1) })
        while runs.count > 1, runs[runs.count - 2].documents.count <= 2 * runs[runs.count - 1].documents.count {
            let last = runs.removeLast()
            runs[runs.count - 1].join(last)
        }
    }

    static func best(for terms: [String], after exchange: [String] = [], in asked: [Asked], parts: Bool) -> [Found] {
        let runs = asked.enumerated().flatMap { source, asked in asked.passages.runs.map { (source: source, run: $0, rows: asked.rows) } }
        var count = 0, length = 0
        for (_, run, rows) in runs {
            for document in run.documents where document.length > 0 && rows[Int(document.row)] {
                count += 1
                length += Int(document.length)
            }
        }
        guard count > 0 else { return [] }
        let measure = MemoryRecallScoring.BM25(documents: count, length: length)
        let every = terms + exchange
        let answering: [[String: Double]] = parts ? words(holding: every, in: runs.map(\.run)) : every.map { [$0: 1] }
        let hits = answering.map { words -> [(share: Double, hits: [[(document: Int32, count: Int32)]])] in
            words.map { word, share in
                (share: share, hits: runs.map { _, run, rows in
                    (run.postings[word] ?? []).filter { rows[Int(run.documents[Int($0.document)].row)] }
                })
            }
        }
        let rarities = hits.map { found in measure.rarity(hits: found.reduce(0) { $0 + $1.hits.reduce(0) { $0 + $1.count } }) }
        let short = ContextSelectionConfiguration.shortMessageWeight * measure.rarity(hits: 0)
        let beside = short / max(short, rarities.dropFirst(terms.count).reduce(0, +))
        var scores = runs.map { [Double](repeating: 0, count: $0.run.documents.count) }
        var evidence = runs.map { [Double](repeating: 0, count: $0.run.documents.count) }
        var touched: [(Int, Int)] = []
        for (asked, found) in hits.enumerated() {
            let rarity = asked < terms.count ? rarities[asked] : rarities[asked] * beside
            for (share, hits) in found {
                for (at, entries) in hits.enumerated() {
                    for entry in entries {
                        let document = Int(entry.document), length = Int(runs[at].run.documents[document].length)
                        let score = share * measure.score(frequency: Int(entry.count), length: length, rarity: rarity)
                        if evidence[at][document] == 0 { touched.append((at, document)) }
                        evidence[at][document] = max(evidence[at][document], score)
                    }
                }
            }
            for (at, document) in touched {
                scores[at][document] += evidence[at][document]
                evidence[at][document] = 0
            }
            touched.removeAll(keepingCapacity: true)
        }
        var best: [Found] = []
        for ((source, run, _), scores) in zip(runs, scores) {
            for (document, score) in zip(run.documents, scores) where score > 0 {
                let found: Found = (source, Int(document.row), Int(document.passage), score)
                if best.last?.source != source || best.last?.row != found.row { best.append(found) }
                else if score > best[best.count - 1].score { best[best.count - 1] = found }
            }
        }
        return best
    }

    func rows(holding pieces: [String: Double], atLeast needed: Double, among rows: [Bool]) -> [Bool] {
        guard needed > 0 else { return rows }
        var held = [Double](repeating: 0, count: rows.count)
        var counted = [Int](repeating: -1, count: rows.count)
        let matches = Self.words(holding: Array(pieces.keys), in: runs)
        for (index, weight) in pieces.values.enumerated() {
            for run in runs {
                for word in matches[index].keys {
                    for entry in run.postings[word] ?? [] {
                        let row = Int(run.documents[Int(entry.document)].row)
                        guard counted[row] != index else { continue }
                        counted[row] = index
                        held[row] += weight
                    }
                }
            }
        }
        for row in runs.flatMap(\.cut) { held[Int(row)] = needed }
        return rows.indices.map { rows[$0] && held[$0] > needed - 0.001 }
    }

    static func passage(of text: String, for terms: [String], parts: Bool) -> Range<String.Index>? {
        var one = HistoryPassages()
        one.admit([Words(text)])
        return best(for: terms, in: [(one, [true])], parts: parts).first.flatMap { range(of: $0.passage, in: text) }
    }

    static func range(of passage: Int, in text: String) -> Range<String.Index>? {
        let cut = Self.ranges(in: text)
        return cut.indices.contains(passage) ? cut[passage] : nil
    }

    static func excerpt(_ range: Range<String.Index>, of text: String) -> String {
        (range.lowerBound == text.startIndex ? "" : "…") + text[range].trimmingCharacters(in: .whitespacesAndNewlines)
            + (range.upperBound == text.endIndex ? "" : "…")
    }

    static func terms(_ text: String) -> [String] {
        MemoryRecallScoring.lexicalTokens(text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX")))
    }

    static func piece(of term: String) -> String? {
        guard term.utf8.allSatisfy({ $0 < 0x80 }) else { return term.first.map(String.init) }
        let single = term.hasSuffix("s") ? term.dropLast() : term[...]
        let bare = single.hasSuffix("e") ? single.dropLast() : single
        return isWholeOnly(String(bare)) ? nil : String(bare)
    }

    static func isWholeOnly(_ part: String) -> Bool { part.utf8.count < 2 }

    private static func words(holding parts: [String], in runs: [Run]) -> [[String: Double]] {
        let parts = parts.map { Array($0.utf8) }
        var found = parts.map { _ in [String: Double]() }
        for run in runs {
            for word in run.postings.keys {
                let bytes = Array(word.utf8)
                for (at, part) in parts.enumerated() where part == bytes || part.count > 1 && part.count <= bytes.count {
                    guard (0...(bytes.count - part.count)).contains(where: { bytes[$0...].starts(with: part) }) else { continue }
                    found[at][word] = Double(part.count) / Double(bytes.count)
                }
            }
        }
        return found
    }

    private static func ranges(in text: String, limit: Int = ContextBudgetPolicy.packetAtomExpandThresholdChars) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = [], start = text.startIndex
        while start < text.endIndex {
            guard let reach = text.index(start, offsetBy: limit, limitedBy: text.endIndex), reach < text.endIndex else {
                ranges.append(start..<text.endIndex)
                break
            }
            let half = text.index(start, offsetBy: limit / 2)
            let end = text[half..<reach].lastIndex(where: \.isWhitespace).map { text.index(after: $0) } ?? reach
            ranges.append(start..<end)
            start = end
        }
        return ranges
    }
}
