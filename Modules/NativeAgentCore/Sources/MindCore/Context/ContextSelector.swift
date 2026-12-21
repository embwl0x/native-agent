import Foundation
import Dispatch
import HashTreeCollections
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `ContextSelector.swift` | Deterministic direct context packet selection and receipt assembly |

public struct ContextSelector: Sendable {
    public static let memoryKinds: Set<ContextAtomKind> = [.memory, .correction]
    public let configuration = ContextSelectionConfiguration()
    public let memoryStandout: Double

    private let excludedMemoryIDs: Set<ContextAtomID>
    var ambientRest: AmbientRest?

    struct AmbientRest: Sendable {
        var exposures: [ContextAtomID: Double] = [:]
        var standing: Set<String> = []

        func weight(for atom: ContextAtomDraft) -> Double {
            let count = exposures[atom.id] ?? 0
            guard !standing.isEmpty else { return count }
            var body = atom.body
            if atom.freshness.startsAt != nil || atom.freshness.expiresAt != nil,
               body.first == "[", let end = body.firstIndex(of: "\n"), body[..<end].last == "]" {
                body = String(body[body.index(after: end)...])
            }
            let text = MemoryDisplayText.attributed(body, sources: ContextMemoryLead.untrustedSources(for: atom))
            return standing.contains(TextNormalization.lowercasedWithCollapsedWhitespace(text)) ? count + 1 : count
        }
    }

    public init(memoryStandout: Double = ContextSelectionConfiguration.memoryStandoutDeviations, excludedMemoryIDs: Set<ContextAtomID> = []) {
        self.memoryStandout = memoryStandout
        self.excludedMemoryIDs = excludedMemoryIDs
    }

    public func select(
        _ need: NeedSignal,
        from generation: ContextStoredGeneration,
        pinnedTo snapshot: ContextGenerationSnapshot? = nil,
        sourceReadFailures: [ContextDegradedSourceNotice]
    ) throws -> ContextPacket {
        try selectForTurn(need, from: generation, pinnedTo: snapshot, sourceReadFailures: sourceReadFailures).packet
    }

    func selectForTurn(_ need: NeedSignal, from generation: ContextStoredGeneration, pinnedTo snapshot: ContextGenerationSnapshot?,
                       sourceReadFailures: [ContextDegradedSourceNotice]) throws -> (packet: ContextPacket, seeds: [ContextAtomID], rowLimit: Int?) {
        let selectionStarted = DispatchTime.now().uptimeNanoseconds
        try validate(need, generation: generation, snapshot: snapshot)
        let run = SelectionRun(need: need, generation: generation, snapshot: snapshot)
        try admit(run)
        let scoreContext = scoreCandidates(run)
        seedMandatory(run)
        let floors = rankMemory(run, scoreContext: scoreContext)
        pack(run)
        let seeds = run.selectedItems.compactMap { item -> ContextAtomID? in
            let id = item.pointer.atomID
            return !item.mandatory && (run.memoryTouch.relevance[id] ?? 0) >= floors.relevance ? id : nil
        }
        let selected = packet(run, floors: floors, sourceReadFailures: sourceReadFailures, selectionStarted: selectionStarted)
        return (selected, seeds, run.effectiveMemoryRowLimit)
    }
}


private final class SelectionRun {
    let need: NeedSignal
    let generation: ContextStoredGeneration
    let snapshot: ContextGenerationSnapshot?
    var decisions: [ContextEligibilityDecision] = []
    var excludedIDs: [ContextAtomID] = []
    var eligible: [ContextStoredAtom] = []
    var mandatoryIDs: Set<ContextAtomID> = []
    var mandatoryAtoms: [ContextStoredAtom] = []
    var mandatoryCharacters = 0
    var withheldAgreements: [ContextAtomID: String] = [:]
    var lexicalIndex: [ContextAtomID: ContextSelectionIndexEntry] = [:]
    var scores: [ContextAtomID: ContextCandidateScoreFeatures] = [:]
    var baseScores: [ContextAtomID: ContextCandidateScoreFeatures] = [:]
    var rankedCandidates: [ContextStoredAtom] = []
    var memoryTouch: ContextSelector.MemoryTouch = ([:], [:], [:], 0)
    var flooredMemoryIDs: Set<ContextAtomID> = []
    var belowCosineFloorIDs: Set<ContextAtomID> = []
    var retoldMemory: [ContextAtomID: ContextAtomID] = [:]
    var memoryRecall: [ContextMemoryRecallScore] = []
    var memoryPicks: [ContextStoredAtom] = []
    var effectiveMemoryRowLimit: Int?
    var selectedItems: [ContextPacketItem] = []
    var selectedIDs = Set<ContextAtomID>()
    var selectionOrdinals: [ContextAtomID: Int] = [:]
    var candidateIDs = Set<ContextAtomID>()
    var usedCharacters = 0

