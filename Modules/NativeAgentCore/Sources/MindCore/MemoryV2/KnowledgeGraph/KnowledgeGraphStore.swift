import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `KnowledgeGraphStore.swift` | Canonical graph candidate ranking, a word weighed by how few entities hold it, entity search and name matching |

public func knowledgeGraphNameTokens(_ name: String) -> Set<String> {
    Set(RecallLexicalNormalization.words(RecallLexicalNormalization.searchKey(name)))
}

public enum KnowledgeGraphStore {
    static let recencyMaximumScore = 0.30

    static func recencyScore(lastSeen: String?, now: Date) -> Double {
        guard let seen = lastSeen.flatMap(graphSeenDate) else { return 0 }
        let ageDays = now.timeIntervalSince(seen) / 86_400
        guard ageDays >= 0 else { return 0 }
        switch ageDays {
        case ..<7: return recencyMaximumScore
        case ..<30: return recencyMaximumScore * 2.0 / 3.0
        case ..<90: return recencyMaximumScore / 3.0
        case ..<365: return recencyMaximumScore / 6.0
        default: return 0
        }
    }

    static func searchEntities(_ candidates: [JSONValue], query: String, weights: [String: Double], now: Date) -> [JSONValue] {
        let qLower = RecallLexicalNormalization.searchKey(query)
        let qTokens = Set(weights.keys)
        func said(_ words: Set<String>) -> Double { words.reduce(0) { $0 + (weights[$1] ?? 0) } }

        var scored: [(score: Double, index: Int, ent: JSONValue)] = []
        let queryWeight = max(said(qTokens), ContextSelectionConfiguration.topicWeight)
        for (idx, candidate) in candidates.enumerated() {
            guard case .object(let ent) = candidate else { continue }
            let name = ent["name"]?.stringValue ?? ""
            let aliases: [String] = {
                guard case .array(let a)? = ent["aliases"] else { return [] }
                return a.map { $0.stringValue ?? "" }
            }()
            let summary = ent["summary"]?.stringValue ?? ""

            let spellings = [name] + aliases
            let keys = spellings.map(RecallLexicalNormalization.searchKey)
            let nameBlob = keys.joined(separator: " ")
            let summaryKey = RecallLexicalNormalization.searchKey(summary)
            let names = keys.map { Set(RecallLexicalNormalization.words($0)) }
            let nameTokens = names.reduce(into: Set<String>()) { $0.formUnion($1) }
            let wholeNames = names.filter { !$0.isEmpty && $0.isSubset(of: qTokens) }.reduce(into: Set<String>()) { $0.formUnion($1) }
            let summaryTokens = Set(RecallLexicalNormalization.words(summaryKey))
            let searchableTokens = nameTokens.union(summaryTokens)

            let exactName = !qLower.isEmpty && nameBlob.contains(qLower)
            let exactSummary = !qLower.isEmpty && summaryKey.contains(qLower)
            let overlap = said(qTokens.intersection(searchableTokens))
            let nameOverlap = qTokens.intersection(nameTokens)
            let summaryOverlap = qTokens.intersection(summaryTokens)

            if !(exactName || exactSummary || !wholeNames.isEmpty || overlap >= ContextSelectionConfiguration.topicWeight) { continue }

            let mentions = min(10, ent["mention_count"]?.intForGraph ?? 0)

            var score = 0.0
            let named = spellings.contains { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) == query }
            if named { score += 4.0 }
            if exactName {
                score += 6.0
            } else if exactSummary {
                score += 2.5
            }
            score += (Double(wholeNames.count) + said(nameOverlap.subtracting(wholeNames))) * 2.0
            for token in nameOverlap where token.count >= 8 {
                score += min(2.5, Double(token.count) / 8.0) * (wholeNames.contains(token) ? 1 : weights[token] ?? 0)
            }
            score += said(summaryOverlap) * 0.75
            score += overlap / queryWeight
            score += Double(mentions) * 0.03
            score += Self.recencyScore(
                lastSeen: ent["last_seen"]?.stringValue, now: now
            )

            scored.append((score, idx, .object(ent)))
        }

        scored.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            return a.index < b.index
        }
        return scored.map { result in
            guard case .object(var entity) = result.ent else { return result.ent }
            entity["score"] = .double(result.score)
            return .object(entity)
        }
    }

}
