import Foundation
import HashTreeCollections
import NativeAgentCore
// Blueprint: | `ContextSelector+Relevance.swift` | The question's words and vectors met against the mind table's rows, and the score each row takes from them; a memory stands by how near it is and by how much nearer than it usually is, each counting the same; among a few, nearness alone tells; among more, a memory must be past the model's mark or stand clear past chance, and what the user says reads one past the mark against those that are not while they are most of them; once chance alone gives three deviations, against them all and no mark; a long memory stands by its best passage, less the chance its number of passages gives |

extension ContextSelector {
    struct AskedWords {
        private(set) var matched: [Double]
        private(set) var matchedCount: [Int]
        private(set) var covered: [Double]
        private(set) var exact: [Bool]
        private(set) var shared: [Double]
        let queryWeight: Double
        let messageWeight: Double

        init(_ need: NeedSignal, in table: ContextMindTable, scorable: [Bool]) {
            let none = [Double](repeating: 0, count: table.slots)
            matched = none
            covered = none
            shared = none
            matchedCount = [Int](repeating: 0, count: table.slots)
            exact = [Bool](repeating: false, count: table.slots)
            let query = table.said(ContextSelector.tokens(Self.queryText(need))), message = table.said(ContextSelector.tokens(need.rankingMessage))
            queryWeight = max(ContextSelectionConfiguration.shortMessageWeight, query.weight)
            messageWeight = message.weight
            var linkedMatches = MemoryPersonNames.Matches(), linkedCoverage = MemoryPersonNames.Matches()
            for (token, weight) in query.words.sorted(by: { $0.key < $1.key }) {
                let isAsked = message.words[token] != nil
                for row in table.words[token] where scorable[row] {
                    if table[row].linked.contains(token) {
                        if !linkedMatches.contains(row) { matchedCount[row] += 1 }
                        matched[row] += linkedMatches.gain(weight, at: row)
                        if isAsked { covered[row] += linkedCoverage.gain(weight, at: row) }
                    } else {
                        matched[row] += weight
                        matchedCount[row] += 1
                        if isAsked { covered[row] += weight }
                    }
                }
            }
            let contextualIDs = [need.currentProjectID, need.sessionID, need.executionID].compactMap { $0 }
            for token in Set(contextualIDs.flatMap { ContextSelector.tokens($0) }) {
                for row in table.labelWords[token] { shared[row] = 0.5 }
            }
            for identifier in need.extractedEntities.map({ "\($0.kind.lowercased()):\($0.id.lowercased())" })
                + contextualIDs.map({ "id:\($0.lowercased())" }) {
                for row in table.identifiers[identifier] { shared[row] = 1 }
            }
            guard !need.rankingMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let phrase = need.rankingMessage.lowercased(), isPlain = ContextMindTable.isPlain(phrase)
            for row in Self.mayHold(phrase, in: table) where scorable[row] {
                exact[row] = table[row].says(phrase, isPlain: isPlain)
            }
        }

        private static func mayHold(_ phrase: String, in table: ContextMindTable) -> [Int] {
            let inner = phrase.split(omittingEmptySubsequences: false) { !$0.isLetter && !$0.isNumber }.dropFirst().dropLast()
            let terms = inner.reduce(into: Set<String>()) { $0.formUnion(ContextSelector.tokens(String($1))) }
            guard let rarest = terms.min(by: { table.words[$0].count < table.words[$1].count }) else { return table.order }
            return table.words[rarest].filter { terms.isSubset(of: table[$0].words) }
        }

        private static func queryText(_ need: NeedSignal) -> String {
            ([
                need.rankingMessage,
                need.activeTask,
                need.unresolvedQuestion,
                need.goal,
                need.currentProjectID,
                need.executionID,
            ].compactMap { $0 }
                + need.extractedEntities.flatMap { [$0.id, $0.label] })
                .joined(separator: " ")
        }
    }