    init(need: NeedSignal, generation: ContextStoredGeneration, snapshot: ContextGenerationSnapshot?) {
        self.need = need
        self.generation = generation
        self.snapshot = snapshot
    }
}

private extension ContextSelector {
    func validate(_ need: NeedSignal, generation: ContextStoredGeneration, snapshot: ContextGenerationSnapshot?) throws {
        guard need.characterBudget > 0 else { throw ContextSelectionError.invalidCharacterBudget }
        if let requested = need.availableGenerationID, requested != generation.generation.id {
            throw ContextSelectionError.requestedGenerationMismatch(
                requested: requested,
                actual: generation.generation.id
            )
        }
        if let snapshot {
            guard snapshot.generationID == generation.generation.id else {
                throw ContextSelectionError.snapshotGenerationMismatch(
                    snapshot: snapshot.generationID,
                    generation: generation.generation.id
                )
            }
            guard snapshot.sourceFingerprint == generation.generation.sourceFingerprint else {
                throw ContextSelectionError.snapshotFingerprintMismatch
            }
        }
    }

    func admit(_ run: SelectionRun) throws {
        let need = run.need, generation = run.generation
        let sourceByID = Dictionary(generation.sources.map {
            ($0.descriptor.id, $0)
        }, uniquingKeysWith: { first, _ in first })
        let sortedAtoms = generation.atoms.sorted { $0.draft.id < $1.draft.id }
        let atomByID = Dictionary(sortedAtoms.map { ($0.draft.id, $0) }, uniquingKeysWith: { first, _ in first })

        var decisions: [ContextEligibilityDecision] = []
        var eligible: [ContextStoredAtom] = []
        var mandatoryIDs = need.mandatoryAtomIDs
        let now = Date()
        let turnScope = ContextCorrectionScope.TurnScope(need)
        for atom in sortedAtoms {
            let reason = eligibilityReason(
                for: atom,
                generationID: generation.generation.id,
                source: sourceByID[atom.draft.sourceID],
                need: need, turnScope: turnScope, now: now
            )
            decisions.append(ContextEligibilityDecision(
                atomID: atom.draft.id,
                eligible: reason == nil,
                exclusionReason: reason
            ))
            if reason == nil { eligible.append(atom) } else { run.excludedIDs.append(atom.draft.id) }
            if reason == .notYetValid || reason == .expired { mandatoryIDs.remove(atom.draft.id) }
            if let reason, yields(atom, need) {
                mandatoryIDs.remove(atom.draft.id)
                run.withheldAgreements[atom.draft.id] = reason.rawValue
            }
        }
        run.decisions = decisions
        run.eligible = eligible

        mandatoryIDs.formUnion(eligible.lazy.filter {
            $0.draft.injectionPolicy == .always
                && !need.precoveredSourceIDs.contains($0.draft.sourceID)
        }.map(\.draft.id))
        var room = max(0, min(need.characterBudget, need.mandatoryCharacterBudget) - mandatoryIDs.compactMap { atomByID[$0] }
            .filter { !yields($0, need) }.reduce(0) { $0 + $1.draft.body.count }) / 2
        var kept = 0
        let agreements = mandatoryIDs.compactMap { atomByID[$0] }.filter { yields($0, need) }
            .sorted { ($0.draft.freshness.updatedAt, $0.draft.id) > ($1.draft.freshness.updatedAt, $1.draft.id) }
        for atom in agreements {
            let overLimit = kept >= configuration.maximumAtoms(forKind: .memory)
            if !overLimit, atom.draft.body.count <= room {
                kept += 1
                room -= atom.draft.body.count
                continue
            }
            mandatoryIDs.remove(atom.draft.id)
            run.withheldAgreements[atom.draft.id] = overLimit ? "over_limit" : "over_budget"
        }
        run.eligible.removeAll { run.withheldAgreements[$0.draft.id] != nil }
        run.mandatoryIDs = mandatoryIDs
        let eligibleIDs = Set(eligible.map(\.draft.id))
        let unavailableMandatory = mandatoryIDs.subtracting(eligibleIDs).sorted()
        guard unavailableMandatory.isEmpty else {
            throw ContextSelectionError.mandatoryUnavailable(unavailableMandatory)
        }

        let mandatoryAtoms = mandatoryIDs.compactMap { atomByID[$0] }.sorted(by: mandatoryOrder)
        let mandatoryCharacters = mandatoryAtoms.reduce(0) { $0 + $1.draft.body.count }
        run.mandatoryAtoms = mandatoryAtoms
        run.mandatoryCharacters = mandatoryCharacters
        let mandatoryLimit = min(need.characterBudget, need.mandatoryCharacterBudget)
        guard mandatoryCharacters <= mandatoryLimit else {
            throw ContextSelectionError.mandatoryBudgetExceeded(
                required: mandatoryCharacters,
                limit: mandatoryLimit
            )
        }
    }

