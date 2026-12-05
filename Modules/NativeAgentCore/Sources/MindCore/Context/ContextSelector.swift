import Foundation
import Dispatch
import HashTreeCollections
import NativeAgentCore
// Blueprint: | `ContextSelector.swift` | Deterministic direct context packet selection and receipt assembly |

public struct ContextSelector: Sendable {
    public static let memoryKinds: Set<ContextAtomKind> = [.memory, .correction]
    public let configuration = ContextSelectionConfiguration()
    /// Ambient moments require a higher standout bar than direct messages so incidental observations do not surface weak associations.
    public let memoryStandout: Double

    private let excludedMemoryIDs: Set<ContextAtomID>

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
        rankMemory(run, scoreContext: scoreContext)
        pack(run)
        let threshold = run.memoryTouch.relevance.count < 3 ? configuration.minimumRelevance : memoryStandout
        let seeds = run.selectedItems.compactMap { item -> ContextAtomID? in
            let id = item.pointer.atomID
            return !item.mandatory && (run.memoryTouch.relevance[id] ?? 0) >= threshold ? id : nil
        }
        return (packet(run, sourceReadFailures: sourceReadFailures, selectionStarted: selectionStarted), seeds, run.effectiveMemoryRowLimit)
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
    var lexicalIndex: [ContextAtomID: ContextSelectionIndexEntry] = [:]
    var scores: [ContextAtomID: ContextCandidateScoreFeatures] = [:]
    var baseScores: [ContextAtomID: ContextCandidateScoreFeatures] = [:]
    var rankedCandidates: [ContextStoredAtom] = []
    var memoryTouch: (relevance: [ContextAtomID: Double], cosines: [ContextAtomID: Double], looks: Int) = ([:], [:], 0)
    var flooredMemoryIDs: Set<ContextAtomID> = []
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
        var excludedIDs: [ContextAtomID] = []
        var eligible: [ContextStoredAtom] = []
        var mandatoryIDs = need.mandatoryAtomIDs
        let now = Date()
        let turnScope = ContextCorrectionScope.TurnScope(
            message: need.message,
            recentTurns: need.recentTurns,
            subjectEntities: need.extractedEntities
        )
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
        }
        run.decisions = decisions
        run.eligible = eligible

        // Always-atoms are mandatory only within this request's authorized source scope.
        mandatoryIDs.formUnion(eligible.lazy.filter {
            $0.draft.injectionPolicy == .always
                && !need.precoveredSourceIDs.contains($0.draft.sourceID)
        }.map(\.draft.id))
        run.mandatoryIDs = mandatoryIDs
        let eligibleIDs = Set(eligible.map(\.draft.id))
        let unavailableMandatory = mandatoryIDs.subtracting(eligibleIDs).sorted()
        guard unavailableMandatory.isEmpty else {
            throw ContextSelectionError.mandatoryUnavailable(unavailableMandatory)
        }

        // Budget expansion must not pay for a scoring pass it will discard.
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

    /// Scores every scorable atom once; `baseScores` keeps that pass while packing reranks `scores`.
    func scoreCandidates(_ run: SelectionRun) -> ScoreContext {
        let need = run.need, snapshot = run.snapshot, mandatoryIDs = run.mandatoryIDs
        // Precovered sources need eligibility receipts but no dynamic ranking work; explicit mandatory atoms remain scorable for complete receipts.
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
                                       memoryKinds: Self.memoryKinds)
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

    func rankMemory(_ run: SelectionRun, scoreContext: ScoreContext) {
        let need = run.need, mandatoryIDs = run.mandatoryIDs, scores = run.scores, baseScores = run.baseScores
        let memoryKinds = Self.memoryKinds
        let rankedCandidates = run.eligible
            .filter { !mandatoryIDs.contains($0.draft.id) }
            .filter { !need.precoveredSourceIDs.contains($0.draft.sourceID) }
            .filter { relevance(of: scores[$0.draft.id]) >= configuration.minimumRelevance }
            .sorted { rankedBefore($0, $1, scores: scores) }
        run.rankedCandidates = rankedCandidates
        // Touch gates memory admission; relevance × reachability ranks it. Recent service rests unless singled out; triggered scoped corrections remain
        // mandatory.
        let memoryTouch = run.memoryTouch
        let relevanceByAtom = memoryTouch.relevance
        let smallMemoryPopulation = relevanceByAtom.count < 3
        let relevanceFloor = memoryStandout
        let restFloor = memoryStandout + 1
        func touched(_ atom: ContextStoredAtom) -> Bool {
            if let mark = configuration.memorySemanticFloor(forModel: need.queryEmbeddingModelID),
               let cosine = memoryTouch.cosines[atom.draft.id], cosine <= mark { return false }
            // A relative floor is in standard deviations; a small population instead uses the ordinary model-scaled semantic contribution.
            let floor = smallMemoryPopulation ? configuration.minimumRelevance : relevanceFloor
            if let relevance = relevanceByAtom[atom.draft.id], relevance >= floor { return true }
            guard let features = baseScores[atom.draft.id] else { return false }
            return features.messageCoverage >= 0.5 || (features.lexicalExact >= 1 && features.messageCoverage > 0)
        }
        let memoryCandidates = rankedCandidates.filter { memoryKinds.contains($0.draft.kind) }
        let flooredMemoryIDs = Set(memoryCandidates.filter { !touched($0) }.map(\.draft.id))
        run.flooredMemoryIDs = flooredMemoryIDs
        var memoryRecall: [ContextMemoryRecallScore] = []
        var memoryRank: [ContextAtomID: Double] = [:]
        for atom in memoryCandidates where !flooredMemoryIDs.contains(atom.draft.id) {
            let id = atom.draft.id
            guard !excludedMemoryIDs.contains(id) else { continue }
            let relevance = relevanceByAtom[id]
            let reachability = need.memoryReachability[id] ?? 1
            let rested = (need.servedTurnsAgo[id].map { $0 < configuration.memoryRestTurns } ?? false)
                && (relevance ?? -.infinity) < restFloor
            memoryRecall.append(ContextMemoryRecallScore(
                atomID: id, relevance: relevance, reachability: reachability, rested: rested
            ))
            if !rested {
                let rank: Double
                if smallMemoryPopulation {
                    // Semantic scores use their own scale; a lexical-only touch still needs a positive rank when no semantic score exists.
                    if let relevance, relevance > 0 {
                        rank = relevance
                    } else {
                        rank = configuration.minimumRelevance
                    }
                } else {
                    rank = max(relevance ?? 0, relevanceFloor)
                }
                memoryRank[id] = rank * reachability
            }
        }
        run.memoryRecall = memoryRecall
        run.memoryPicks = memoryCandidates.filter {
            memoryRank[$0.draft.id] != nil
        }.sorted {
            let left = memoryRank[$0.draft.id] ?? 0, right = memoryRank[$1.draft.id] ?? 0
            if left != right { return left > right }
            return $0.draft.id < $1.draft.id
        }

        // Short messages narrow memory rows at the message-coverage damp's own threshold.
        run.effectiveMemoryRowLimit = {
            guard configuration.shortMessageMemoryRowCap > 0,
                  scoreContext.messageTokens.count
                    <= ContextSelectionConfiguration.shortMessageTokenCount else {
                return need.memoryAtomRowLimit
            }
            let short = configuration.shortMessageMemoryRowCap
            return min(need.memoryAtomRowLimit ?? short, short)
        }()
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
        // Reserve memory rows before ordinary selection so operations cannot crowd out what the message touched.
        for atom in memoryPicks where selectedDynamicCount < configuration.maximumDynamicAtoms {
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
            selectedIDs.insert(item.pointer.atomID)
            selectionOrdinals[item.pointer.atomID] = selectedItems.count
            selectedDynamicCount += 1
            usedCharacters += item.characterCount
            sourceCounts[item.pointer.sourceID, default: 0] += 1
            kindCounts[item.pointer.kind, default: 0] += 1
        }
        let selectedTokenSets = selectedItems.map { Self.tokens($0.text) }
        var redundancyByAtom = Dictionary(boundedCandidates.map { atom in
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
            // Rejected units change no ranking input; retain this order until a selection lands.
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

    func packet(_ run: SelectionRun, sourceReadFailures: [ContextDegradedSourceNotice], selectionStarted: UInt64) -> ContextPacket {
        let need = run.need, generation = run.generation, selectedItems = run.selectedItems, mandatoryIDs = run.mandatoryIDs
        // Summaries and renderer-truncated bodies retain a route to the full atom. This adds at most one pointer per bounded selected item.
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
            memoryFloorDroppedCount: run.flooredMemoryIDs.count,
            memoryRecall: run.memoryRecall.sorted { $0.atomID < $1.atomID }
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