    func score(
        _ row: Int,
        in table: ContextMindTable,
        need: NeedSignal,
        asked: AskedWords,
        semantic: Double
    ) -> ContextCandidateScoreFeatures {
        let facts = table[row], draft = facts.atom.draft
        let exact = asked.exact[row] ? 1.0 : 0.0
        let matchedWeight = asked.matched[row]
        let overlap = (matchedWeight / asked.queryWeight
            + matchedWeight / (asked.queryWeight + Double(facts.words.count - asked.matchedCount[row]))) / 2
        let shared = asked.shared[row]
        let activation = max(draft.activation, need.cognitiveActivation[draft.id] ?? 0)
        let authority = Double(draft.authority.rank) / 6.0
        let confidence = draft.confidence
        let ageDays = max(
            0,
            need.evaluationTime.timeIntervalSince(draft.freshness.updatedAt) / 86_400
        )
        let recency = 1 / (1 + (ageDays / 30))
        let usefulness = facts.isMemory ? 0 : need.feedbackUtilityOverrides[draft.id]
            ?? draft.recentUsefulness
        let decay = need.feedbackDecayOverrides[draft.id]
            ?? draft.decayState
        let w = configuration.weights
        let costRatio = Double(facts.bodyCount) / Double(max(1, need.characterBudget))
        let costPenalty = min(w.characterCostPenaltyCap, costRatio * w.characterCostPenaltyCap)
        let messageCoverage: Double = {
            guard asked.messageWeight > 0 else { return 0 }
            return asked.covered[row] / max(asked.messageWeight, ContextSelectionConfiguration.shortMessageWeight)
        }()
        let semanticFloor = min(0.99, max(0, configuration.memorySemanticFloor(forModel: need.queryEmbeddingModelID) ?? 0))
        let meaning = max(0, semantic - semanticFloor) / (1 - semanticFloor)
        let total = (w.lexicalExact * exact)
            + (w.tokenOverlap * overlap)
            + (w.semanticCosine * meaning)
            + (w.sharedIdentifiers * shared)
            + (w.activation * activation)
            + (w.authority * authority)
            + (w.confidence * confidence)
            + (w.recency * recency)
            + (w.usefulness * usefulness)
            + (w.decay * decay)
            + (w.messageCoverage * messageCoverage)
            - costPenalty
        return ContextCandidateScoreFeatures(
            lexicalExact: exact,
            tokenOverlap: overlap,
            semanticCosine: semantic,
            sharedIdentifiers: shared,
            activation: activation,
            authority: authority,
            confidence: confidence,
            recency: recency,
            usefulness: usefulness,
            decay: decay,
            messageCoverage: messageCoverage,
            diversityBonus: 0,
            redundancyPenalty: 0,
            characterCostPenalty: costPenalty,
            total: total
        )
    }

    func relevance(of score: ContextCandidateScoreFeatures?) -> Double {
        guard let score else { return 0 }
        return score.lexicalExact + score.tokenOverlap + score.semanticCosine
            + score.sharedIdentifiers + score.activation
            + (configuration.weights.messageCoverage * score.messageCoverage)
    }

    func diversityBonus(
        for atom: ContextStoredAtom,
        sourceCounts: [ContextSourceID: Int],
        kindCounts: [ContextAtomKind: Int]
    ) -> Double {
        (sourceCounts[atom.draft.sourceID, default: 0] == 0
            ? configuration.weights.diversityNewSourceBonus : 0)
            + (kindCounts[atom.draft.kind, default: 0] == 0
                ? configuration.weights.diversityNewKindBonus : 0)
    }

    static func tokens(_ text: String) -> Set<String> {
        Set(MemoryRecallScoring.memoryTokens(text))
    }

    static func isTold(_ name: String, by telling: [String: Double]) -> Bool {
        tokens(name).contains { (telling[$0] ?? 0) >= ContextSelectionConfiguration.topicWordWeight }
    }