    func yields(_ atom: ContextStoredAtom, _ need: NeedSignal) -> Bool {
        atom.draft.kind == .memory && need.mandatoryAtomIDs.contains(atom.draft.id) && ContextCorrectionScope.isStandingAgreement(atom.draft)
    }

    func scoreCandidates(_ run: SelectionRun) -> ScoreContext {
        let need = run.need, snapshot = run.snapshot, mandatoryIDs = run.mandatoryIDs
        let scorable = run.eligible.filter {
            if need.precoveredSourceIDs.contains($0.draft.sourceID), !mandatoryIDs.contains($0.draft.id) {
                run.excludedIDs.append($0.draft.id)
                return false
            }
            return true
        }
        var lexicalIndex: [ContextAtomID: ContextSelectionIndexEntry] = [:]
        var allIndexed = true
        for atom in scorable {
            let id = atom.draft.id
            if let entry = snapshot?.selectionIndex[id] {
                lexicalIndex[id] = entry
            } else if lexicalIndex[id] == nil {
                lexicalIndex[id] = ContextSelectionIndexEntry(atom: atom.draft)
                allIndexed = false
            }
        }
        let semantics = semanticScores(scorable, need: need, index: snapshot?.vectorIndex ?? ContextVectorIndex(scorable),
                                       memoryKinds: Self.memoryKinds, lexical: lexicalIndex)
        run.memoryTouch = semantics.touch
        var frequencies: TreeDictionary<String, Int>
        if let snapshot, allIndexed, run.excludedIDs.count < lexicalIndex.count,
           snapshot.selectionIndex.count == lexicalIndex.count + run.excludedIDs.count,
           run.excludedIDs.allSatisfy({ snapshot.selectionIndex[$0] != nil }) {
            frequencies = snapshot.tokenDocFreq
            for id in run.excludedIDs {
                for token in snapshot.selectionIndex[id]!.searchableTokens { frequencies[token, default: 0] -= 1 }
            }
        } else {
            frequencies = [:]
            for entry in lexicalIndex.values {
                for token in entry.searchableTokens { frequencies[token, default: 0] += 1 }
            }
        }
        let scoreContext = makeScoreContext(need, documentCount: lexicalIndex.count, tokenDocFreq: frequencies)
        var scores: [ContextAtomID: ContextCandidateScoreFeatures] = [:]
        for atom in scorable {
            scores[atom.draft.id] = score(
                atom,
                need: need,
                context: scoreContext,
                semantic: semantics.best[atom.draft.id] ?? 0,
                lexicalEntry: lexicalIndex[atom.draft.id]
                    ?? ContextSelectionIndexEntry(atom: atom.draft)
            )
        }
        let baseScores = scores
        run.lexicalIndex = lexicalIndex
        run.scores = scores
        run.baseScores = baseScores
        return scoreContext
    }

    func seedMandatory(_ run: SelectionRun) {
        for atom in run.mandatoryAtoms {
            run.selectedItems.append(ContextPacketItem(
                atom: atom,
                generationID: run.generation.generation.id,
                text: atom.draft.body,
                representation: .body,
                mandatory: true
            ))
            run.selectedIDs.insert(atom.draft.id)
            run.selectionOrdinals[atom.draft.id] = run.selectedItems.count
        }
    }

