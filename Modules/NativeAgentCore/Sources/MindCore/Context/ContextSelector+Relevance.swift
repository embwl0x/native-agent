import Foundation
import HashTreeCollections
import NativeAgentCore
// Blueprint: | `ContextSelector+Relevance.swift` | Score features and semantic or lexical relevance for context selection |

extension ContextSelector {
    struct ScoreContext {
        let queryTokens: Set<String>
        let normalizedMessage: String?
        let identifiers: Set<String>
        let contextualTokens: Set<String>
        let messageTokens: Set<String>
        let tokenSpecificity: [String: Double]

        func matchedWeight(_ tokens: Set<String>, in document: Set<String>) -> Double {
            tokens.intersection(document).sorted().reduce(0) {
                $0 + (tokenSpecificity[$1] ?? 1)
            }
        }
    }

    func score(
        _ atom: ContextStoredAtom,
        need: NeedSignal,
        context: ScoreContext,
        semantic: Double,
        lexicalEntry: ContextSelectionIndexEntry
    ) -> ContextCandidateScoreFeatures {
        let exact = context.normalizedMessage.map {
            lexicalEntry.normalizedSearchableText.contains($0) ? 1.0 : 0.0
        } ?? 0
        let matchedWeight = context.matchedWeight(context.queryTokens, in: lexicalEntry.searchableTokens)
        let overlap = context.queryTokens.isEmpty ? 0 : (
            matchedWeight / Double(context.queryTokens.count)
                + matchedWeight / Double(max(1, context.queryTokens.union(lexicalEntry.searchableTokens).count))
        ) / 2
        let shared = sharedIdentifierScore(atom.draft, context: context)
        let activation = max(atom.draft.activation, need.cognitiveActivation[atom.draft.id] ?? 0)
        let authority = Double(atom.draft.authority.rank) / 6.0
        let confidence = atom.draft.confidence
        let ageDays = max(
            0,
            need.evaluationTime.timeIntervalSince(atom.draft.freshness.updatedAt) / 86_400
        )
        let recency = 1 / (1 + (ageDays / 30))
        let usefulness = Self.memoryKinds.contains(atom.draft.kind) ? 0 : need.feedbackUtilityOverrides[atom.draft.id]
            ?? atom.draft.recentUsefulness
        let decay = need.feedbackDecayOverrides[atom.draft.id]
            ?? atom.draft.decayState
        let w = configuration.weights
        let costRatio = Double(atom.draft.body.count) / Double(max(1, need.characterBudget))
        let costPenalty = min(w.characterCostPenaltyCap, costRatio * w.characterCostPenaltyCap)
        let messageCoverage: Double = {
            guard !context.messageTokens.isEmpty else { return 0 }
            let hit = context.matchedWeight(context.messageTokens, in: lexicalEntry.searchableTokens)
            let raw = hit / Double(context.messageTokens.count)
            let lengthDamp = min(1.0, Double(context.messageTokens.count)
                / Double(ContextSelectionConfiguration.shortMessageTokenCount))
            return raw * lengthDamp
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

    private func queryText(_ need: NeedSignal) -> String {
        let recentTurns = ContextCorrectionScope.isReferentialFollowup(need.rankingMessage)
            ? need.recentTurns.suffix(2).map { String($0.prefix(600)) }
            : []
        return ([
            need.rankingMessage,
            need.activeTask,
            need.unresolvedQuestion,
            need.goal,
            need.currentProjectID,
            need.executionID,
        ].compactMap { $0 }
            + recentTurns
            + need.extractedEntities.flatMap { [$0.id, $0.label] })
            .joined(separator: " ")
    }

    func makeScoreContext(
        _ need: NeedSignal,
        documentCount count: Int, tokenDocFreq: TreeDictionary<String, Int>
    ) -> ScoreContext {
        let contextualIDs = [need.currentProjectID, need.sessionID, need.executionID]
            .compactMap { $0 }
        var identifiers = Set(need.extractedEntities.map {
            "\($0.kind.lowercased()):\($0.id.lowercased())"
        })
        identifiers.formUnion(contextualIDs.map { "id:\($0.lowercased())" })
        let trimmedMessage = need.rankingMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        let queryTokens = Self.tokens(queryText(need))
        let documentCount = Double(count)
        let normalization = 1 + log(documentCount + 1)
        let specificity = Dictionary(uniqueKeysWithValues: queryTokens.map { token in
            let frequency = tokenDocFreq[token, default: 0]
            return (token, (1 + log((documentCount + 1) / Double(frequency + 1))) / normalization)
        })
        return ScoreContext(
            queryTokens: queryTokens,
            normalizedMessage: trimmedMessage.isEmpty ? nil : need.rankingMessage.lowercased(),
            identifiers: identifiers,
            contextualTokens: Set(contextualIDs.flatMap { Self.tokens($0) }),
            messageTokens: Self.tokens(need.rankingMessage),
            tokenSpecificity: specificity
        )
    }

    private func sharedIdentifierScore(_ atom: ContextAtomDraft, context: ScoreContext) -> Double {
        let atomIdentifiers = Set(atom.entities.flatMap { entity in
            [
                "\(entity.kind.lowercased()):\(entity.id.lowercased())",
                "id:\(entity.id.lowercased())",
            ]
        })
        if !context.identifiers.isDisjoint(with: atomIdentifiers) { return 1 }
        let labels = Set(atom.entities.flatMap { Self.tokens($0.label) })
        return labels.isDisjoint(with: context.contextualTokens) ? 0 : 0.5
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

    func maximumTokenSimilarity(
        _ candidateTokens: Set<String>,
        _ selectedTokenSets: [Set<String>]
    ) -> Double {
        selectedTokenSets.reduce(0) { current, selectedTokens in
            max(current, Self.jaccard(candidateTokens, selectedTokens))
        }
    }

    static func tokens(_ text: String) -> Set<String> {
        ContextLexicalTokenizer.tokens(text)
    }

    static func spoken(_ text: String) -> Set<String> {
        tokens(text.replacingOccurrences(of: #"(?<=\p{L})['’]s\b"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"(?<=s)['’](?!\p{L})"#, with: "", options: [.regularExpression, .caseInsensitive]))
    }

    static func jaccard(_ lhs: Set<String>, _ rhs: Set<String>) -> Double {
        guard !lhs.isEmpty || !rhs.isEmpty else { return 0 }
        return Double(lhs.intersection(rhs).count) / Double(lhs.union(rhs).count)
    }

    typealias MemoryTouch = (relevance: [ContextAtomID: Double], cosines: [ContextAtomID: Double],
                             readings: [ContextAtomID: ContextMemoryRecallScore.Reading], looks: Int)

    func semanticScores(
        _ atoms: [ContextStoredAtom], need: NeedSignal, index: ContextVectorIndex, memoryKinds: Set<ContextAtomKind>,
        lexical: [ContextAtomID: ContextSelectionIndexEntry]
    ) -> (best: [ContextAtomID: Double], touch: MemoryTouch) {
        var best: [ContextAtomID: Double] = [:]
        var touch: MemoryTouch = ([:], [:], [:], 0)
        guard let fingerprint = need.queryEmbeddingModelFingerprint,
              let matrices = index.models[fingerprint] else { return (best, touch) }
        var sources: [(kind: ContextMemoryRecallScore.Reading, values: [Float]?)] = [
            (.message, need.queryEmbedding), (.messageNamed, need.alternateQueryEmbedding),
            (.ownWords, need.ownWordsQueryEmbeddings?.first),
        ]
        for named in (need.ownWordsQueryEmbeddings ?? []).dropFirst() { sources.append((.ownWordsNamed, named)) }
        let readings: [(kind: ContextMemoryRecallScore.Reading, vector: VectorReading)] = sources.compactMap { source in
            source.values.flatMap(VectorReading.init).map { (kind: source.kind, vector: $0) }
        }
        let names = Set(need.participantNames.flatMap { Self.spoken($0) })
        let subject = Self.spoken(need.rankingMessage).subtracting(names)
        var memoryIDs: Set<ContextAtomID> = [], topical: Set<ContextAtomID> = []
        var population: [Int] = []
        var populationWidth: Int?
        for atom in atoms where memoryKinds.contains(atom.draft.kind) {
            let id = atom.draft.id
            memoryIDs.insert(id)
            let authored = atom.draft.entities.filter { $0.kind == ContextCorrectionScope.entityKind }.flatMap { Self.tokens($0.label) }
            if !(lexical[id]?.bodyTokens ?? []).union(authored).isDisjoint(with: subject) { topical.insert(id) }
            guard let primary = need.queryEmbedding, !primary.isEmpty,
                  let embedding = atom.draft.embedding, embedding.modelFingerprint == fingerprint else { continue }
            let width = embedding.values.count
            guard populationWidth == nil || populationWidth == width,
                  let row = matrices[width]?.index[id] else { continue }
            populationWidth = width
            population.append(row)
        }
        for (width, matrix) in matrices {
            let members = width == populationWidth ? population : []
            let here = readings.filter { $0.vector.width == width }
            let batch = matrix.score(here.map { $0.vector }, population: members)
            for column in batch.cosines {
                for row in 0..<matrix.count {
                    let id = matrix.id(at: row)
                    guard !memoryIDs.contains(id) else { continue }
                    best[id] = max(best[id] ?? 0, min(1, column[row]))
                }
            }
            if !members.isEmpty {
                touch = memoryRelevance(batch, kinds: here.map { $0.kind }, members: members, ids: members.map { matrix.id(at: $0) },
                                        topical: topical, model: need.queryEmbeddingModelID)
                best.merge(touch.cosines) { _, chosen in chosen }
            }
        }
        return (best, touch)
    }

    private func memoryRelevance(
        _ batch: VectorMatrix<ContextAtomID>.Scores, kinds: [ContextMemoryRecallScore.Reading], members: [Int], ids: [ContextAtomID],
        topical: Set<ContextAtomID>, model: String?
    ) -> MemoryTouch {
        guard !batch.cosines.isEmpty else { return ([:], [:], [:], 0) }
        let mark = configuration.memorySemanticFloor(forModel: model)
        func clears(_ cosine: Double) -> Bool { mark.map { cosine > $0 } ?? true }
        let floor = min(0.99, max(0, mark ?? 0))
        let relative = ids.count >= 3
        let meanPull = relative ? batch.pull.reduce(0, +) / Double(ids.count) : 0
        let columns = batch.cosines.map { column in ids.indices.map { min(1, max(0, column[members[$0]])) } }
        let standouts = columns.map { column in
            relative ? VectorMath.standout(ids.indices.map { column[$0] - (batch.pull[$0] - meanPull) })
                : [Double?](repeating: nil, count: ids.count)
        }
        var relevance: [ContextAtomID: Double] = [:], cosines: [ContextAtomID: Double] = [:]
        var chosenReadings: [ContextAtomID: ContextMemoryRecallScore.Reading] = [:]
        for (index, id) in ids.enumerated() {
            func standing(_ column: Int) -> Double { min(Double.greatestFiniteMagnitude, standouts[column][index] ?? 0) }
            func cosine(_ column: Int) -> Double { columns[column][index] }
            let plain = kinds.indices.filter { !kinds[$0].named }.map(cosine).max() ?? 0
            let onTopic = mark.map { plain > $0 } == true || topical.contains(id)
            let allowed = kinds.indices.filter { onTopic || !kinds[$0].named }
            let admissible = allowed.filter { clears(cosine($0)) }
            guard let column = admissible.max(by: { (standing($0), cosine($0)) < (standing($1), cosine($1)) })
                    ?? allowed.max(by: { cosine($0) < cosine($1) }) else { continue }
            relevance[id] = relative ? standing(column)
                : configuration.weights.semanticCosine * max(0, cosine(column) - floor) / (1 - floor)
            cosines[id] = cosine(column)
            chosenReadings[id] = kinds[column]
        }
        return (relevance, cosines, chosenReadings, relative ? batch.cosines.count * ids.count : ids.count)
    }
}
