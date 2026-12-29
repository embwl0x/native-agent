import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `CognitiveSubstrate+CaresMind.swift` | Care pressure, vector reuse by source and epoch, stories for attention and recall, what a thought saw and what can take a free hour |

extension CognitiveSubstrate {
    package func considered(_ look: CognitiveCare.Look, epoch: UInt64) async throws {
        await waitForMaintenanceTransition()
        guard configuration.enabled, !forgettingInFlight, epoch == mindEpoch else { return }
        try await settleCares(at: dependencies.now()) { cares, _ in
            guard let id = CognitiveCare.survivorID(for: look.care, among: cares), var care = cares[id], care.fadedAt == nil,
                  id == look.care || (look.again != nil && look.again == care.again) else { return [] }
            let now = care.look
            let seen = CognitiveCare.Look(care: care.id,
                evidence: now.evidence.intersection(look.evidence.union(care.lastLook?.evidence ?? [])),
                interests: now.interests.intersection(look.interests.union(care.lastLook?.interests ?? [])))
            let spent = look.again != nil && look.again == care.again
            guard spent || seen != care.lastLook && (!seen.evidence.isEmpty || !seen.interests.isEmpty) else { return [] }
            if spent { care.again = nil }
            care.lastLook = seen
            cares[care.id] = care
            return [care.id]
        }
    }

    public static let careReleasePressure = 0.35
    static let inwardCareMove = 0.2
    static let dateLedgerCapacity = 16

    public static func carePressure(_ care: CognitiveCare, at now: Date) -> Double {
        care.pressure(at: now)
    }

    public func caresPressing(for speaker: String?, at now: Date) -> [(care: CognitiveCare, pressure: Double)] {
        guard configuration.enabled else { return [] }
        return Self.caresPressing(among: Array(cares.values),
            for: speaker.map { CognitiveCareProvenance.personKey($0, aliases: carePersonAliases) }
                .flatMap { carePeopleReadFailure == nil || CognitiveCareProvenance.independentPersonKey($0) ? $0 : nil }, at: now)
    }