    func rankMemory(_ run: SelectionRun, scoreContext: ScoreContext) -> (relevance: Double, rest: Double) {
        let need = run.need, mandatoryIDs = run.mandatoryIDs, scores = run.scores, baseScores = run.baseScores
        let memoryKinds = Self.memoryKinds
        let rankedCandidates = run.eligible
            .filter { !mandatoryIDs.contains($0.draft.id) }
            .filter { !need.precoveredSourceIDs.contains($0.draft.sourceID) }
            .filter { relevance(of: scores[$0.draft.id]) >= configuration.minimumRelevance }
            .sorted { rankedBefore($0, $1, scores: scores) }
        run.rankedCandidates = rankedCandidates
        let memoryTouch = run.memoryTouch
        let relevanceByAtom = memoryTouch.relevance
        let smallMemoryPopulation = relevanceByAtom.count < 3
        let relevanceFloor = smallMemoryPopulation ? configuration.minimumRelevance : memoryStandout
        let restFloor = memoryStandout + 1
        func touched(_ atom: ContextStoredAtom) -> Bool {
            if let mark = configuration.memorySemanticFloor(forModel: need.queryEmbeddingModelID),
               let cosine = memoryTouch.cosines[atom.draft.id], cosine <= mark { return false }
            if let relevance = relevanceByAtom[atom.draft.id], relevance >= relevanceFloor { return true }
            guard let features = baseScores[atom.draft.id] else { return false }
            return features.messageCoverage >= 0.5 || (features.lexicalExact >= 1 && features.messageCoverage > 0)
        }
        let memoryCandidates = rankedCandidates.filter { memoryKinds.contains($0.draft.kind) }
        let flooredMemoryIDs = Set(memoryCandidates.filter { !touched($0) }.map(\.draft.id))
        run.flooredMemoryIDs = flooredMemoryIDs
        if let mark = configuration.memorySemanticFloor(forModel: need.queryEmbeddingModelID) {
            run.belowCosineFloorIDs = flooredMemoryIDs.filter { memoryTouch.cosines[$0].map { $0 <= mark } == true }
        }
        var memoryRecall: [ContextMemoryRecallScore] = []
        var memoryRank: [ContextAtomID: Double] = [:]
        for atom in memoryCandidates where !flooredMemoryIDs.contains(atom.draft.id) {
            let id = atom.draft.id
            guard !excludedMemoryIDs.contains(id) else { continue }
            let relevance = relevanceByAtom[id]
            let reachability = need.memoryReachability[id] ?? 1
            let recent = (need.servedTurnsAgo[id] ?? .max) < configuration.memoryRestTurns
            let rest = ambientRest?.weight(for: atom.draft) ?? (recent ? 1 : 0)
            let rested = rest > 0 && (relevance ?? -.infinity) < memoryStandout + rest
            var rank: Double?
            if !rested {
                let strength: Double
                if smallMemoryPopulation {
                    if let relevance, relevance > 0 {
                        strength = relevance
                    } else {
                        strength = configuration.minimumRelevance
                    }
                } else {
                    strength = max(relevance ?? 0, relevanceFloor)
                }
                rank = strength * reachability
                memoryRank[id] = rank
            }
            memoryRecall.append(ContextMemoryRecallScore(
                atomID: id, relevance: relevance, reachability: reachability, rested: rested, rank: rank,
                reading: memoryTouch.readings[id]
            ))
        }
        run.memoryRecall = memoryRecall
        run.memoryPicks = memoryCandidates.filter {
            memoryRank[$0.draft.id] != nil
        }.sorted {
            let left = memoryRank[$0.draft.id] ?? 0, right = memoryRank[$1.draft.id] ?? 0
            if left != right { return left > right }
            return $0.draft.id < $1.draft.id
        }

        run.effectiveMemoryRowLimit = {
            guard configuration.shortMessageMemoryRowCap > 0,
                  scoreContext.messageTokens.count
                    <= ContextSelectionConfiguration.shortMessageTokenCount else {
                return need.memoryAtomRowLimit
            }
            let short = configuration.shortMessageMemoryRowCap
            return min(need.memoryAtomRowLimit ?? short, short)
        }()
        return (relevanceFloor, restFloor)
    }

