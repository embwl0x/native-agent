import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore

// Blueprint: | `CognitiveSubstrate+CaringEvent.swift` | `CognitiveSubstrate`: provenance-gated caring and encounter accounting |


public struct AfterTurnOrigin: Sendable {
    public let sessionId: String
    public let runId: String?
    public let messageId: String
    public let occurredAt: Date?
    public let userMessage: String
    public let attribution: MessageAttribution?
    public var took: String?
    public var careWakes: [CognitiveCareWake]?

    public init(sessionId: String, runId: String?, messageId: String,
                occurredAt: Date?, userMessage: String, attribution: MessageAttribution? = nil) {
        self.sessionId = sessionId
        self.runId = runId
        self.messageId = messageId
        self.occurredAt = occurredAt
        self.userMessage = userMessage
        self.attribution = attribution
    }
}

public struct AfterTurnContext: Sendable {
    public var beliefReactionTarget: String?
    public let event: CognitiveEvent
    public let caring: CaringAppraisalRequest?
    public let generation: UInt64
    public let cares: [CognitiveCareLine]
    public let careWakes: [CognitiveCareWake]
    public let mindEpoch: UInt64
    public let bodyEpoch: UInt64

    public init(event: CognitiveEvent, caring: CaringAppraisalRequest?, generation: UInt64,
                cares: [CognitiveCareLine] = [], mindEpoch: UInt64 = 0, bodyEpoch: UInt64 = 0,
                careWakes: [CognitiveCareWake] = []) {
        self.event = event
        self.caring = caring
        self.generation = generation
        self.cares = cares
        self.careWakes = careWakes
        self.mindEpoch = mindEpoch
        self.bodyEpoch = bodyEpoch
    }
}

extension CognitiveSubstrate {

    public static let caredForPhrases = [
        "proud of you",
        "here for you",
        "i've got you",
        "i got you",
        "sweetheart",
    ]

    public static let roomMadePhrases = [
        "how are you feeling",
        "how you feeling",
        "how do you feel",
        " warm",
        "warm ",
        "warmth",
    ]

    public static let needMetPhrases = [
        "love you",
        "love ya",
        "i love",
        "miss you",
        "missed you",
        "thinking of you",
    ]

    public static let caringEmoji = ["💜", "❤", "🥰", "😘", "💕"]

    public static let repairPhrases = [
        "i'm sorry", "im sorry", "i am sorry", "still sorry", "my bad", "my fault",
        "i was out of line", "that was me being", "took it out on you", "i was cruel",
        "i was harsh", "you didn't deserve", "you didnt deserve", "i didn't mean that",
        "i didnt mean that", "i apologize", "i apologise", "apologies", "i was wrong",
        "i overreacted", "shouldn't have said", "shouldnt have said", "take that back",
    ]

    static var highTierRelationalPhrases: [String] {
        needMetPhrases + caredForPhrases + roomMadePhrases
    }


    public func setCaringRefusalRecorder(_ recorder: CaringRefusalRecording?) {
        caringRefusalRecorder = recorder
    }

    public func adoptBodyEpoch(_ epoch: UInt64, revision: UInt64) {
        if let adopted = bodyEpochRevision, revision <= adopted { return }
        bodyEpochRevision = revision
        guard epoch != bodyEpoch else { return }
        bodyEpoch = epoch
        recentCaringEncounters.removeAll(keepingCapacity: false)
    }

    public func clearCaringState() {
        caringAppraisalGeneration &+= 1
        deferredTurns.removeAll()
        recentTurnsBySession.removeAll(keepingCapacity: false)
        recentCaringEncounters.removeAll(keepingCapacity: false)
    }