    struct MemoryTouch {
        var relevance: [Double?]
        var cosines: [Double?]
        var passages: [Int?]
        var topical: [Bool]
        var weighed = 0
        var looks = 0

        init(slots: Int) {
            relevance = [Double?](repeating: nil, count: slots)
            cosines = relevance
            passages = [Int?](repeating: nil, count: slots)
            topical = [Bool](repeating: false, count: slots)
        }
    }

    func semanticScores(_ table: ContextMindTable, scorable: [Bool], need: NeedSignal, touch: inout MemoryTouch) -> [Double] {
        var best = [Double](repeating: 0, count: table.slots)
        guard let fingerprint = need.queryEmbeddingModelFingerprint,
              let matrices = table.vectors.models[fingerprint] else { return best }
        let asked = need.queryReadings?.message ?? []
        let readings: [(vector: VectorReading, query: VectorMath.CosineQuery)] = asked.compactMap { values in
            VectorReading(values).map { (vector: $0, query: VectorMath.CosineQuery(values)) }
        }
        let telling = need.tellingWords
        var shared = [Int](repeating: 0, count: table.slots), named = Set<Int>()
        for (word, rarity) in table.said(Set(telling.keys)).words
        where min(rarity, telling[word] ?? 1) >= ContextSelectionConfiguration.topicWordWeight {
            for row in table.topicalWords[word] where !table[row].linked.contains(word) || named.insert(row).inserted { shared[row] += 1 }
        }
        touch.topical = shared.map { $0 >= ContextSelectionConfiguration.topicWords }
        var passages: [Int: [ContextPassage]] = [:]
        var members: [Int] = [], population: [Int] = []
        var populationWidth: Int?
        for row in table.order where !asked.isEmpty && scorable[row] && table[row].isMemory {
            let draft = table[row].atom.draft
            guard let embedding = draft.embedding, embedding.modelFingerprint == fingerprint else { continue }
            let width = embedding.values.count
            guard populationWidth == nil || populationWidth == width,
                  let place = matrices[width]?.index[row] else { continue }
            populationWidth = width
            members.append(row)
            population.append(place)
            if let own = draft.passages, !own.isEmpty, own.allSatisfy({ $0.embedding.modelFingerprint == fingerprint }) { passages[row] = own }
        }
        for (width, matrix) in matrices {
            let weighed = width == populationWidth ? population : []
            let here = readings.filter { $0.vector.width == width }
            let batch = matrix.score(here.map { $0.vector }, population: weighed)
            let rows = matrix.ids
            for column in batch.cosines {
                for (place, row) in rows.enumerated() where !table[row].isMemory {
                    best[row] = max(best[row], min(1, column[place]))
                }
            }
            if !weighed.isEmpty {
                memoryRelevance(batch, queries: here.map { $0.query }, members: members, population: weighed,
                                passages: passages, model: need.queryEmbeddingModelID, touch: &touch)
                for row in members {
                    if let cosine = touch.cosines[row] { best[row] = cosine }
                }
            }
        }
        return best
    }

    func isFar(_ row: Int, in touch: MemoryTouch, past mark: Double?) -> Bool {
        guard let mark, let cosine = touch.cosines[row] else { return false }
        return cosine <= mark && (touch.relevance[row] ?? 0) < VectorMath.chanceBar(among: touch.weighed)
    }

    func nearMark(among memories: Int, model: String?) -> Double? {
        VectorMath.bestOfChance(among: memories) >= ContextSelectionConfiguration.ambientStandoutDeviations ? nil
            : configuration.memorySemanticFloor(forModel: model)
    }

