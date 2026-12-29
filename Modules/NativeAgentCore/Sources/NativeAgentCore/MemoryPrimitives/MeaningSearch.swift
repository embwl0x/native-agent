import Foundation
// Blueprint: | `MeaningSearch.swift` | Questions against indexed actions, or one reading of a source where words decide a hit and meaning orders the lines nearest to them |

public struct MeaningSearch: Sendable {
    public typealias Prepare = @Sendable ([String]) async throws -> MeaningSearch

    package struct Match: Sendable {
        package let score: Double
        package let fits: Bool
    }

    package struct Words: Sendable {
        package let terms: Set<String>
        private let literal: [String]
        private let stems: [String]

        package init(_ text: String) {
            terms = Set(RecallLexicalNormalization.memoryWords(text)).subtracting(MeaningSearch.filler)
            stems = terms.map { $0.count > 4 && $0.hasSuffix("y") ? String($0.dropLast()) : $0 }
            literal = RecallLexicalNormalization.searchKey(text).split(whereSeparator: \.isWhitespace).map(String.init)
        }

        package func coverage(_ words: Set<String>) -> Double { Double(terms.intersection(words).count) / Double(max(1, terms.count)) }

        fileprivate func shared(with key: String) -> Int { stems.count { key.contains($0) } }

        fileprivate func whole(_ text: String, key: String, shared: Int) -> Bool {
            literal.allSatisfy { key.contains($0) }
                || shared > 0 && shared == terms.count && terms.isSubset(of: RecallLexicalNormalization.memoryWords(text))
        }
    }

    package struct Question: Sendable {
        let comparisons: [VectorMath.CosineQuery]
        let words: Words
        let floor: Double
        package var terms: Set<String> { words.terms }

        package init(_ text: String, vectors: [[Float]], floor: Double) {
            comparisons = vectors.map { VectorMath.CosineQuery($0) }
            words = Words(text)
            self.floor = floor
        }

        package func similarity(_ vector: [Float]?) -> Double {
            comparisons.reduce(-1.0) { max($0, $1.score(vector)) }
        }

        package func match(_ cosine: Double, words said: Set<String>, standout: Bool) -> Match {
            let coverage = words.coverage(said)
            return Match(score: cosine + coverage * (1 - floor) * 0.2, fits: cosine >= floor && standout || coverage == 1)
        }
    }

    package struct Near<Place: Sendable>: Sendable {
        package let place: Place
        package let text: String
        let rank: (shared: Int, length: Int)
    }

    package struct Reading<Place: Sendable>: Sendable {
        private let questions: [String]
        private let asked: [Words]
        private var near: [[Near<Place>]]
        private var crowded: [Bool]
        package private(set) var answered: [Bool]

        package init(_ questions: [String]) {
            self.questions = questions
            asked = questions.map(Words.init)
            near = questions.map { _ in [] }
            crowded = questions.map { _ in false }
            answered = questions.map { _ in false }
        }

        package mutating func answers(_ text: String, at place: @autoclosure () -> Place) -> [Int] {
            guard !text.allSatisfy(\.isWhitespace) else { return [] }
            let key = RecallLexicalNormalization.searchKey(text)
            var hits: [Int] = []
            for i in asked.indices {
                let shared = asked[i].shared(with: key)
                if asked[i].whole(text, key: key, shared: shared) {
                    hits.append(i)
                    answered[i] = true
                    near[i] = []
                } else if !answered[i] { keep((shared, min(key.utf8.count, 400)), text, place, for: i) }
            }
            return hits
        }

        package mutating func settle() {
            for i in asked.indices {
                answered[i] = true
                near[i] = []
            }
        }

        package mutating func take<Other: Sendable>(_ other: Reading<Other>, as place: (Other) -> Place) {
            for i in asked.indices {
                if other.answered[i] {
                    answered[i] = true
                    near[i] = []
                } else if !answered[i] {
                    if other.crowded[i] { crowded[i] = true }
                    for row in other.near[i] { keep(row.rank, row.text, { place(row.place) }, for: i) }
                }
            }
        }

        private mutating func keep(_ rank: (shared: Int, length: Int), _ text: String, _ place: () -> Place, for i: Int) {
            if near[i].count == MeaningSearch.candidates {
                crowded[i] = true
                guard let least = near[i].last, rank > least.rank else { return }
                near[i].removeLast()
            }
            let index = near[i].firstIndex { $0.rank < rank } ?? near[i].endIndex
            near[i].insert(Near(place: place(), text: String(text.prefix(2_000)), rank: rank), at: index)
        }

        package func closest(_ prepare: MeaningSearch.Prepare) async throws -> [[Place]] {
            let near = zip(self.near, crowded).map { rows, crowded in crowded ? rows.filter { $0.rank.shared > 0 } : rows }
            var indices: [String: Int] = [:], texts: [String] = []
            var repeated: Set<Int> = []
            for row in near.joined() {
                if let index = indices[row.text] { repeated.insert(index); continue }
                indices[row.text] = texts.count
                texts.append(row.text)
            }
            guard !texts.isEmpty else { return near.map { _ in [] } }
            let search = try await prepare(questions)
            let scores = try await search.embed(texts)
            try Task.checkCancellation()
            let shared = Dictionary(uniqueKeysWithValues: repeated.map { ($0, Set(RecallLexicalNormalization.memoryWords(texts[$0]))) })
            return near.enumerated().map { i, rows in
                rows.map { row -> (place: Place, score: Double) in
                    let index = indices[row.text]!
                    let cosine = scores[index][i]
                    let words = shared[index] ?? Set(RecallLexicalNormalization.memoryWords(row.text))
                    return (row.place, search.questions[i].match(cosine, words: words, standout: true).score)
                }.sorted { $0.score > $1.score }.prefix(MeaningSearch.suggestions).map { $0.place }
            }
        }
    }

    package let questions: [Question]
    package let epoch: String
    private let embed: @Sendable ([String]) async throws -> [[Double]]

    package init(_ questions: [Question], epoch: String, embed: @escaping @Sendable ([String]) async throws -> [[Double]]) {
        self.questions = questions
        self.epoch = epoch
        self.embed = embed
    }

    package static let batch = 32
    package static let candidates = 64
    package static let suggestions = 3

    private static let filler: Set<String> = [
        "a", "an", "and", "are", "as", "at", "be", "been", "by", "for",
        "from", "has", "have", "he", "her", "hers", "him", "his", "i", "in",
        "is", "it", "its", "me", "my", "of", "on", "or", "our", "ours", "she",
        "that", "the", "their", "theirs", "them", "they", "this", "to", "was",
        "we", "were", "what", "when", "where", "which", "who", "why", "will",
        "with", "you", "your", "yours",
        "how", "am", "being", "can", "could", "did", "do", "does", "had",
        "may", "might", "must", "shall", "should", "would",
    ]
}