    private static func caresPressing(among candidates: [CognitiveCare], for speaker: String?, at now: Date)
        -> [(care: CognitiveCare, pressure: Double)] {
        let key = speaker.map(CognitiveCareProvenance.personKey)
        return candidates
            .filter { $0.fadedAt == nil && ($0.with.isEmpty || key.map($0.with.contains) == true) }
            .map { ($0, Self.carePressure($0, at: now)) }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.updatedAt > $1.0.updatedAt }
    }

    package struct HeardVector: Sendable {
        let words: String
        let mind: UInt64
        let epoch: String
        let vector: [Float]
    }

    func careCosines(to text: String, among candidates: [CognitiveCare], turn: Turn?,
                     heard: (HeardVector) -> Void = { _ in }) async throws -> [UUID: Double]? {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, !candidates.isEmpty else { return [:] }
        let mind = mindEpoch
        guard let lookup = try await careVectorLookup(queries: [query], among: candidates, turn: turn),
              let queryVector = lookup.queries[query] else { return nil }
        if mind == mindEpoch, !forgettingInFlight {
            heard(HeardVector(words: query, mind: mind, epoch: lookup.epoch, vector: queryVector))
        }
        let comparison = VectorMath.CosineQuery(queryVector)
        return lookup.cares.mapValues { comparison.score($0) }
    }

    func careVectorLookup(queries: [String], standing: [String] = [], among candidates: [CognitiveCare], falsifiers: [UUID: String] = [:],
                          turn: Turn?, heard: HeardVector? = nil) async throws
        -> (epoch: String, queries: [String: [Float]], cares: [UUID: [Float]], falsifiers: [UUID: [Float]])? {
        var selected: [UUID: [Float]] = [:]
        var stale: [(id: UUID, source: CareEmbeddingSource)] = []
        var staleEpochs: Set<String> = []
        let epoch = mindEpoch
        let embeddingEpoch = try await dependencies.embeddingEpoch()
        for care in candidates {
            let source = Self.careEmbeddingSource(care)
            let prior = careVectors[care.id]
            if let prior, prior.epoch == embeddingEpoch, prior.source.matches(source) {
                selected[care.id] = prior.vector
                continue
            }
            stale.append((care.id, source))
            if let prior { staleEpochs.insert(prior.epoch) }
        }
        var selectedFalsifiers: [UUID: [Float]] = [:]
        let staleFalsifiers = falsifiers.filter { id, text in
            if let embeddingEpoch, let cached = falsifierVectors[id], cached.epoch == embeddingEpoch, cached.text == text {
                selectedFalsifiers[id] = cached.vector
                return false
            }
            return true
        }
        let standing = Set(standing)
        var heldConditions: [String: [Float]] = [:]
        for text in standing {
            if let embeddingEpoch, let cached = conditionVectors[text], cached.epoch == embeddingEpoch { heldConditions[text] = cached.vector }
        }
        let staleConditions = standing.filter { heldConditions[$0] == nil }
        var pending = Set(queries).union(staleConditions).union(staleFalsifiers.values)
        let reuse = heard.flatMap { prior in
            epoch == mindEpoch && !forgettingInFlight && prior.mind == epoch && prior.epoch == embeddingEpoch
                && queries.contains(where: { $0.utf8.elementsEqual(prior.words.utf8) }) ? prior : nil
        }
        if let reuse { pending.remove(reuse.words) }
        let queries = pending.sorted()
        let batch: CognitiveEmbeddingBatch
        if let embeddingEpoch, queries.isEmpty, stale.isEmpty {
            batch = CognitiveEmbeddingBatch(epoch: embeddingEpoch, vectors: [])
        } else {
            guard let fresh = try await dependencies.embedTexts(queries + stale.map(\.source.text)) else { return nil }
            batch = fresh
        }
        if let embeddingEpoch, batch.epoch != embeddingEpoch {
            throw CognitiveCareNotSaved(detail: "The resident embedding epoch changed during care lookup; these vectors cannot be compared.")
        }
        let vectors = batch.vectors
        guard vectors.count == stale.count + queries.count else {
            throw CognitiveCareNotSaved(detail: """
                The resident embedder returned the wrong number of vectors; repair the embedding owner before interpreting cares.
                """)
        }
        if !stale.isEmpty {
            for (care, vector) in zip(stale, vectors.dropFirst(queries.count)) {
                selected[care.id] = vector
                if !forgettingInFlight, mindEpoch == epoch {
                    careVectors[care.id] = (care.source, batch.epoch, vector)
                }
            }
            TurnTraceBus.fireFromContext(kind: "care.vector_lookup", payload: .object([
                "embeddingEpoch": .string(batch.epoch),
                "reused": .int(Int64(candidates.count - stale.count)),
                "recomputed": .int(Int64(stale.count)),
                "heardReused": .bool(reuse != nil),
                "invalidatedEpochs": .array(staleEpochs.filter { $0 != batch.epoch }.sorted().map { .string($0) }),
            ]), turn: turn)
        }
        var words = Dictionary(uniqueKeysWithValues: zip(queries, vectors))
        if let reuse { words[reuse.words] = reuse.vector }
        if !standing.isEmpty, !forgettingInFlight, mindEpoch == epoch {
            conditionVectors = conditionVectors.filter { standing.contains($0.key) }
            for text in staleConditions { conditionVectors[text] = words[text].map { (batch.epoch, $0) } }
        }
        words.merge(heldConditions) { fresh, _ in fresh }
        for (id, text) in staleFalsifiers {
            guard let vector = words[text] else { throw CognitiveCareNotSaved(detail: "The embedding batch is missing a stance's words.") }
            selectedFalsifiers[id] = vector
            if !forgettingInFlight, mindEpoch == epoch { falsifierVectors[id] = (text, batch.epoch, vector) }
        }
        return (batch.epoch, words, selected, selectedFalsifiers)
    }

    static func careMeaningStanding(_ cosines: [UUID: Double], among inventory: [CognitiveCare])
        -> [(care: CognitiveCare, deviation: Double)] {
        let scored = inventory.compactMap { care in cosines[care.id].map { (care, $0) } }
        let standing = VectorMath.standout(scored.map { $0.1 })
        return scored.indices.compactMap { index in
            guard let deviation = standing[index],
                  deviation >= ContextSelectionConfiguration.memoryStandoutDeviations else { return nil }
            return (care: scored[index].0, deviation: deviation)
        }.sorted { $0.deviation != $1.deviation ? $0.deviation > $1.deviation : $0.care.id.uuidString < $1.care.id.uuidString }
    }

    static func caresStandingOut(_ cosines: [UUID: Double], among candidates: [CognitiveCare],
                                 eligible: (CognitiveCare) -> Bool = { _ in true })
        -> [(care: CognitiveCare, cosine: Double)] {
        let values = candidates.compactMap { care in cosines[care.id].map { (care: care, cosine: $0) } }
        return standingOut(values.map(\.cosine)).compactMap { index in
            eligible(values[index].care) ? values[index] : nil
        }
    }

    private static func standingOut(_ cosines: [Double]) -> [Int] {
        let bar = VectorMath.chanceBar(among: cosines.count)
        let standing = VectorMath.standout(cosines)
        return cosines.indices.filter { standing[$0].map { $0 >= bar } ?? false }
            .sorted { cosines[$0] > cosines[$1] }
    }

    static func boundDateLedger(_ ledger: inout [String: Date]) {
        guard ledger.count > dateLedgerCapacity else { return }
        for key in ledger.sorted(by: { $0.value < $1.value }).prefix(ledger.count - dateLedgerCapacity).map(\.key) {
            ledger.removeValue(forKey: key)
        }
    }


    public func careStories() -> [CognitiveCare]? {
        configuration.enabled ? Array(cares.values) : nil
    }

    public func livedCares() -> [CognitiveCare]? {
        guard configuration.enabled, persistenceRestored || !configuration.persistenceEnabled else { return nil }
        return cares.values.filter { $0.fadedAt == nil && $0.mergedInto == nil && CognitiveCare.survivorID(for: $0.id, among: cares) == $0.id }
    }

    package func foldProject(_ handle: String, on ids: [UUID], opening: String, answer: String, note: String, pointer: String,
                             at: Date, epoch: UInt64) async throws -> Bool {
        await waitForMaintenanceTransition()
        guard configuration.enabled, epoch == mindEpoch else { return false }
        var moment = CognitiveCare.Moment(at: at, moved: 0, by: .agent, felt: "", note: note, source: "exchange:" + answer)
        moment.project = .init(handle: handle, opening: opening, pointer: pointer)
        let changed = try await settleCares(at: dependencies.now()) { cares, _ in
            let survivors = Set(ids.compactMap { CognitiveCare.survivorID(for: $0, among: cares) })
            var saved: [UUID] = []
            for id in survivors {
                guard var care = cares[id], care.fadedAt == nil,
                      !care.story.contains(where: { $0.project?.handle == handle }) else { continue }
                care.record(moment)
                cares[id] = care
                saved.append(id)
            }
            return saved
        }
        return !changed.isEmpty
    }

    func foldCareWake(_ context: AfterTurnContext, judgments: [CognitiveCareJudgment], untrusted: [String]?,
                      stamp: CognitiveFoldStamp, momentID: String) async throws {
        await waitForMaintenanceTransition()
        guard configuration.enabled, context.mindEpoch == mindEpoch, untrusted?.isEmpty == true else { return }
        let event = context.event
        let source = "exchange:\(event.sessionId ?? "")/\(event.metadata["messageId"]?.stringValue ?? event.subject.id)"
        let ids = Set(context.careWakes.compactMap { CognitiveCare.survivorID(for: $0.careID, among: cares) })
        let admitted = judgments.filter { judgment in
            guard judgment.by.current == .agent, case .existing(let id) = judgment.target,
                  let survivor = CognitiveCare.survivorID(for: id, among: cares), ids.contains(survivor),
                  let care = cares[survivor] else { return false }
            return stamp.applied(legacy: care.lived, receipts: care.foldReceipts) || !care.story.contains { $0.source == source }
        }
        let provenance = CognitiveCareProvenance(speaker: "self", trusted: true, appAuthored: true, source: source, at: event.occurredAt)
        _ = try await applyCareJudgments(admitted, provenance: provenance,
            generation: caringAppraisalGeneration, stamp: stamp, momentID: momentID)
    }


    public func feelRhythmBreak(_ event: CognitiveEvent) async throws -> Bool? {
        guard event.subject.type == "person_rhythm", event.kind == .organismResolutionFelt else { return false }
        guard configuration.enabled else { return nil }
        let epoch = mindEpoch
        let admitted = await ingestResident(event)
        try requireMindEpoch(epoch)
        guard configuration.enabled, admitted.semanticMetadata["appraisalDisabled"] != .bool(true) else { return nil }
        if case .string(let why)? = admitted.semanticMetadata["appraisalUnavailable"] {
            throw CognitiveCareNotSaved(detail: "The break could not be appraised: " + why)
        }
        guard admitted.accepted || field.hasSeenEvent(event) else { return false }
        await waitForMaintenanceTransition()
        try requireMindEpoch(epoch)
        guard configuration.enabled else { return nil }
        if let kept = cares.values.first(where: { $0.story.contains(where: { $0.source == event.id }) }) {
            try await saveCares([kept.id], at: dependencies.now())
            return true
        }
        let touched = try await appraisalCares(in: event.summary, requiresEmbedding: true)
        try requireMindEpoch(epoch)
        guard configuration.enabled else { return nil }
        guard let target = touched.first, cares[target.id]?.fadedAt == nil else { return true }
        let judgment = CognitiveCareJudgment(target: .existing(target.id), moved: 0, by: .agent,
                                             felt: "noticed", note: event.summary)
        let provenance = CognitiveCareProvenance(speaker: CognitiveCare.ownerKey, trusted: true,
            appAuthored: true, source: event.id, at: event.occurredAt)
        let saved = try await applyCareJudgments([judgment], provenance: provenance, generation: caringAppraisalGeneration)
        return saved.isEmpty ? nil : true
    }

    package func caresForHour(holding held: UUID?, opened: [String: Date]) throws
        -> [(care: CognitiveCare, touch: Double?, elapsed: TimeInterval)] {
        guard !forgettingInFlight, let lived = livedCares() else { return [] }
        let now = dependencies.now()
        return try lived.filter { $0.isHeldAlone && (held == nil || $0.id == held) }.map { care in
            let thought = try attentionNodeKeys(survivingAs: care.id).compactMap { opened[$0] }.max()
            let taken = max(care.createdAt, max(thought ?? care.createdAt, care.lastTakenUp ?? care.createdAt))
            let touch = care.story.filter { $0.isTouch && $0.at > taken }.map { moment in
                min(1, abs(moment.moved) / (2 * Self.careTouchMove))
                    * max(0, 1 - max(0, now.timeIntervalSince(moment.at)) / Self.moodActivationWindow)
            }.max()
            return (care, touch, max(0, now.timeIntervalSince(taken)))
        }
    }
}