    private func memoryRelevance(
        _ batch: VectorMatrix<Int>.Scores, queries: [VectorMath.CosineQuery],
        members: [Int], population: [Int], passages: [Int: [ContextPassage]], model: String?, touch: inout MemoryTouch
    ) {
        guard !batch.cosines.isEmpty else { return }
        let relative = VectorMath.isCrowd(members.count)
        let mark = nearMark(among: members.count, model: model)
        let floor = min(0.99, max(0, mark ?? 0))
        let meanPull = relative ? batch.pull.reduce(0, +) / Double(members.count) : 0
        let wholes = batch.cosines.map { column in population.map { min(1, max(0, column[$0])) } }
        let lean = relative ? batch.pull.map { $0 - meanPull } : []
        let shares: [Double] = relative ? wholes.map { column -> Double in
            let near = VectorMath.Crowd(column).deviation, nearer = VectorMath.Crowd(zip(column, lean).map { $0 - $1 }).deviation
            return near + nearer > 0 ? near / (near + nearer) : 0
        } : []
        let weighed: [[Double]] = zip(wholes, shares).map { column, share in zip(column, lean).map { $0 - share * $1 } }
        var columns = wholes
        let apart: [[Bool]] = wholes.map { column in
            guard isOpening, let mark else { return column.map { _ in true } }
            let far = column.map { $0 <= mark }
            return far.count { $0 } * 2 < column.count ? column.map { _ in true } : far
        }
        let crowds = zip(weighed, apart).map { column, apart in VectorMath.Crowd(zip(column, apart).filter(\.1).map(\.0)) }
        func standout(_ value: Double, _ column: Int, _ index: Int) -> Double? {
            crowds[column].standout(value, inPlaceOf: apart[column][index] ? weighed[column][index] : nil)
        }
        var standouts: [[Double?]] = relative ? weighed.indices.map { column in members.indices.map { standout(weighed[column][$0], column, $0) } }
            : wholes.map { _ in [Double?](repeating: nil, count: members.count) }
        var told: [Int: [Int: Int]] = [:]
        for (index, row) in members.enumerated() {
            guard let own = passages[row] else { continue }
            let burden = VectorMath.bestOfChance(among: own.count)
            for column in wholes.indices {
                var nearest = (ordinal: 0, cosine: -1.0)
                for (ordinal, passage) in own.enumerated() {
                    let cosine = min(1, max(0, queries[column].score(passage.embedding.values)))
                    if cosine > nearest.cosine { nearest = (ordinal, cosine) }
                }
                guard nearest.cosine > wholes[column][index] else { continue }
                if relative {
                    let usual = shares[column] * lean[index]
                    let standing = (standout(nearest.cosine - usual, column, index) ?? 0) - burden
                    guard standing > standouts[column][index] ?? 0 else { continue }
                    standouts[column][index] = standing
                }
                columns[column][index] = nearest.cosine
                told[row, default: [:]][column] = nearest.ordinal
            }
        }
        for (index, row) in members.enumerated() {
            var clearing: (column: Int, standing: Double, cosine: Double)?
            var nearest: (column: Int, cosine: Double)?
            for column in queries.indices {
                let cosine = columns[column][index]
                if nearest.map({ $0.cosine < cosine }) ?? true { nearest = (column, cosine) }
                guard mark.map({ cosine > $0 }) ?? true else { continue }
                let standing = min(Double.greatestFiniteMagnitude, standouts[column][index] ?? 0)
                if clearing.map({ ($0.standing, $0.cosine) < (standing, cosine) }) ?? true { clearing = (column, standing, cosine) }
            }
            guard let column = clearing?.column ?? nearest?.column else { continue }
            let cosine = columns[column][index]
            touch.relevance[row] = relative ? min(Double.greatestFiniteMagnitude, standouts[column][index] ?? 0)
                : configuration.weights.semanticCosine * max(0, cosine - floor) / (1 - floor)
            touch.cosines[row] = cosine
            touch.passages[row] = told[row]?[column]
            touch.weighed += 1
        }
        touch.looks = relative ? batch.cosines.count * members.count : members.count
    }
}
