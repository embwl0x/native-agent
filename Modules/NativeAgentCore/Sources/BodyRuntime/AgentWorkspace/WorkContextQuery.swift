import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `WorkContextQuery.swift` | `WorkContextQuery`: a topic's words, each weighing what it says: less the more of what was ever said holds it; what a text shares with them |

struct WorkContextQuery: Sendable {
    static let about = 0.5
    static let named = 0.8

    let terms: [String]
    let weights: [String: Double]
    let telling: Set<String>
    private let places: [String: [Int]]
    private let includesLocator: Bool

    static func topics(_ queries: [String], dataRoot: URL) throws -> [WorkContextQuery] {
        let said = queries.map { words($0) }, asked = Array(Set(said.joined()))
        let rarity = try ChatHistoryIndex.shared(dataRoot: dataRoot).picture().rarity(of: asked)
        return zip(queries, said).map { WorkContextQuery($0, words: $1, rarity: rarity) }
    }

    private init(_ query: String, words: [String], rarity: [String: Double]) {
        includesLocator = query.components(separatedBy: .whitespacesAndNewlines).contains(where: Self.isLocatorToken)
        var seen: Set<String> = []
        let terms = words.filter { seen.insert($0).inserted }
        self.terms = terms
        let whole = terms.reduce(0) { $0 + (rarity[$1] ?? 0) }
        let weights = Dictionary(uniqueKeysWithValues: terms.map { ($0, (rarity[$0] ?? 0) / whole) })
        let most = weights.values.max() ?? 0
        self.weights = weights
        telling = Set(terms.filter { (weights[$0] ?? 0) * 3 >= most })
        places = Dictionary(grouping: terms.indices.flatMap { index in Self.spellings(terms[index]).map { (word: $0, index: index) } }, by: \.word)
            .mapValues { $0.map(\.index) }
    }

    var text: String { terms.joined(separator: " ") }

    func isTouched(by matched: [String]) -> Bool { matched.contains(where: telling.contains) }

    func weight(of terms: [String]) -> Double { terms.reduce(0) { $0 + (weights[$1] ?? 0) } }

    func matchedTerms(_ content: String) -> [String] {
        let searchable = includesLocator ? content : content.components(separatedBy: .whitespacesAndNewlines)
            .filter { !Self.isLocatorToken($0) }.joined(separator: " ")
        let words = Self.words(searchable, expandCompounds: true)
        guard !terms.isEmpty else { return [] }
        var counts: [Int: Int] = [:]
        var window = Array(repeating: [Int](), count: 64)
        var cursor = 0
        var best: Set<Int> = [], bestWeight = 0.0
        for word in words {
            let matches = places[word] ?? []
            for index in window[cursor] {
                if counts[index] == 1 { counts.removeValue(forKey: index) }
                else { counts[index, default: 0] -= 1 }
            }
            window[cursor] = matches
            cursor = (cursor + 1) % window.count
            guard !matches.isEmpty else { continue }
            for index in matches { counts[index, default: 0] += 1 }
            let held = weight(of: counts.keys.map { terms[$0] })
            if held > bestWeight { (best, bestWeight) = (Set(counts.keys), held) }
            if best.count == terms.count { break }
        }
        return terms.indices.filter { best.contains($0) }.map { terms[$0] }
    }

    func score(_ content: String) -> Double {
        let score = weight(of: matchedTerms(content))
        return score >= Self.about ? score : 0
    }

    private static func isLocatorToken(_ raw: String) -> Bool {
        let token = raw.trimmingCharacters(in: CharacterSet(charactersIn: "`\"'()[]{}<>,;"))
        guard token.contains("/") else { return false }
        if token.hasPrefix("/") || token.hasPrefix("~/") || token.hasPrefix("./")
            || token.hasPrefix("../") || token.contains("://") { return true }
        let parts = token.split(separator: "/", omittingEmptySubsequences: true)
        guard let first = parts.first, let last = parts.last, parts.count >= 2 else { return false }
        let roots: Set<String> = ["src", "sources", "modules", "docs", "data", "research", "script",
                                  "scripts", "tests", "users", "volumes", "applications", "library",
                                  "projects", "tmp", "var"]
        return roots.contains(first.lowercased()) || !(String(last) as NSString).pathExtension.isEmpty
    }

    private static func spellings(_ term: String) -> [String] {
        func hasPlural(_ word: some StringProtocol) -> Bool {
            word.count >= 3 && !word.hasSuffix("s") && word.utf8.allSatisfy { $0 >= 97 && $0 <= 122 }
        }
        if hasPlural(term) { return [term, term + "s"] }
        return term.hasSuffix("s") && hasPlural(term.dropLast()) ? [term, String(term.dropLast())] : [term]
    }

    private static let compoundBoundary = try? NSRegularExpression(pattern: "([a-z0-9])([A-Z])")

    private static func words(_ text: String, expandCompounds: Bool = false) -> [String] {
        RecallLexicalNormalization.words(text).flatMap { chunk -> [String] in
            var spellings = [chunk]
            if expandCompounds, chunk.rangeOfCharacter(from: .uppercaseLetters) != nil,
               let boundary = compoundBoundary {
                let expanded = boundary.stringByReplacingMatches(in: chunk,
                    range: NSRange(chunk.startIndex..., in: chunk), withTemplate: "$1 $2")
                if expanded != chunk { spellings += expanded.components(separatedBy: " ") }
            }
            return spellings.map {
                RecallLexicalNormalization.term($0.folding(options: [.caseInsensitive, .diacriticInsensitive],
                    locale: Locale(identifier: "en_US_POSIX")))
            }
        }
    }
}
