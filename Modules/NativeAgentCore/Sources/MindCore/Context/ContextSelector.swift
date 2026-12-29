import Foundation
import Dispatch
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `ContextSelector.swift` | Deterministic direct context packet selection over the mind table, the same weighing for what comes to mind mid-turn, and receipt assembly; a memory comes when it stands out past the best that chance gives, or by three deviations when it has served a near ask or shares two telling words with the message that opens the turn, and otherwise its place stays empty; a weaker incidental match passed over on a related ask leaves it empty |

public struct ContextSelector: Sendable {
    public static let memoryKinds: Set<ContextAtomKind> = [.memory, .correction]
    public let configuration = ContextSelectionConfiguration()
    public let memoryStandout: Double

    private let excludedMemoryIDs: Set<ContextAtomID>
    var standingLines: Set<String> = []
    var isOpening = true

    func alreadyStanding(_ atom: ContextAtomDraft) -> Bool {
        guard !standingLines.isEmpty else { return false }
        let text = MemoryDisplayText.attributed(Self.statement(of: atom), sources: ContextMemoryLead.untrustedSources(for: atom))
        return standingLines.contains(TextNormalization.lowercasedWithCollapsedWhitespace(text))
    }

    static func isLived(_ sourceID: ContextSourceID, in generation: ContextStoredGeneration) -> Bool {
        generation.sources(id: sourceID).contains { $0.descriptor.owner == "nativeagent.lived-moments" }
    }

    public init(memoryStandout: Double = ContextSelectionConfiguration.memoryStandoutDeviations, excludedMemoryIDs: Set<ContextAtomID> = []) {
        self.memoryStandout = memoryStandout
        self.excludedMemoryIDs = excludedMemoryIDs
    }

    func selectForTurn(_ need: NeedSignal, from generation: ContextStoredGeneration, pinnedTo snapshot: ContextGenerationSnapshot,
                       sourceReadFailures: [ContextDegradedSourceNotice]) throws -> (packet: ContextPacket, seeds: [ContextAtomID], places: Places) {
        let selectionStarted = DispatchTime.now().uptimeNanoseconds
        try validate(need, generation: generation, snapshot: snapshot)
        let run = ContextSelectionRun(need: need, generation: generation, table: snapshot.table)
        try requireMandatory(run, admit(run))
        let floor = weigh(run, best: measure(run))
        let places = pack(run)
        let seeds = run.selectedItems.compactMap { item -> ContextAtomID? in
            let id = item.pointer.atomID
            guard !item.mandatory, let row = run.table.row(of: id) else { return nil }
            return run.table[row].isMemory ? id : nil
        }
        let selected = packet(run, relevanceFloor: floor, sourceReadFailures: sourceReadFailures, selectionStarted: selectionStarted)
        return (selected, seeds, places)
    }

    func measureRecall(_ need: NeedSignal, from generation: ContextStoredGeneration, pinnedTo snapshot: ContextGenerationSnapshot,
                       standing: [Bool]) throws -> (run: ContextSelectionRun, best: [Double]) {
        try validate(need, generation: generation, snapshot: snapshot)
        let run = ContextSelectionRun(need: need, generation: generation, table: snapshot.table)
        let now = Date()
        for row in run.table.order where standing[row] {
            let facts = run.table[row], freshness = facts.atom.draft.freshness
            run.eligible[row] = freshness.startsAt.map { $0 <= now } != false && !freshness.isExpired(at: now)
                && facts.occasion.applies(facts.atom.draft, in: run.scope)
        }
        try requireMandatory(run, [])
        return (run, measure(run))
    }

    func weigh(_ run: ContextSelectionRun, best: [Double]) -> Double {
        scoreCandidates(run, best: best)
        seedMandatory(run)
        return rankMemory(run)
    }

    static func degradedSources(in generation: ContextStoredGeneration, readFailures: [ContextDegradedSourceNotice]) -> [ContextDegradedSourceNotice] {
        let stored = generation.degradedCount == 0 ? [] : generation.sources.filter { $0.health == .degraded }.map {
            ContextDegradedSourceNotice(
                sourceID: $0.descriptor.id,
                reason: $0.lastError.map { "source unavailable; its retained atoms are withheld: \($0)" }
                    ?? "last known good source retained"
            )
        }
        return Dictionary((stored + readFailures).map { ($0.sourceID, $0) },
            uniquingKeysWith: { _, current in current }).values.sorted { $0.sourceID < $1.sourceID }
    }
}

