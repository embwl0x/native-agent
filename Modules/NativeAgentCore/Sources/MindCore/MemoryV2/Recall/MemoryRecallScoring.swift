import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MemoryRecallScoring.swift` | `MemoryRecallScoring`: the words of a memory and how much each says, which is less the more often the memories and the words they were drawn from hold it; lexical weight, decay and explicit kinds |


public let memoryNearVerbatimSimilarity: Double = 0.96

public let memoryDecayHalfLifeDays: [String: Double] = [
    "volatile": 60, "project": 60, "operational": 60,
    "decision": 180, "note": 180, "incident": 180,
    "moment": 60,
]

public enum MemoryRecallScoring {
    public static func lexicalBoostWeight(denseSimilarities: [Double]) -> Double {
        guard denseSimilarities.count >= 2 else { return 0 }
        let count = Double(denseSimilarities.count)
        let mean = denseSimilarities.reduce(0, +) / count
        let variance = denseSimilarities.reduce(0.0) { $0 + ($1 - mean) * ($1 - mean) } / count
        return variance.squareRoot()
    }

    public static func parseTimestamp(_ s: String) -> Date? {
        NativeTimestampFormat.parseISO8601FractionalFirst(s)
    }

    public static func hasStarted(validFrom: String?, at now: Date) -> Bool {
        guard let validFrom else { return true }
        return parseTimestamp(validFrom).map { $0 <= now } == true
    }

    public static func decayFactor(kind: String?, updatedAt: String, now: Date = Date()) -> Double {
        guard let kind, let halfLifeDays = memoryDecayHalfLifeDays[kind] else { return 1.0 }
        guard let updated = parseTimestamp(updatedAt) else { return 1.0 }
        let ageDays = max(0, now.timeIntervalSince(updated)) / 86_400
        return pow(0.5, ageDays / halfLifeDays)
    }

    public static func recallRecencyFactor(kind: String?, updatedAt: String, now: Date = Date()) -> Double {
        0.9 + 0.1 * decayFactor(kind: kind, updatedAt: updatedAt, now: now)
    }

    public static func kind(of metadata: JSONValue?) -> String? {
        metadata?.objectValue?["kind"]?.nonemptyString
    }

    static func isExplicitCorrection(_ metadata: JSONValue?) -> Bool {
        kind(of: metadata) == "correction"
    }

    public static func isCorrection(_ record: MemoryRecord, tags: [String]) -> Bool {
        if record.memoryKind?.lowercased() == "correction" || tags.contains("correction") { return true }
        let metadata: [String: JSONValue]
        if case .object(let object)? = record.extras { metadata = object } else { metadata = [:] }
        return metadata["correction"] == .bool(true)
    }

    public static func lexicalTokens(_ text: String) -> [String] {
        RecallLexicalNormalization.words(text.lowercased()).map(RecallLexicalNormalization.term)
    }

    static func memoryTokens(_ text: String) -> [String] {
        RecallLexicalNormalization.memoryWords(text)
    }

    public static func heard(in evidence: JSONValue?) -> String? {
        guard let words = evidence?.objectValue?["words"]?.nonemptyString,
              !ContextSecretContentPolicy.containsSecretLikeContent(words) else { return nil }
        return words
    }

    package static func rarity(hits: Int, among documents: Int) -> Double {
        let hits = Double(min(hits, documents))
        return pow(log(1 + (Double(documents) - hits + 0.5) / (hits + 0.5)), 1.5)
    }

    public static func lexicalContentTerms(_ text: String?) -> [String] {
        guard let text else { return [] }
        return Array(Set(memoryTokens(text)))
    }

    struct LexicalDocument: Sendable {
        let termCounts: [String: Int]
        let length: Int
        let linked: Set<String>

        init(_ memory: StoredMemory) {
            let heard = MemoryRecallScoring.heard(in: memory.evidence)
            let person = MemoryPersonNames(MemoryPersonNames.read(metadata: memory.metadata, evidence: memory.evidence, text: memory.content))
            let tokens = memoryTokens(memory.content)
            var counts = Dictionary(uniqueKeysWithValues: lexicalContentTerms(heard).map { ($0, 0) })
            for token in tokens { counts[token, default: 0] += 1 }
            for name in person.terms { counts[name] = 1 }
            linked = person.terms
            length = tokens.count
            termCounts = counts
        }
    }

    package struct BM25: Sendable {
        private let count: Int
        private let average: Double
        private let k1 = 1.2
        private let b = 0.75

        package init(documents: Int, length: Int) {
            count = documents
            average = Double(max(1, length)) / Double(documents)
        }

        package func rarity(hits: Int) -> Double { MemoryRecallScoring.rarity(hits: hits, among: count) }

        package func score(frequency: Int, length: Int, rarity: Double) -> Double {
            guard length > 0, frequency > 0 else { return 0 }
            let f = Double(frequency)
            let denom = f + k1 * (1.0 - b + b * (Double(length) / average))
            return denom > 0 ? rarity * ((f * (k1 + 1.0)) / denom) : 0
        }
    }

    struct LexicalIndex: Sendable {
        private let lengths: [Int]
        private let totalLength: Int
        private let postings: [String: [(row: Int, frequency: Int, linked: Bool)]]

        init(_ documents: [LexicalDocument]) {
            lengths = documents.map(\.length)
            totalLength = lengths.reduce(0, +)
            var postings: [String: [(row: Int, frequency: Int, linked: Bool)]] = [:]
            for (row, document) in documents.enumerated() {
                for (term, frequency) in document.termCounts {
                    postings[term, default: []].append((row, frequency, document.linked.contains(term)))
                }
            }
            self.postings = postings
        }

        func scores(queryTerms: [String], rows: Set<Int>? = nil) -> [Double] {
            var scores = [Double](repeating: 0, count: lengths.count)
            let count = rows?.count ?? lengths.count
            guard count > 0, !queryTerms.isEmpty else { return scores }
            let length = rows?.reduce(0) { $0 + lengths[$1] } ?? totalLength
            let measure = BM25(documents: count, length: length)
            var linkedMatches = MemoryPersonNames.Matches()
            for term in queryTerms {
                guard let posting = postings[term] else { continue }
                let hits = rows.map { rows in posting.filter { rows.contains($0.row) } } ?? posting
                let rarity = measure.rarity(hits: hits.count)
                for (row, frequency, linked) in hits {
                    let weight = measure.score(frequency: frequency, length: lengths[row], rarity: rarity)
                    scores[row] += linked ? linkedMatches.gain(weight, at: row) : weight
                }
            }
            return scores
        }
    }
}