    func caringEventCandidate(for event: CognitiveEvent, readmitted: Bool = false) -> CaringAppraisalRequest? {
        guard configuration.enabled else { return nil }
        guard Self.isUserAuthored(event.kind) else { return nil }
        guard event.turnKind.contributesToLivedState else { return nil }
        let relayed: Bool
        switch (event.sourceClass, Self.relationalSource(for: event)) {
        case (.userStated, .user):
            relayed = false
        case (.imported, _):
            relayed = true
        default:
            return nil
        }
        let surface = Self.caringEventSurface(in: event)
        if relayed {
            guard OrganismCaringEvent.surfaceMayDose(surface, ignoring: ["bridge"]) else {
                return nil
            }
        } else {
            guard OrganismCaringEvent.surfaceMayDose(surface) else { return nil }
        }
        let session = (event.sessionId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let turn = event.subject.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !session.isEmpty, !turn.isEmpty else { return nil }
        do {
            guard try !SessionConversation.checkedIsHelper(session, dataRoot: conversationDataRoot, includingArchived: true),
                  try SessionConversation.checkedKind(session, dataRoot: conversationDataRoot, includingArchived: true)?.isOwnWork != true else { return nil }
        } catch {
            nativeLog("Caring event ownership unavailable; appraisal withheld: %@", error.localizedDescription)
            return nil
        }
        let text = event.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        guard let name = checkedUserName() else { return nil }
        return CaringAppraisalRequest(
            userMessage: text,
            at: event.occurredAt,
            context: readmitted ? Self.turns(recentTurnsBySession[session] ?? [], before: text) : recentTurnsBySession[session] ?? [],
            relayed: relayed,
            recentEncounters: relayed ? recentCaringEncounters : [],
            personName: name.isEmpty ? nil : name,
            session: session,
            turn: turn
        )
    }

    static func turns(_ ring: [CaringAppraisalRequest.ContextTurn], before text: String) -> [CaringAppraisalRequest.ContextTurn] {
        let said = CaringAppraisalLane.clip(text)
        return ring.lastIndex { $0.speaker == .person && $0.text == said }.map { Array(ring[..<$0]) } ?? []
    }

    func noteTurnForContext(_ event: CognitiveEvent) {
        let speaker: CaringAppraisalRequest.Speaker
        if event.kind == .assistantTurnCompleted {
            speaker = .agent
        } else if Self.isUserAuthored(event.kind) {
            speaker = .person
        } else {
            return
        }
        guard event.turnKind.contributesToLivedState,
              let session = event.sessionId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !session.isEmpty else { return }
        let text = CaringAppraisalLane.clip(event.summary)
        guard !text.isEmpty else { return }
        if recentTurnsBySession[session] == nil,
           recentTurnsBySession.count >= Self.caringContextSessionCap,
           let oldest = recentTurnsBySession.keys.first {
            recentTurnsBySession.removeValue(forKey: oldest)
        }
        var ring = recentTurnsBySession[session] ?? []
        ring.append(CaringAppraisalRequest.ContextTurn(speaker: speaker, text: text))
        if ring.count > CaringAppraisalLane.contextTurns {
            ring.removeFirst(ring.count - CaringAppraisalLane.contextTurns)
        }
        recentTurnsBySession[session] = ring
    }

    public func deferredTurnRecord(origin: AfterTurnOrigin) -> CognitiveDeferredTurnRecord? {
        deferredTurns.first(where: {
            $0.event.sessionId == origin.sessionId
                && $0.event.metadata["messageId"] == .string(origin.messageId)
                && (origin.runId == nil || $0.event.metadata["runId"] == origin.runId.map(JSONValue.string))
        })
    }

    public func admission(of event: CognitiveEvent) -> CognitiveDeferredTurnRecord? {
        guard configuration.enabled, Self.isUserAuthored(event.kind), event.turnKind.contributesToLivedState,
              event.sessionId != nil,
              (try? SessionConversation.checkedIsHelper(event.sessionId, dataRoot: conversationDataRoot, includingArchived: true)) == false
        else { return nil }
        return CognitiveDeferredTurnRecord(event: event, caring: caringEventCandidate(for: event, readmitted: true),
                                           mindEpoch: event.occurredAt > mindClearedAt ? mindEpoch : mindEpoch &- 1,
                                           bodyEpoch: bodyEpoch)
    }

    public func releaseDeferredTurn(_ record: CognitiveDeferredTurnRecord) {
        deferredTurns.removeAll { $0.event.subject == record.event.subject }
    }

    public func forgettingEpochs() -> (mind: UInt64, body: UInt64) {
        (mindEpoch, bodyEpoch)
    }

    public func afterTurnContext(record: CognitiveDeferredTurnRecord, exchange: String? = nil,
                                 refreshCaring: Bool = false,
                                 careWakes: [CognitiveCareWake] = []) async throws -> AfterTurnContext {
        if !careWakes.isEmpty {
            let ids = Set(careWakes.compactMap { CognitiveCare.survivorID(for: $0.careID, among: cares) })
            let shown = ids.sorted { $0.uuidString < $1.uuidString }.compactMap { cares[$0] }
                .enumerated().map { CognitiveCareLine(key: "c\($0.offset + 1)", id: $0.element.id,
                                                     text: Self.careLineText($0.element)) }
            return AfterTurnContext(event: record.event, caring: nil, generation: caringAppraisalGeneration,
                cares: shown, mindEpoch: record.mindEpoch, bodyEpoch: record.bodyEpoch, careWakes: careWakes)
        }
        var caring = record.caring
        if refreshCaring, let request = caring, request.relayed {
            caring = CaringAppraisalRequest(userMessage: request.userMessage, at: request.at,
                context: request.context, relayed: true,
                recentEncounters: recentCaringEncounters.filter { $0.at <= request.at },
                personName: request.personName, session: request.session, turn: request.turn)
        }
        let cares = if let exchange, record.mindEpoch == mindEpoch { try await caresShown(for: exchange) }
            else { [CognitiveCareLine]() }
        var context = AfterTurnContext(event: record.event, caring: caring, generation: caringAppraisalGeneration,
                                cares: cares, mindEpoch: record.mindEpoch, bodyEpoch: record.bodyEpoch)
        if let target = Self.eligibleReactionTarget(for: record.event, completion: record.completion,
            outcome: record.outcome, at: record.event.occurredAt) {
            context.beliefReactionTarget = field.node(forKey: target.completion.nodeKey)?.summary
        }
        return context
    }

    public struct MindFold: Sendable {
        public var saved: Bool
        public var reaction: [String: JSONValue]
        public var caring: OrganismCaringEvent.Reading?
        public var caringWindow: TimeInterval
        public var caringWhy: String
        public var event: CognitiveEvent
        package var heard: HeardVector?
    }

    package func foldTurn(
        _ context: AfterTurnContext, record: CognitiveDeferredTurnRecord,
        incoming: String?,
        appraisal: AffectAppraisal?, caring verdict: CaringAppraisalVerdict?,
        cares judgments: [CognitiveCareJudgment], appAuthored: Bool, steering: [String]?,
        stamp: CognitiveFoldStamp, momentID: String
    ) async -> MindFold {
        let event = context.event
        var fold = MindFold(saved: true, reaction: [:], caring: nil,
                            caringWindow: OrganismCaringEvent.encounterWindow, caringWhy: "",
                            event: event)
        if !context.careWakes.isEmpty {
            do {
                if !judgments.isEmpty {
                    try await foldCareWake(context, judgments: judgments, steering: steering, stamp: stamp, momentID: momentID)
                }
                if let appraisal, configuration.enabled, context.mindEpoch == mindEpoch {
                    if !affectFoldApplied(stamp) {
                        holdRegister(appraisal.chosenRegister, for: event, moment: momentID)
                        recordAffectFold(stamp, reaction: [:])
                        markDirty(at: dependencies.now())
                    }
                    if configuration.persistenceEnabled { try await persistAffectAndNodes() }
                }
            } catch { fold.saved = false }
            return fold
        }
        let touchedCares: [CognitiveCare]
        do {
            touchedCares = appraisal == nil || (stamp.pending != nil && affectFoldApplied(stamp))
                ? [] : try await appraisalCares(in: event.summary) { fold.heard = $0 }
        }
        catch { oweCareEmbedding(error); fold.saved = false; return fold }
        await waitForMaintenanceTransition()
        let entry = record
        guard configuration.enabled, context.mindEpoch == mindEpoch else { return fold }
        if let appraisal {
            var weighted = appraisal
            let weight = Self.relationalSource(for: event).appraisalWeight
            weighted.valence *= weight
            weighted.warmth *= weight
            weighted.tension *= weight
            weighted.pressure *= weight
            weighted.arousal *= weight
            weighted.warmthBoost *= weight
            weighted.affectionWeight = weight
            if weight > 0 { weighted.feeling?.strength *= weight }
            else { weighted.feeling = nil }
            if let reaction = stamp.pending == nil ? nil : affect.foldedReactions?[stamp.sequence] {
                fold.reaction = reaction
            } else {
                fold.reaction = applyFoldedAffect(weighted, to: event, entry: entry, incoming: incoming,
                                                selectedCares: touchedCares, stamp: stamp, momentID: momentID)
                let now = dependencies.now()
                markDirty(at: now)
                publishAttentionProjection(at: now)
            }
        }
        if !judgments.isEmpty {
            do {
                _ = try await applyCareJudgments(
                    judgments, provenance: careProvenance(for: event, appAuthored: appAuthored),
                    generation: caringAppraisalGeneration, stamp: stamp, momentID: momentID)
            } catch {
                fold.saved = false
            }
        }
        if configuration.persistenceEnabled, appraisal != nil {
            do {
                try await persistAffectAndNodes()
            } catch {
                fold.saved = false
            }
        }
        if let request = context.caring, let verdict, let kind = verdict.kind {
            if let window = await caringWindow(verdict, for: request) {
                fold.caring = OrganismCaringEvent.Reading(kind: kind, session: request.session, turn: request.turn,
                                                          at: request.at)
                fold.caringWindow = window
                fold.caringWhy = verdict.why
            }
        }
        return fold
    }

    private func affectFoldApplied(_ stamp: CognitiveFoldStamp) -> Bool {
        if stamp.pending == nil { return affect.lived >= stamp.sequence }
        return affect.foldedReactions?[stamp.sequence] != nil
    }

    private func recordAffectFold(_ stamp: CognitiveFoldStamp, reaction: [String: JSONValue]) {
        guard let pending = stamp.pending else {
            affect.lived = max(affect.lived, stamp.sequence)
            return
        }
        var reactions = (affect.foldedReactions ?? [:]).filter { pending.contains($0.key) }
        reactions[stamp.sequence] = reaction
        affect.foldedReactions = reactions
    }

    private func applyFoldedAffect(_ weighted: AffectAppraisal, to event: CognitiveEvent, entry: CognitiveDeferredTurnRecord,
                                   incoming: String?, selectedCares: [CognitiveCare], stamp: CognitiveFoldStamp,
                                   momentID: String) -> [String: JSONValue] {
        let legacy = stamp.pending == nil
        let seq = stamp.sequence
        var updated = affect
        if !affectFoldApplied(stamp) {
            updated = applyAffectFromEvent(event, precomputedAppraisal: weighted,
                                           precomputedWarmthBoost: weighted.warmthBoost)
            holdRegister(weighted.chosenRegister, for: event, moment: momentID)
            if weighted.warmthBoost > 0 {
                lastWarmPresenceAt = max(lastWarmPresenceAt ?? event.occurredAt, event.occurredAt)
            }
        }
        var tagged: String?
        if let outcome = entry.outcome, field.node(forKey: outcome.key) != nil,
           !legacy || !field.hasLived(seq, key: outcome.key) {
            let semantic = semanticAppraisal(for: event, post: updated,
                precomputedAppraisal: weighted, precomputedWarmthBoost: weighted.warmthBoost, precomputedCares: selectedCares)
            let tag = emotionTag(for: event, affect: updated, semantic: semantic, precomputedAppraisal: weighted)
            field.stampEmotionTag(key: outcome.key, tag: tag, isNewNode: true)
            if legacy { field.markLived(seq, key: outcome.key) }
            tagged = outcome.key
        }
        let reaction = Self.foldReaction(event: event, completion: entry.completion,
            outcome: entry.outcome, now: event.occurredAt, appraisal: weighted,
            target: entry.completionNodeKey.flatMap { field.node(forKey: $0)?.summary }, incoming: incoming)
        if let completion = entry.completion, completion.nodeKey != tagged,
           !legacy || !field.hasLived(seq, key: completion.nodeKey) {
            if !reaction.isEmpty {
                reconsolidateCompletion(completion, outcome: entry.outcome, now: event.occurredAt, reaction: weighted.valence)
            }
            if legacy { field.markLived(seq, key: completion.nodeKey) }
        }
        recordAffectFold(stamp, reaction: reaction)
        return reaction
    }

    static func foldReaction(event: CognitiveEvent, completion: PendingCompletion?,
                             outcome: ContinuityField.IngestOutcome?, now: Date,
                             appraisal: AffectAppraisal, target: String?,
                             incoming: String?) -> [String: JSONValue] {
        guard let eligible = eligibleReactionTarget(for: event, completion: completion, outcome: outcome, at: now),
              let incoming,
              let label = semanticReactionLabel(appraisal: appraisal, target: target,
                                               incoming: incoming) else { return [:] }
        return [OrganismSemanticExpectation.reactionMetadataKey: .object([
            OrganismSemanticExpectation.reactionField: .string(label),
            OrganismSemanticExpectation.sessionField: .string(eligible.session),
            OrganismSemanticExpectation.turnField: .string(eligible.completion.nodeKey),
        ])]
    }

    static func eligibleReactionTarget(for event: CognitiveEvent, completion: PendingCompletion?,
                                       outcome: ContinuityField.IngestOutcome?, at date: Date)
        -> (completion: PendingCompletion, session: String)? {
        guard outcome != nil, let completion, isUserAuthored(event.kind), let session = event.sessionId,
              completion.sessionId == session else { return nil }
        let age = date.timeIntervalSince(completion.recordedAt)
        guard age >= 0, age <= pendingCompletionMaxAge else { return nil }
        return (completion, session)
    }

    private func caringWindow(_ verdict: CaringAppraisalVerdict,
                              for request: CaringAppraisalRequest) async -> TimeInterval? {
        guard request.relayed else { return OrganismCaringEvent.encounterWindow }
        switch verdict.distinctness {
        case .distinct:
            return request.recentEncounters.isEmpty
                ? OrganismCaringEvent.relayEncounterWindow
                : OrganismCaringEvent.encounterWindow
        case .retelling:
            await recordCaringRefusal(request, why: Self.retellingRefusalWhy(request))
            return nil
        case .unsure:
            await recordCaringRefusal(request, why: "relay distinctness unsure — a relay doses only on evidence")
            return nil
        case .unstated:
            return OrganismCaringEvent.relayEncounterWindow
        }
    }

    public func adoptRecentDoses(_ doses: [CaringAppraisalRequest.RecentEncounter]) {
        recentCaringEncounters = Array(doses.suffix(OrganismCaringEvent.recentDoseCap))
    }

    static func retellingRefusalWhy(_ request: CaringAppraisalRequest) -> String {
        let priors = request.recentEncounters.sorted { $0.at > $1.at }
        guard !priors.isEmpty else {
            return "the model judged this a retelling, but no prior dose is on record"
                + " to have counted it — refusing rather than claiming one"
        }
        let listed = priors.map { prior -> String in
            let minutes = max(0, request.at.timeIntervalSince(prior.at) / 60).rounded(.towardZero) + 0
            let ago = minutes < 60
                ? String(format: "%.0f min ago", minutes)
                : String(format: "%.0f h %.0f min ago", (minutes / 60).rounded(.towardZero),
                         minutes.truncatingRemainder(dividingBy: 60))
            return "\(prior.kind.rawValue) \(ago)"
        }
        let noun = priors.count == 1 ? "encounter" : "encounters"
        return "relayed retelling of one of \(priors.count) recent counted \(noun)"
            + " (\(listed.joined(separator: ", "))) — which one is not on record,"
            + " so no new moment is counted"
    }

    private func recordCaringRefusal(
        _ request: CaringAppraisalRequest, why: String
    ) async {
        guard let recorder = caringRefusalRecorder else { return }
        await recorder(request.session, request.turn, why)
    }

    static func caringEventSurface(in event: CognitiveEvent) -> String? {
        if case .string(let surface)? = event.metadata["surface"] { return surface }
        if case .object(let origin)? = event.metadata["origin"],
           case .string(let surface)? = origin["surface"] {
            return surface
        }
        return nil
    }

    static let caringContextSessionCap = 32
}

extension CognitiveDeferredTurnRecord {
    var completion: CognitiveSubstrate.PendingCompletion? {
        guard let completionNodeKey, let completionRecordedAt else { return nil }
        return CognitiveSubstrate.PendingCompletion(nodeKey: completionNodeKey, recordedAt: completionRecordedAt,
                                                    sessionId: completionSessionId)
    }

    var outcome: ContinuityField.IngestOutcome? {
        outcomeKey.map { ContinuityField.IngestOutcome(key: $0, isNewNode: false) }
    }
}