private extension ContextSelector {
    func validate(_ need: NeedSignal, generation: ContextStoredGeneration, snapshot: ContextGenerationSnapshot) throws {
        guard need.characterBudget > 0 else { throw ContextSelectionError.invalidCharacterBudget }
        if let requested = need.availableGenerationID, requested != generation.generation.id {
            throw ContextSelectionError.requestedGenerationMismatch(
                requested: requested,
                actual: generation.generation.id
            )
        }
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

    func admit(_ run: ContextSelectionRun) -> Set<ContextAtomID> {
        let need = run.need, generation = run.generation, table = run.table, now = Date()
        var mandatoryIDs = need.mandatoryAtomIDs
        run.decisions.reserveCapacity(table.count)
        for row in table.order {
            let facts = table[row], id = facts.atom.draft.id
            let reason = eligibilityReason(
                for: facts,
                generationID: generation.generation.id,
                source: generation.sources(id: facts.atom.draft.sourceID).first,
                need: need, scope: run.scope, now: now
            )
            run.decisions.append(ContextEligibilityDecision(atomID: id, eligible: reason == nil, exclusionReason: reason))
            guard let reason else {
                run.eligible[row] = true
                continue
            }
            if reason == .notYetValid || reason == .expired { mandatoryIDs.remove(id) }
            if yields(facts, need) {
                mandatoryIDs.remove(id)
                run.withheldAgreements[id] = reason.rawValue
            }
        }
        return mandatoryIDs
    }

    func requireMandatory(_ run: ContextSelectionRun, _ admitted: Set<ContextAtomID>) throws {
        let need = run.need, table = run.table
        var mandatoryIDs = admitted
        for row in table.order where run.eligible[row] {
            let draft = table[row].atom.draft
            if draft.injectionPolicy == .always, !need.precoveredSourceIDs.contains(draft.sourceID) { mandatoryIDs.insert(draft.id) }
        }
        let rows = mandatoryIDs.compactMap(table.row(of:))
        var room = max(0, min(need.characterBudget, need.mandatoryCharacterBudget) - rows
            .filter { !yields(table[$0], need) }.reduce(0) { $0 + table[$1].bodyCount }) / 2
        var kept = 0
        let agreements = rows.filter { yields(table[$0], need) }.sorted { newer(run.atom($0).draft, run.atom($1).draft) }
        for row in agreements {
            let overLimit = kept >= configuration.maximumAtoms(forKind: .memory)
            if !overLimit, table[row].bodyCount <= room {
                kept += 1
                room -= table[row].bodyCount
                continue
            }
            mandatoryIDs.remove(run.id(row))
            run.withheldAgreements[run.id(row)] = overLimit ? "over_limit" : "over_budget"
        }
        run.mandatoryIDs = mandatoryIDs
        let unavailableMandatory = mandatoryIDs.filter { id in table.row(of: id).map { run.eligible[$0] } != true }.sorted()
        guard unavailableMandatory.isEmpty else {
            throw ContextSelectionError.mandatoryUnavailable(unavailableMandatory)
        }
        for id in run.withheldAgreements.keys {
            if let row = table.row(of: id) { run.eligible[row] = false }
        }

        run.mandatoryRows = mandatoryIDs.compactMap(table.row(of:))
        run.mandatoryCharacters = run.mandatoryRows.reduce(0) { $0 + table[$1].bodyCount }
        let mandatoryLimit = min(need.characterBudget, need.mandatoryCharacterBudget)
        guard run.mandatoryCharacters <= mandatoryLimit else {
            throw ContextSelectionError.mandatoryBudgetExceeded(
                required: run.mandatoryCharacters,
                limit: mandatoryLimit
            )
        }
    }

    func yields(_ facts: ContextMindTable.Row, _ need: NeedSignal) -> Bool {
        facts.atom.draft.kind == .memory && facts.occasion.isStandingAgreement && need.mandatoryAtomIDs.contains(facts.atom.draft.id)
    }

    func measure(_ run: ContextSelectionRun) -> [Double] {
        let need = run.need, table = run.table
        for row in table.order where run.eligible[row] {
            let draft = table[row].atom.draft
            if need.precoveredSourceIDs.contains(draft.sourceID), !run.mandatoryIDs.contains(draft.id) { continue }
            run.scorable[row] = true
        }
        return semanticScores(table, scorable: run.scorable, need: need, touch: &run.touch)
    }

    func scoreCandidates(_ run: ContextSelectionRun, best: [Double]) {
        let need = run.need, table = run.table
        let asked = AskedWords(need, in: table, scorable: run.scorable)
        run.scores = [ContextCandidateScoreFeatures?](repeating: nil, count: table.slots)
        for row in table.order where run.scorable[row] {
            run.scores[row] = score(row, in: table, need: need, asked: asked, semantic: best[row])
        }
    }

    func seedMandatory(_ run: ContextSelectionRun) {
        for row in run.mandatoryRows.sorted(by: { mandatoryOrder(run.atom($0), run.atom($1)) }) {
            let atom = run.atom(row)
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

    func comparisonRevision(_ draft: ContextAtomDraft, in generation: ContextStoredGeneration) -> String? {
        guard Self.isLived(draft.sourceID, in: generation) else { return draft.sourceHash }
        guard draft.entities.count == 1, let origin = draft.entities.first, !origin.id.isEmpty else { return nil }
        return ContextStableID.digest(parts: [
            RecalledMemory.revision(of: draft), origin.kind, origin.id,
            String(draft.freshness.updatedAt.timeIntervalSince1970.bitPattern),
            String(draft.activation.bitPattern), draft.embedding?.modelFingerprint ?? ""
        ])
    }

    func rankMemory(_ run: ContextSelectionRun) -> Double {
        let need = run.need, table = run.table, touch = run.touch
        let mandatory = Set(run.mandatoryRows)
        var ranked: [(row: Int, total: Double)] = []
        for row in table.order where run.scorable[row] && !mandatory.contains(row) {
            guard let features = run.scores[row], relevance(of: features) >= configuration.minimumRelevance
                    || table[row].isMemory && need.servedAhead[run.id(row)] != nil else { continue }
            ranked.append((row, features.total))
        }
        ranked.sort { $0.total != $1.total ? $0.total > $1.total : table.precedes($0.row, $1.row) }
        run.rankedRows = ranked.map(\.row)
        let few = !VectorMath.isCrowd(touch.weighed)
        let relevanceFloor = few ? configuration.minimumRelevance : max(memoryStandout, VectorMath.bestOfChance(among: touch.weighed))
        let knownFloor = min(relevanceFloor, ContextSelectionConfiguration.ambientStandoutDeviations)
        let mark = nearMark(among: touch.weighed, model: need.queryEmbeddingModelID)
        var picks: [(row: Int, rank: Double)] = []
        for row in run.rankedRows where table[row].isMemory {
            let atom = run.atom(row), id = atom.draft.id
            let served = need.servedAhead[id]
            let isKnown = served != nil || isOpening && touch.topical[row]
            guard !isFar(row, in: touch, past: mark), let relevance = touch.relevance[row], relevance >= (isKnown ? knownFloor : relevanceFloor) else {
                run.flooredCount += 1
                continue
            }
            guard !excludedMemoryIDs.contains(id) else { continue }
            let reachability = need.memoryReachability[id] ?? MemoryStrength.unusedReachability
            let comparison: String? = {
                guard need.passedReadings != nil, atom.draft.kind == .memory, atom.draft.injectionPolicy == .adaptive,
                      !table[row].occasion.isStandingAgreement, served == nil,
                      touch.cosines[row] != nil, let epoch = need.queryEmbeddingModelFingerprint,
                      relevance.isFinite, let revision = comparisonRevision(atom.draft, in: run.generation) else { return nil }
                let passage = touch.passages[row]
                return ContextStableID.digest(parts: [id.rawValue, revision, epoch,
                    few ? "absolute" : mark == nil ? "near" : "apart",
                    passage.map(String.init) ?? "whole", passage.flatMap { atom.draft.passages?[$0].text } ?? ""])
            }()
            let passed = alreadyStanding(atom.draft)
            var rank: Double?
            if !passed {
                let strength = (relevance + (served ?? 0)) * reachability
                rank = strength
                picks.append((row, strength))
            }
            let weaker = comparison.flatMap { need.passedReadings?[$0] }.map { $0 > relevance } == true
            var score = ContextMemoryRecallScore(atomID: id, relevance: relevance, reachability: reachability, served: served,
                passed: passed || weaker, rank: rank)
            score.comparison = comparison
            run.memoryRecall.append(score)
        }
        run.memoryPicks = picks.sorted { $0.rank != $1.rank ? $0.rank > $1.rank : table.precedes($0.row, $1.row) }.map(\.row)

        return relevanceFloor
    }
}

extension ContextSelector {
    @discardableResult
    func pack(_ run: ContextSelectionRun) -> Places {
        let need = run.need, table = run.table, generationID = run.generation.generation.id
        let limit = min(need.memoryAtomRowLimit ?? Int.max, configuration.maximumAtoms(forKind: .memory))
        var places = Places(remaining: configuration.maximumDynamicAtoms, memoryLimit: limit)
        for row in run.mandatoryRows where Self.memoryKinds.contains(run.atom(row).draft.kind) { places.kindCounts[.memory, default: 0] += 1 }
        let bounded = run.rankedRows.prefix(configuration.maximumCandidates)
        run.candidateRows = Set(bounded).union(run.memoryPicks)
        let admitted = bounded.filter { !table[$0].isMemory }
        var remaining = admitted
        var usedCharacters = run.mandatoryCharacters
        func took(_ item: ContextPacketItem) {
            run.selectedItems.append(item)
            run.selectedIDs.insert(item.pointer.atomID)
            run.selectionOrdinals[item.pointer.atomID] = run.selectedItems.count
        }
        let closeMark = need.queryEmbeddingModelID.flatMap { configuration.memoryRetoldMarks[$0] }
        func words(_ row: Int) -> String { MemoryStorage.sameWordsKey(Self.statement(of: run.atom(row).draft)) }
        var held: Set<String> = run.memoryPicks.isEmpty ? [] : Set((excludedMemoryIDs.compactMap(table.row(of:)) + run.mandatoryRows)
            .filter { table[$0].isMemory }.map(words))
        let aside = Set(run.memoryRecall.lazy.filter(\.passed).map(\.atomID))
        var groups: [(atom: ContextStoredAtom, items: [ContextPacketItem], more: Int)] = []
        for row in run.memoryPicks {
            let key = words(row), atom = run.atom(row)
            guard !held.contains(key) else { continue }
            let near = groups.firstIndex { Self.close(atom, $0.atom, mark: closeMark) }
            if let near, groups[near].items.count(where: { !aside.contains($0.pointer.atomID) }) >= (isOpening ? 1 : configuration.maximumTellings) {
                held.insert(key)
                if !aside.contains(atom.draft.id) { groups[near].more += 1 }
                continue
            }
            guard near != nil || quotaAllows(atom, in: places),
                  let item = plannedMemory(atom, passage: run.touch.passages[row], closeTo: near.map { groups[$0].atom.draft.id },
                                           generationID: generationID, remainingCharacters: need.characterBudget - usedCharacters) else { continue }
            held.insert(key)
            usedCharacters += item.characterCount
            if let near {
                groups[near].items.append(item)
                continue
            }
            groups.append((atom, [item], 0))
            places.take(item.pointer)
        }
        var saved = 0
        for group in groups {
            var told = ContextPacket.survivors(group.items, excluding: aside)
            saved += group.items.reduce(0) { $0 + $1.characterCount } - told.reduce(0) { $0 + $1.characterCount }
            if !told.isEmpty, group.more > 0 { told[told.count - 1].moreLikeIt = group.more }
            for item in told { took(item) }
        }
        let said = Dictionary(uniqueKeysWithValues: admitted.map { ($0, table.said(table[$0].bodyWords)) })
        let shown = remaining.isEmpty ? [] : run.selectedItems.map { table.said(Self.tokens($0.text)) }
        var redundancy = said.mapValues { said in shown.reduce(0) { max($0, said.sameness(as: $1)) } }

        while !remaining.isEmpty && places.remaining > 0 {
            var reranked: [(row: Int, value: Double)] = []
            for row in remaining {
                guard let original = run.scores[row] else { continue }
                let repeated = redundancy[row] ?? 0
                let diversity = diversityBonus(for: run.atom(row), sourceCounts: places.sourceCounts, kindCounts: places.kindCounts)
                var features = original
                features.diversityBonus = diversity
                features.redundancyPenalty = repeated
                features.total = original.total + diversity
                    - (configuration.weights.redundancyPenalty * repeated)
                run.reranked[row] = features
                reranked.append((row, features.total))
            }
            reranked.sort {
                if $0.value != $1.value { return $0.value > $1.value }
                return run.id($0.row).rawValue < run.id($1.row).rawValue
            }
            var examined = Set<Int>()
            var selected: ContextPacketItem?
            for candidate in reranked {
                examined.insert(candidate.row)
                let atom = run.atom(candidate.row)
                guard quotaAllows(atom, in: places),
                      let item = plannedItem(for: atom, generationID: generationID,
                                             remainingCharacters: need.characterBudget - usedCharacters) else { continue }
                selected = item
                break
            }
            remaining.removeAll { examined.contains($0) }
            guard let item = selected else { break }
            took(item)
            places.take(item.pointer)
            usedCharacters += item.characterCount
            let taken = table.said(Self.tokens(item.text))
            for row in remaining {
                redundancy[row] = max(redundancy[row] ?? 0, said[row]?.sameness(as: taken) ?? 0)
            }
        }
        run.usedCharacters = usedCharacters - saved
        return places
    }
}

private extension ContextSelector {
    func packet(_ run: ContextSelectionRun, relevanceFloor: Double,
                sourceReadFailures: [ContextDegradedSourceNotice], selectionStarted: UInt64) -> ContextPacket {
        let need = run.need, generation = run.generation, selectedItems = run.selectedItems, mandatoryIDs = run.mandatoryIDs
        var pointers: [ContextAtomPointer] = []
        var published: Set<ContextAtomID> = []
        for item in selectedItems where item.isExpandable(thresholdChars: need.packetAtomExpandThresholdChars) {
            guard published.insert(item.pointer.atomID).inserted else { continue }
            pointers.append(item.pointer)
        }

        let degraded = Self.degradedSources(in: generation, readFailures: sourceReadFailures)
        let budget = ContextBudgetUsage(
            characterLimit: need.characterBudget,
            usedCharacters: run.usedCharacters,
            mandatoryCharacters: run.mandatoryCharacters
        )
        let selectedIDList = selectedItems.map(\.pointer.atomID)
        let pointerIDList = pointers.map(\.atomID)
        let mandatoryIDList = mandatoryIDs.sorted()
        let coveredMandatory = mandatoryIDList.filter { run.selectedIDs.contains($0) }
        let scoreReceipts = run.candidateRows.union(run.mandatoryRows).compactMap { row -> ContextCandidateScore? in
            guard let features = run.reranked[row] ?? run.scores[row] else { return nil }
            return ContextCandidateScore(
                atomID: run.id(row),
                features: features,
                selectionOrdinal: run.selectionOrdinals[run.id(row)]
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
            memoryPopulation: run.touch.looks,
            memoryRelevanceFloor: relevanceFloor,
            memoryFloorDroppedCount: run.flooredCount,
            memoryRecall: run.memoryRecall.sorted { $0.atomID < $1.atomID },
            withheldAgreements: run.withheldAgreements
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

    func eligibilityReason(
        for facts: ContextMindTable.Row,
        generationID: Int64,
        source: ContextStoredSource?,
        need: NeedSignal,
        scope: ContextCorrectionScope.TurnScope,
        now: Date
    ) -> ContextEligibilityReason? {
        guard let source else { return .missingSource }
        let atom = facts.atom
        let failure = Self.commonEligibilityFailure(for: atom, generationID: generationID, source: source, need: need, now: now)
        if let failure, failure.reason == .generationMismatch || failure.reason == .deleted { return failure.reason }
        if !facts.occasion.applies(atom.draft, in: scope) {
            return .outsideContextScope
        }
        if failure == nil, atom.draft.injectionPolicy == .withAct, !need.mandatoryAtomIDs.contains(atom.draft.id) { return .comesWithAct }
        return failure?.reason
    }

    func newer(_ left: ContextAtomDraft, _ right: ContextAtomDraft) -> Bool {
        (left.freshness.updatedAt, left.id) > (right.freshness.updatedAt, right.id)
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
}

extension ContextSelector {
    func plannedItem(for atom: ContextStoredAtom, generationID: Int64, remainingCharacters: Int) -> ContextPacketItem? {
        if atom.draft.body.count <= remainingCharacters {
            return ContextPacketItem(atom: atom, generationID: generationID, text: atom.draft.body, representation: .body, mandatory: false)
        }
        guard let summary = atom.draft.deterministicSummary?.trimmingCharacters(in: .whitespacesAndNewlines),
              !summary.isEmpty, summary.count <= remainingCharacters else { return nil }
        return ContextPacketItem(atom: atom, generationID: generationID, text: summary, representation: .deterministicSummary, mandatory: false)
    }
}