    func pack(_ run: SelectionRun) {
        let need = run.need, generation = run.generation, memoryKinds = Self.memoryKinds
        let rankedCandidates = run.rankedCandidates, memoryPicks = run.memoryPicks, flooredMemoryIDs = run.flooredMemoryIDs
        let effectiveMemoryRowLimit = run.effectiveMemoryRowLimit, lexicalIndex = run.lexicalIndex, baseScores = run.baseScores
        var selectedItems = run.selectedItems, selectedIDs = run.selectedIDs, selectionOrdinals = run.selectionOrdinals
        var scores = run.scores
        let boundedCandidates = Array(rankedCandidates.prefix(configuration.maximumCandidates))
        run.candidateIDs = Set(boundedCandidates.map(\.draft.id)).union(memoryPicks.map(\.draft.id))

        let admittedCandidates = boundedCandidates.filter {
            !flooredMemoryIDs.contains($0.draft.id) && !memoryKinds.contains($0.draft.kind)
        }
        var units = admittedCandidates.map {
            SelectionUnit(stableKey: "atom:\($0.draft.id.rawValue)", atoms: [$0])
        }
        var selectedDynamicCount = 0
        var usedCharacters = run.mandatoryCharacters
        var sourceCounts: [ContextSourceID: Int] = [:]
        var kindCounts: [ContextAtomKind: Int] = [:]
        let retoldMark = need.queryEmbeddingModelID.flatMap { configuration.memoryRetoldMarks[$0] }
        var chosenMemory = generation.atoms.filter { excludedMemoryIDs.contains($0.draft.id) && memoryKinds.contains($0.draft.kind) }
        for atom in memoryPicks where selectedDynamicCount < configuration.maximumDynamicAtoms {
            if let retoldMark, let embedding = atom.draft.embedding, let told = chosenMemory.first(where: { chosen in
                chosen.draft.embedding?.modelFingerprint == embedding.modelFingerprint
                    && VectorMath.cosine(embedding.values, chosen.draft.embedding?.values) >= retoldMark
            }) {
                run.retoldMemory[atom.draft.id] = told.draft.id
                continue
            }
            let unit = SelectionUnit(stableKey: "atom:\(atom.draft.id.rawValue)", atoms: [atom])
            guard quotaAllows(
                unit,
                sourceCounts: sourceCounts,
                kindCounts: kindCounts,
                memoryAtomRowLimit: effectiveMemoryRowLimit
            ), let item = plannedItems(
                for: unit,
                generationID: generation.generation.id,
                remainingCharacters: need.characterBudget - usedCharacters
            )?.first else { continue }
            selectedItems.append(item)
            chosenMemory.append(atom)
            selectedIDs.insert(item.pointer.atomID)
            selectionOrdinals[item.pointer.atomID] = selectedItems.count
            selectedDynamicCount += 1
            usedCharacters += item.characterCount
            sourceCounts[item.pointer.sourceID, default: 0] += 1
            kindCounts[item.pointer.kind, default: 0] += 1
        }
        let selectedTokenSets = selectedItems.map { Self.tokens($0.text) }
        var redundancyByAtom = Dictionary(admittedCandidates.map { atom in
            (
                atom.draft.id,
                maximumTokenSimilarity(
                    lexicalIndex[atom.draft.id]?.bodyTokens ?? [],
                    selectedTokenSets
                )
            )
        }, uniquingKeysWith: { first, _ in first })

        while !units.isEmpty && selectedDynamicCount < configuration.maximumDynamicAtoms {
            var reranked: [(unit: SelectionUnit, value: Double)] = []
            for unit in units {
                var total = 0.0
                for atom in unit.atoms {
                    guard let original = baseScores[atom.draft.id] else { continue }
                    let redundancy = redundancyByAtom[atom.draft.id] ?? 0
                    let diversity = diversityBonus(
                        for: atom,
                        sourceCounts: sourceCounts,
                        kindCounts: kindCounts
                    )
                    let value = original.total + diversity
                        - (configuration.weights.redundancyPenalty * redundancy)
                    var reranked = original
                    reranked.diversityBonus = diversity
                    reranked.redundancyPenalty = redundancy
                    reranked.total = value
                    scores[atom.draft.id] = reranked
                    total += value
                }
                reranked.append((unit, total / Double(max(1, unit.atoms.count))))
            }
            reranked.sort {
                if $0.value != $1.value { return $0.value > $1.value }
                return $0.unit.stableKey < $1.unit.stableKey
            }
            let remainingAtomSlots = configuration.maximumDynamicAtoms - selectedDynamicCount
            var examinedKeys = Set<String>()
            var selectedPlan: [ContextPacketItem]?
            for candidate in reranked where selectedPlan == nil {
                let unit = candidate.unit
                examinedKeys.insert(unit.stableKey)
                guard unit.atoms.count <= remainingAtomSlots,
                      quotaAllows(
                        unit,
                        sourceCounts: sourceCounts,
                        kindCounts: kindCounts,
                        memoryAtomRowLimit: effectiveMemoryRowLimit
                      ),
                      let planned = plannedItems(
                    for: unit,
                    generationID: generation.generation.id,
                    remainingCharacters: need.characterBudget - usedCharacters
                      ) else {
                    continue
                }
                selectedPlan = planned
                break
            }
            units.removeAll { examinedKeys.contains($0.stableKey) }
            guard let planned = selectedPlan else { break }

            for item in planned {
                selectedItems.append(item)
                selectedIDs.insert(item.pointer.atomID)
                selectedDynamicCount += 1
                usedCharacters += item.characterCount
                selectionOrdinals[item.pointer.atomID] = selectedItems.count
                sourceCounts[item.pointer.sourceID, default: 0] += 1
                kindCounts[item.pointer.kind, default: 0] += 1
                let selectedTokens = Self.tokens(item.text)
                for remainingUnit in units {
                    for remainingAtom in remainingUnit.atoms {
                        let atomID = remainingAtom.draft.id
                        let similarity = Self.jaccard(
                            lexicalIndex[atomID]?.bodyTokens ?? [],
                            selectedTokens
                        )
                        redundancyByAtom[atomID] = max(
                            redundancyByAtom[atomID] ?? 0,
                            similarity
                        )
                    }
                }
            }
        }
        run.selectedItems = selectedItems
        run.selectedIDs = selectedIDs
        run.selectionOrdinals = selectionOrdinals
        run.scores = scores
        run.usedCharacters = usedCharacters
    }

