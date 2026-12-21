import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `CognitiveSubstrate+CaresMind.swift` | Care pressure, vector reuse by source and epoch, the stories attention and recall read and the hour's wondering |

extension CognitiveSubstrate {
    public static let careReleasePressure = 0.35
    static let inwardCareMove = 0.2
    static let dateLedgerCapacity = 16
    static let caresForHourLimit = 3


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
        if let reuse, queries.isEmpty, stale.isEmpty {
            batch = CognitiveEmbeddingBatch(epoch: reuse.epoch, vectors: [])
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
        if !careEmbeddingSettled, !vectors.isEmpty {
            careEmbeddingSettled = true
            RepairOwed.settle(conversationDataRoot, operation: "cognition.cares.embedding", evidence: .init(source: "memory/embedding", id: batch.epoch))
        }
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

    package func newsIntentionsTouched(by line: String, among intentions: [(id: String, words: String)]) async -> [String]? {
        guard !intentions.isEmpty else { return [] }
        guard configuration.enabled else { return nil }
        let query = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        let terms = Self.associationTerms(in: query)
        let live = cares.values.filter {
            $0.fadedAt == nil && !isSuppressed("care:" + $0.id.uuidString, messageTerms: terms)
        }
        let background: [Double]
        let intentionScores: [Double]
        do {
            guard let lookup = try await careVectorLookup(queries: [query] + intentions.map(\.words), among: live, turn: nil),
                  let queryVector = lookup.queries[query] else { return nil }
            let comparison = VectorMath.CosineQuery(queryVector)
            background = live.compactMap { care in lookup.cares[care.id].map { comparison.score($0) } }
            intentionScores = try intentions.map { intention in
                guard let vector = lookup.queries[intention.words] else {
                    throw CognitiveCareNotSaved(detail: "The resident embedder omitted an intention vector.")
                }
                return comparison.score(vector)
            }
        } catch { oweCareEmbedding(error); return nil }
        return Self.standingOut(background + intentionScores).compactMap { index in
            index >= background.count ? intentions[index - background.count].id : nil
        }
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

    func foldCareWake(_ context: AfterTurnContext, judgments: [CognitiveCareJudgment], steering: [String]?,
                      stamp: CognitiveFoldStamp, momentID: String) async throws {
        await waitForMaintenanceTransition()
        guard configuration.enabled, context.mindEpoch == mindEpoch, steering?.isEmpty == true else { return }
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


    public func moveOwnCare(named: String?, attended: UUID?, question: String?, answered: String?,
                            stance: String?, because: String?, rest: Bool, source: String) async throws -> CognitiveCare? {
        guard configuration.enabled, question != nil || answered != nil || stance != nil || rest else { return nil }
        let generation = caringAppraisalGeneration
        let words = (named?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
        let holder: CognitiveCare?
        if let words {
            let key = Self.normalizedCareText(words)
            holder = cares.values.first { $0.origin != .seed && Self.normalizedCareText($0.about) == key }
        } else if let attended, let id = CognitiveCare.survivorID(for: attended, among: cares) {
            holder = cares[id]
        } else {
            holder = caresPressing(for: nil, at: dependencies.now()).first { $0.pressure > 0 && $0.care.origin != .seed }?.care
        }
        if let holder, holder.story.contains(where: { $0.source == source }) {
            try await saveCares([holder.id], at: dependencies.now())
            return cares[holder.id]
        }
        let target: CognitiveCareJudgment.Target
        if let holder { target = .existing(holder.id) }
        else if let about = words ?? question.map({ careTitle(from: $0) }) {
            target = .new(about: String(about.prefix(CognitiveCare.aboutCharacters)), between: false)
        } else { return nil }
        let felt = answered != nil ? "answered" : rest ? "let it rest" : stance != nil ? "came to stand" : "wondering"
        var judgment = CognitiveCareJudgment(
            target: target, moved: rest ? -Self.inwardCareMove : Self.inwardCareMove, by: .agent, felt: felt,
            note: answered ?? stance ?? question ?? "let the question rest", open: question, closes: answered != nil,
            stance: stance.map { CognitiveCare.Stance(text: $0, because: because ?? "", wouldChangeMind: "") },
            acted: answered != nil ? true : nil, understood: answered)
        judgment.rests = rest ? true : nil
        let saved = try await applyCareJudgments([judgment], provenance: .init(speaker: CognitiveCare.ownerKey, trusted: true,
            appAuthored: true, source: source, at: dependencies.now()), generation: generation)
        return saved.first.flatMap { cares[$0] }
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

    public func caresForHour() -> (cares: [CognitiveCare], generation: UInt64) {
        (hourQuestions(at: dependencies.now()).prefix(Self.caresForHourLimit).map(\.care), caringAppraisalGeneration)
    }

    private func hourQuestions(at now: Date) -> [(care: CognitiveCare, touch: Double?)] {
        let asking = caresPressing(for: nil, at: now).filter { $0.care.open != nil }
            .map { (care: $0.care, touch: Self.hourTouch($0.care, at: now)) }
        let touched = asking.filter { $0.touch != nil }
        return touched.sorted { $0.touch ?? 0 > $1.touch ?? 0 } + asking.filter { $0.touch == nil }
    }

    private static func hourTouch(_ care: CognitiveCare, at now: Date) -> Double? {
        let touches = care.touchesSinceTakenUp
        guard !touches.isEmpty else { return nil }
        return touches.map { moment -> Double in
            let age = now.timeIntervalSince(moment.at)
            guard (0...moodActivationWindow).contains(age) else { return 0 }
            return min(1, abs(moment.moved) / (2 * careTouchMove)) * (1 - age / moodActivationWindow)
        }.max() ?? 0
    }

    package enum HourAppetite: Sendable, Equatable {
        case felt(touch: Double, unfamiliarity: Double?, closureRate: Double)
        case withheld(String, detail: [String] = [])
    }

    package func hourAppetite(at now: Date, invitations: @Sendable () async -> (lines: String, unread: [String])) async throws -> HourAppetite {
        guard configuration.enabled else { return .withheld("mind_off") }
        guard !forgettingInFlight else { return .withheld("forgetting") }
        let generation = caringAppraisalGeneration
        let own = cares.values.filter { $0.fadedAt == nil && $0.with.isEmpty && $0.depth != .life }
        let rate = Self.closureRate(of: own, at: now)
        if let touch = hourQuestions(at: now).compactMap(\.touch).max() {
            return .felt(touch: touch, unfamiliarity: nil, closureRate: rate)
        }
        let read = await invitations()
        guard configuration.enabled else { return .withheld("mind_off") }
        guard !forgettingInFlight else { return .withheld("forgetting") }
        guard caringAppraisalGeneration == generation else { return .withheld("generation_changed") }
        let encounter = read.lines.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !encounter.isEmpty else {
            return read.unread.isEmpty ? .withheld("no_encounter") : .withheld("studio_unread", detail: read.unread)
        }
        guard !own.isEmpty else { return .withheld("no_open_questions") }
        let cosines: [UUID: Double]?
        do { cosines = try await careCosines(to: encounter, among: own, turn: nil) }
        catch let cancelled as CancellationError { throw cancelled }
        catch let discarded as CognitiveWriteDiscarded { throw discarded }
        catch {
            oweCareEmbedding(error)
            return .withheld("embedding_failed", detail: [error.localizedDescription])
        }
        guard let cosines, let nearest = cosines.values.max() else { return .withheld("no_embedder") }
        guard configuration.enabled else { return .withheld("mind_off") }
        guard !forgettingInFlight else { return .withheld("forgetting") }
        guard caringAppraisalGeneration == generation else { return .withheld("generation_changed") }
        return .felt(touch: 0, unfamiliarity: (1 - nearest).clamped01(), closureRate: rate)
    }

    private static func closureRate(of own: [CognitiveCare], at now: Date) -> Double {
        var lived = Set<String>()
        var closed = Set<String>()
        for care in own {
            for moment in care.story where Self.feltOwnMovement(moment) && !moment.isTouch {
                let age = now.timeIntervalSince(moment.at)
                guard (0...Self.moodActivationWindow).contains(age) else { continue }
                guard moment.moved != 0 || moment.answered == true || moment.stanceChange != nil
                    || moment.closedGap == true else { continue }
                lived.insert(moment.source)
                if moment.closedGap == true { closed.insert(moment.source) }
            }
        }
        return lived.isEmpty ? 0 : Double(closed.count) / Double(lived.count)
    }

    public func noteHourWondering(_ question: String, continuing: UUID?, generation: UInt64, source: String,
                                  steeredBy: [String]) async throws -> Bool {
        guard configuration.enabled else { throw CognitiveCareNotSaved(detail: "the inner life is off") }
        guard steeredBy.isEmpty else { return false }
        await waitForMaintenanceTransition()
        if let kept = cares.values.first(where: { $0.story.contains(where: { $0.source == source }) }) {
            try await saveCares([kept.id], at: dependencies.now())
            return true
        }
        var match: CognitiveCare?
        if let continuing, let care = cares[continuing], care.origin != .seed { match = care }
        let target: CognitiveCareJudgment.Target = match.map { .existing($0.id) }
            ?? .new(about: String(careTitle(from: question).prefix(CognitiveCare.aboutCharacters)),
                    between: false)
        let judgment = CognitiveCareJudgment(
            target: target, moved: 0.5, by: .agent, felt: "curious",
            note: "my hour", open: question)
        let provenance = CognitiveCareProvenance(
            speaker: CognitiveCare.ownerKey, trusted: true, appAuthored: true, source: source, at: dependencies.now())
        let saved = try await applyCareJudgments([judgment], provenance: provenance, generation: generation)
        return !saved.isEmpty
    }
}
