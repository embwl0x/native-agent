import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `CognitiveSubstrate+Ingest.swift` | `CognitiveSubstrate`: `ingest`, `ingestResident`, `reconsolidateCompletion` |

extension CognitiveSubstrate {
    /// The full redacted reply length and tail let Sound inspect text beyond the bounded event summary without retaining another complete reply.
    public static let replyCharacterCountMetadataKey = "replyCharacterCount"
    public static let replyTailMetadataKey = "replyTail"

    public func ingest(_ event: CognitiveEvent) async {
        _ = try? await ingest(event, epoch: mindEpoch, defersPersistenceToMicrocycle: false)
    }

    /// Resident admission publishes semantic state before returning and coalesces persistence; direct library ingest still waits for durability.
    @discardableResult
    public func ingestResident(_ event: CognitiveEvent, expectedEpoch: UInt64? = nil) async -> (accepted: Bool, semanticMetadata: [String: JSONValue]) {
        do { return try await ingest(event, epoch: expectedEpoch ?? mindEpoch, defersPersistenceToMicrocycle: true) }
        catch { return (false, [:]) }
    }

    func ingest(
        _ event: CognitiveEvent,
        epoch: UInt64,
        defersPersistenceToMicrocycle: Bool,
        onAdmission: () -> Void = {}
    ) async throws(CognitiveWriteDiscarded) -> (accepted: Bool, semanticMetadata: [String: JSONValue]) {
        try requireMindEpoch(epoch)
        guard configuration.enabled, !field.hasSeenEvent(event) else { return (false, [:]) }
        let helper: Bool
        do { helper = try SessionConversation.checkedIsHelper(event.sessionId, dataRoot: conversationDataRoot, includingArchived: true) }
        catch {
            nativeLog("Cognitive event ownership unavailable; interpretation withheld: %@", error.localizedDescription)
            return (false, [:])
        }
        let touchedCares: [CognitiveCare]
        if event.kind == .organismResolutionFelt,
           let concern = OrganismSemanticExpectation.concern(
               in: event.metadata,
               key: OrganismSemanticExpectation.mintMetadataKey
           ) {
            if let live = liveCare(forConcern: concern) { touchedCares = [live] }
            else { touchedCares = [] }
        } else {
            let aboutness = event.kind == .organismResolutionFelt
                ? "\(event.summary) \(event.subject.id) \(event.subject.label ?? "")"
                : event.summary
            do {
                if event.turnKind.contributesToLivedState { touchedCares = try await appraisalCares(in: aboutness) }
                else { touchedCares = [] }
            } catch {
                try requireMindEpoch(epoch)
                oweCareEmbedding(error)
                return (false, ["appraisalUnavailable": .string(error.localizedDescription)])
            }
        }
        // Inline commits exclude maintenance; deferred resident ingest marks dirty so suspended maintenance cannot overwrite newer state.
        if !(defersPersistenceToMicrocycle && configuration.backgroundMicrocyclesEnabled) {
            await waitForMaintenanceTransition()
        }
        try requireMindEpoch(epoch)
        guard configuration.enabled else { return (false, [:]) }
        guard feltResolutionIsAtStake(event, cares: touchedCares) else { return (false, [:]) }
        // Deduplicate before any mutation so replay cannot change affect, cadence, presence, attention or persistence.
        guard !field.hasSeenEvent(event) else { return (false, [:]) }
        let now = dependencies.now()
        if event.kind == .assistantTurnCompleted || event.kind == .providerFailure,
           let run = event.metadata["runId"], case .string = run {
            for index in deferredTurns.indices where deferredTurns[index].event.metadata["runId"] == run {
                deferredTurns[index].endedAt = event.occurredAt
            }
            var excess = max(0, deferredTurns.filter { $0.endedAt != nil }.count - 32)
            deferredTurns.removeAll { record in
                guard excess > 0, record.endedAt != nil else { return false }
                excess -= 1
                return true
            }
        }
        // One await-free scan bundle keeps affect, meaning and landing on the same loaded words and cares.
        let buildsAffectBundle = configuration.enabled
            && event.turnKind.contributesToLivedState
        let defersInterpretation = buildsAffectBundle && Self.isUserAuthored(event.kind)
            && event.sessionId != nil && !helper
        let userAppraisal = AffectAppraisal()
        let turnWarmthBoost = !defersInterpretation && (buildsAffectBundle || event.kind == .userMessageReceived)
            ? relationalWarmthBoost(
                for: event,
                precomputed: relationalWarmthBoost(in: event.summary)
              )
            : 0
        let evicted = evictSpentVerificationNodes(before: event, at: now)
        let ingestOutcome = field.ingest(
            event,
            now: now,
            makeUUID: dependencies.makeUUID,
            configuration: configuration
        )
        onAdmission()
        if event.turnKind == .verification {
            verificationNodeMayExist = true
        }
        markDirty(at: now)
        if defersInterpretation, !deferredTurns.contains(where: { $0.event.subject == event.subject }) {
            deferredTurns.append(CognitiveDeferredTurnRecord(
                event: event, caring: caringEventCandidate(for: event), admittedLive: true,
                completionNodeKey: pendingCompletion?.nodeKey, completionRecordedAt: pendingCompletion?.recordedAt,
                completionSessionId: pendingCompletion?.sessionId,
                outcomeKey: ingestOutcome?.key,
                mindEpoch: mindEpoch, bodyEpoch: bodyEpoch))
            pendingCompletion = nil
        }
        noteTurnForContext(event)
        let contributesToLivedState = event.turnKind.contributesToLivedState
        // Accepted live completions advance cadence even when no cue was emitted. Commits preserve these counters across a suspended frozen render.
        if contributesToLivedState, event.kind == .assistantTurnCompleted {
            capsulePresentationState.soundRutTurnsSinceSurfaced = min(capsulePresentationState.soundRutTurnsSinceSurfaced + 1, Self.soundRutTurnCounterCap)
            capsulePresentationState.remindedOfTurnsSinceSurfaced = min(
                capsulePresentationState.remindedOfTurnsSinceSurfaced + 1, Self.soundRutTurnCounterCap)
            // Persist the accepted-turn tick with ingest so relaunch cannot restore cadence one turn behind.
            capsulePresentationDirty = true
        }
        if contributesToLivedState, event.kind == .userMessageReceived {
            lastUserPresenceAt = now
            // Anchor the ambient warmth floor to genuinely warm moments only, so a pure-work session followed by absence never manufactures affect-warmth (it
            // stays content-driven).
            if turnWarmthBoost > 0 { lastWarmPresenceAt = now }
        }
        // Affect application and emotional-tag stamping share one await-free segment before persistence.
        let updatedAffect = contributesToLivedState && !defersInterpretation
            ? applyAffectFromEvent(
                event,
                precomputedAppraisal: userAppraisal,
                precomputedWarmthBoost: turnWarmthBoost
            )
            : affect
        if contributesToLivedState, configuration.enabled, let ingestOutcome {
            // Appraise meaning in the same await-free segment so the emotion tag reflects what happened, not merely that an event arrived.
            let semantic = semanticAppraisal(
                for: event,
                post: updatedAffect,
                precomputedAppraisal: userAppraisal,
                precomputedWarmthBoost: turnWarmthBoost,
                precomputedCares: touchedCares
            )
            let tag = emotionTag(
                for: event,
                affect: updatedAffect,
                semantic: semantic,
                precomputedAppraisal: userAppraisal
            )
            field.stampEmotionTag(
                key: ingestOutcome.key,
                tag: tag,
                isNewNode: ingestOutcome.isNewNode
            )
        }
        // Completion matching, node reconsolidation and resident-slot updates share this await-free admission transition.
        var semanticMetadata: [String: JSONValue] = [:]
        if contributesToLivedState && configuration.enabled && !defersInterpretation {
            semanticMetadata = Self.foldReaction(event: event, completion: pendingCompletion,
                outcome: ingestOutcome, now: now, appraisal: userAppraisal,
                target: pendingCompletion.flatMap { field.node(forKey: $0.nodeKey)?.summary },
                incoming: event.summary)
            if let pending = pendingCompletion {
                let age = now.timeIntervalSince(pending.recordedAt)
                let expired = age < 0 || age > Self.pendingCompletionMaxAge
                let switchedSession = event.sessionId != nil && event.sessionId != pending.sessionId
                if expired || switchedSession || !semanticMetadata.isEmpty { pendingCompletion = nil }
                if !semanticMetadata.isEmpty {
                    reconsolidateCompletion(pending, outcome: ingestOutcome, now: now,
                                            reaction: userAppraisal.valence)
                }
            }
            if event.kind == .assistantTurnCompleted, let outcome = ingestOutcome {
                let matchedCare = touchedCares.first.flatMap { candidate -> CognitiveCare? in
                    guard let live = cares[candidate.id], live.fadedAt == nil else { return nil }
                    return live
                }
                pendingCompletion = PendingCompletion(nodeKey: outcome.key, recordedAt: now,
                                                      sessionId: event.sessionId, careID: matchedCare?.id)
                if let care = matchedCare, let session = event.sessionId, !outcome.key.isEmpty {
                    semanticMetadata[OrganismSemanticExpectation.mintMetadataKey] = .object([
                        OrganismSemanticExpectation.concernField: .string("care:" + care.id.uuidString),
                        OrganismSemanticExpectation.sessionField: .string(session),
                        OrganismSemanticExpectation.turnField: .string(outcome.key),
                    ])
                }
            }
        }
        // Publish before persistence awaits. The owner transition is already internally consistent, and a slow SQLite write must not delay the resident
        // attention available to the next turn.
        publishAttentionProjection(at: now)
        if evicted > 0, configuration.persistenceEnabled {
            pendingVerificationEvictions.append((count: evicted, sessionId: event.sessionId))
        }
        if defersPersistenceToMicrocycle, configuration.backgroundMicrocyclesEnabled {
            return (true, semanticMetadata)
        }
        if configuration.persistenceEnabled {
            await notingPersistence("snapshot") { try await persistAffectAndNodes() }
            try requireMindEpoch(epoch)
            await flushCapsulePresentationIfNeeded(at: now)
            try requireMindEpoch(epoch)
        }
        return (true, semanticMetadata)
    }


    /// A matched reaction changes only its completion node, never the resident slot.
    func reconsolidateCompletion(
        _ completion: PendingCompletion,
        outcome: ContinuityField.IngestOutcome?,
        now: Date,
        reaction: Double
    ) {
        // A user turn sharing its completion's field key has already stamped that node; blending its own reaction would count the feeling twice.
        guard outcome?.key != completion.nodeKey else { return }
        if let landedNode = field.node(forKey: completion.nodeKey) {
            stampLandingScore(Self.landingScore(fromReactionValence: reaction),
                              forNodeId: landedNode.id, at: now)
        }
        if reaction != 0, let current = field.storedEmotionTag(forKey: completion.nodeKey) {
            field.stampEmotionTag(
                key: completion.nodeKey,
                tag: (valence: (current.valence + reaction).clampedSigned(),
                      arousal: current.arousal, warmth: current.warmth),
                isNewNode: false
            )
        }
    }
}