    func packet(_ run: SelectionRun, floors: (relevance: Double, rest: Double),
                sourceReadFailures: [ContextDegradedSourceNotice], selectionStarted: UInt64) -> ContextPacket {
        let need = run.need, generation = run.generation, selectedItems = run.selectedItems, mandatoryIDs = run.mandatoryIDs
        var pointers: [ContextAtomPointer] = []
        var published: Set<ContextAtomID> = []
        for item in selectedItems where item.isExpandable(thresholdChars: need.packetAtomExpandThresholdChars) {
            guard published.insert(item.pointer.atomID).inserted else { continue }
            pointers.append(item.pointer)
        }

        let storedDegraded = generation.sources.filter { $0.health == .degraded }.map {
            ContextDegradedSourceNotice(
                sourceID: $0.descriptor.id,
                reason: $0.lastError.map { "source unavailable; its retained atoms are withheld: \($0)" }
                    ?? "last known good source retained"
            )
        }.sorted { $0.sourceID < $1.sourceID }
        let degraded = Dictionary((storedDegraded + sourceReadFailures).map { ($0.sourceID, $0) },
            uniquingKeysWith: { _, current in current }).values.sorted { $0.sourceID < $1.sourceID }
        let budget = ContextBudgetUsage(
            characterLimit: need.characterBudget,
            usedCharacters: run.usedCharacters,
            mandatoryCharacters: run.mandatoryCharacters
        )
        let selectedIDList = selectedItems.map(\.pointer.atomID)
        let pointerIDList = pointers.map(\.atomID)
        let mandatoryIDList = mandatoryIDs.sorted()
        let coveredMandatory = mandatoryIDList.filter { run.selectedIDs.contains($0) }
        let scoreReceiptIDs = mandatoryIDs.union(run.candidateIDs)
        let scoreReceipts = run.scores.compactMap { atomID, features -> ContextCandidateScore? in
            guard scoreReceiptIDs.contains(atomID) else { return nil }
            return ContextCandidateScore(
                atomID: atomID,
                features: features,
                selectionOrdinal: run.selectionOrdinals[atomID]
            )
        }.sorted { $0.atomID < $1.atomID }
        let needFingerprint = need.deterministicFingerprint
        let receiptID = ContextStableID.digest(parts: [
            needFingerprint,
            String(generation.generation.id),
            generation.generation.sourceFingerprint,
        ] + selectedIDList.map(\.rawValue) + pointerIDList.map(\.rawValue))
        let measuredSelectionMicroseconds = Int((DispatchTime.now().uptimeNanoseconds &- selectionStarted) / 1_000)
        let receipt = ContextSelectionReceipt(
            id: receiptID,
            needFingerprint: needFingerprint,
            generationID: generation.generation.id,
            sourceFingerprint: generation.generation.sourceFingerprint,
            selectionTimeBucket: need.selectionTimeBucket,
            eligibility: run.decisions,
            candidateScores: scoreReceipts,
            selectedAtomIDs: selectedIDList,
            pointerAtomIDs: pointerIDList,
            mandatoryAtomIDs: mandatoryIDList,
            coveredMandatoryAtomIDs: coveredMandatory,
            mandatoryCoverage: mandatoryIDList.isEmpty
                ? 1
                : Double(coveredMandatory.count) / Double(mandatoryIDList.count),
            budget: budget,
            degradedSources: degraded,
            cacheState: need.cacheState,
            measuredSelectionMicroseconds: measuredSelectionMicroseconds,
            selectionLatencyProvenance: .monotonicClock,
            memoryPopulation: run.memoryTouch.looks,
            memoryRelevanceFloor: floors.relevance,
            memoryRestFloor: floors.rest,
            memoryFloorDroppedCount: run.flooredMemoryIDs.count,
            memoryRecall: run.memoryRecall.sorted { $0.atomID < $1.atomID },
            withheldAgreements: run.withheldAgreements,
            belowCosineFloorAtomIDs: run.belowCosineFloorIDs.sorted(),
            retoldMemory: run.retoldMemory
        )

        return ContextPacket(
            generationID: generation.generation.id,
            sourceFingerprint: generation.generation.sourceFingerprint,
            selectedItems: selectedItems,
            expandablePointers: Array(pointers),
            degradedSources: degraded,
            budget: budget,
            receipt: receipt
        )
    }
}


private extension ContextSelector {
    func eligibilityReason(
        for atom: ContextStoredAtom,
        generationID: Int64,
        source: ContextStoredSource?,
        need: NeedSignal,
        turnScope: ContextCorrectionScope.TurnScope,
        now: Date
    ) -> ContextEligibilityReason? {
        guard let source else { return .missingSource }
        let failure = Self.commonEligibilityFailure(for: atom, generationID: generationID, source: source, need: need, now: now)
        if let failure, failure.reason == .generationMismatch || failure.reason == .deleted { return failure.reason }
        if !ContextCorrectionScope.applies(atom.draft, in: turnScope) {
            return .outsideContextScope
        }
        return failure?.reason
    }

    func rankedBefore(
        _ lhs: ContextStoredAtom,
        _ rhs: ContextStoredAtom,
        scores: [ContextAtomID: ContextCandidateScoreFeatures]
    ) -> Bool {
        let left = scores[lhs.draft.id]?.total ?? -.infinity
        let right = scores[rhs.draft.id]?.total ?? -.infinity
        if left != right { return left > right }
        return lhs.draft.id < rhs.draft.id
    }

    func mandatoryOrder(_ lhs: ContextStoredAtom, _ rhs: ContextStoredAtom) -> Bool {
        let left = mandatoryKindRank(lhs.draft.kind)
        let right = mandatoryKindRank(rhs.draft.kind)
        if left != right { return left < right }
        return lhs.draft.id < rhs.draft.id
    }

    func mandatoryKindRank(_ kind: ContextAtomKind) -> Int {
        switch kind {
        case .identity: 0
        case .relationship: 1
        case .correction: 2
        case .runtimeTruth: 3
        default: 4
        }
    }

    func plannedItems(
        for unit: SelectionUnit,
        generationID: Int64,
        remainingCharacters: Int
    ) -> [ContextPacketItem]? {
        let bodyCount = unit.atoms.reduce(0) { $0 + $1.draft.body.count }
        if bodyCount <= remainingCharacters {
            return unit.atoms.map {
                ContextPacketItem(
                    atom: $0,
                    generationID: generationID,
                    text: $0.draft.body,
                    representation: .body,
                    mandatory: false
                )
            }
        }
        let summaries = unit.atoms.map { $0.draft.deterministicSummary?.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard summaries.allSatisfy({ !($0 ?? "").isEmpty }) else { return nil }
        let summaryCount = summaries.reduce(0) { $0 + ($1?.count ?? 0) }
        guard summaryCount <= remainingCharacters else { return nil }
        return zip(unit.atoms, summaries).map { atom, summary in
            ContextPacketItem(
                atom: atom,
                generationID: generationID,
                text: summary ?? "",
                representation: .deterministicSummary,
                mandatory: false
            )
        }
    }
}
