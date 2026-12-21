import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import NativeAgentShared
// Blueprint: | `AdaptiveMemoryPromoter+Staging.swift` | Stage checked memory decisions and settle superseded proposals |
extension AdaptiveMemoryPromoter {
    func stageFacts(_ run: MemoryInterpretationRun) async {
        let decisions: [MemoryManagerDecision] = run.decisions, memory = run.memory, moment = run.moment
        let momentID = run.momentID, existing = run.existing, pending: [String] = run.pending
        run.comparisons = existing.map(\.content) + pending
        if !decisions.isEmpty {
            do {
                for proposal in try await memory.proposalsForSettlement() {
                    run.proposalsByID[proposal.id] = proposal
                    if case .object(let metadata)? = proposal.metadata,
                       case .string(let op)? = metadata[Self.momentOperationKey] { run.priorOps[op] = proposal }
                }
            } catch {
                run.stagingFailed = true
            }
        }
        for (ordinal, raw) in decisions.enumerated() {
            let operation = "\(moment.life)|\(momentID)|\(ordinal)"
            if run.stagingFailed { break }
            await stageDecision(run, raw, operation: operation)
        }
        if let failure = run.correctionProfileFailure {
            run.stagingFailed = true
            oweRecoveryRepair(momentID, cause: failure, door: run.momentDoor, profileUnavailable: true)
        }
    }

    private func stageDecision(_ run: MemoryInterpretationRun, _ raw: MemoryManagerDecision, operation: String) async {
        let memory = run.memory, momentID = run.momentID, turn = run.turn, senseReads = run.senseReads
        let fromReply: Bool = run.fromReply, incoming: (key: String, trusted: Bool) = run.incoming
        let origin = run.origin, sessionId = run.sessionId, user: String = run.user, isPeer: Bool = run.isPeer
        let originalHumanName = run.originalHumanName, existing = run.existing, turnId = run.turnId
        let redactedQuotes = run.interpretation?.redactedQuotes == true
        let assistant = redactedQuotes ? TurnSecretRedactor.redactText(run.assistant) : run.assistant
        let decision = raw
        guard let resolved = await resolveUpdateTarget(run, decision) else { return }
        let supersededPending = resolved.supersededPending, updateTarget = resolved.updateTarget
        guard decision.action != .skip else { return }
        guard decision.confidence >= MemoryManagerLane.confidenceFloor else {
            return
        }
        guard decision.grounding != nil else {
            run.stagingFailed = true
            nativeLog("MemoryV2: decision in moment %@ has no attributed grounding; left meant", momentID)
            return
        }
        let isCorrection = decision.kind == "correction"
        if let prior = run.priorOps[operation] {
            guard await finishPendingSupersession(supersededPending, by: prior.id, memory: memory) else {
                run.stagingFailed = true
                return
            }
            let keepsIt = fromReply
                ? MemoryManagerLane.statementRejectionReason(decision, userMessage: "", assistantMessage: assistant ?? "") == nil
                : incoming.trusted && (!isCorrection || incoming.key == CognitiveCare.ownerKey)
            if prior.status == "pending", keepsIt {
                do {
                    _ = try await memory.acceptProposal(id: prior.id, context: MemoryWriteContext(turn: turn, senseReads: senseReads, telling: nil))
                    run.accepted.append(AdaptiveCandidate(content: decision.statement, score: decision.confidence,
                                                      kind: decision.kind))
                    if isCorrection { run.savedCorrections += 1 }
                } catch {
                    nativeLog("MemoryV2: fact \(prior.id) left for the agent's review, not kept: \(error)")
                }
            }
            return
        }
        if isCorrection, origin?.occurredAt == nil || origin?.sessionId != sessionId {
            run.failedCorrections += 1
            nativeLog("MemoryV2: standing correction not saved: originating turn timestamp unavailable")
            return
        }
        if isCorrection, let updateTarget,
           updateTarget.kind != "correction"
            || (updateTarget.correctionSubject != nil && updateTarget.correctionSubject != decision.correctionSubject) {
            return
        }
        if isCorrection, let old = supersededPending {
            guard old.metadata?.objectValue?["kind"]?.stringValue == "correction",
                  old.metadata?.objectValue?["correction_subject"]?.stringValue == decision.correctionSubject,
                  let timestamp = old.metadata?.objectValue?["observed_at"]?.stringValue,
                  let priorDate = MemoryRecallScoring.parseTimestamp(timestamp),
                  let sourceDate = origin?.occurredAt, priorDate <= sourceDate else {
                run.failedCorrections += 1
                nativeLog("MemoryV2: standing correction not saved: pending rule chronology or subject unavailable or newer")
                return
            }
        }
        let shownUser = redactedQuotes ? TurnSecretRedactor.redactText(user) : user
        let refusal: String?
        if isCorrection {
            guard !isPeer, run.correctionProfileFailure == nil else { return }
            do {
                let profile = try await PersonaEngine.readPersonality(dataRoot: run.momentDoor.dataRoot)
                refusal = MemoryManagerLane.correctionRejectionReason(decision, userMessage: user,
                    isPeer: isPeer, personName: originalHumanName, assistantName: profile.name, redactedQuotes: redactedQuotes)
            } catch {
                run.correctionProfileFailure = error.localizedDescription
                return
            }
        } else {
            refusal = MemoryManagerLane.statementRejectionReason(decision, userMessage: fromReply ? "" : shownUser, assistantMessage: assistant ?? "")
        }
        if refusal != nil {
            return
        }
        if decision.action == .extend {
            guard !isPeer, !fromReply, incoming.trusted, incoming.key == CognitiveCare.ownerKey,
                  let grounding = decision.grounding, grounding.standing, grounding.source == .incoming,
                  let target = decision.reviewedTarget, !target.pending, target.id == decision.updatesId,
                  let topics = decision.contextTopics, !topics.isEmpty else { return }
            let words = MemoryManagerLane.unquotedHumanMessage(run.personWords)
            guard (redactedQuotes ? TurnSecretRedactor.redactText(words) : words).contains(grounding.evidence) else { return }
            var said = MemoryDataProvenance.turnMetadata(turnId: turnId, origin: origin)
            said["context_topics"] = .array(topics.map(JSONValue.string))
            do {
                try await memory.extendAgreement(target, statement: decision.statement, kind: decision.kind,
                    surface: run.surface, source: "\(MemoryManagerLane.sourcePrefix):\(sessionId)", turnMetadata: said,
                    context: MemoryWriteContext(turn: turn, senseReads: senseReads, telling: run.told(fromReply: false)))
            } catch MemoryStorageError.tombstoned {
                return
            } catch {
                run.stagingFailed = true
                nativeLog("MemoryV2: agreement occasion not kept: \(error)")
            }
            return
        }
        if isCorrection, decision.action == .add, let kept = existing.first(where: {
            $0.correctionSubject == decision.correctionSubject
                && MemoryStorage.contentHash($0.content) == MemoryStorage.contentHash(decision.statement)
        }) {
            var said = MemoryDataProvenance.turnMetadata(turnId: turnId, origin: origin)
            if let topics = decision.contextTopics, !topics.isEmpty { said["context_topics"] = .array(topics.map(JSONValue.string)) }
            do {
                try await memory.repeatCorrection(id: kept.id, source: "standing-correction:\(sessionId)",
                    turnMetadata: said,
                    context: MemoryWriteContext(turn: turn, senseReads: senseReads, telling: run.told(fromReply: decision.grounding?.source == .reply)))
            } catch {
                run.stagingFailed = true
                nativeLog("MemoryV2: repeated standing correction's turn not kept: \(error)")
            }
            return
        }
        await proposeDecision(run, decision, operation: operation, isCorrection: isCorrection,
                              supersededPending: supersededPending, updateTarget: updateTarget)
    }

    private func resolveUpdateTarget(_ run: MemoryInterpretationRun, _ decision: MemoryManagerDecision) async
        -> (supersededPending: ProposalRecord?, updateTarget: MemoryManagerExistingMemory?)? {
        let memory = run.memory, momentID = run.momentID
        var supersededPending: ProposalRecord?
        var updateTarget: MemoryManagerExistingMemory?
        if decision.action == .update {
            guard let target = decision.reviewedTarget, target.id == decision.updatesId else {
                run.stagingFailed = true
                nativeLog("MemoryV2: update in moment %@ has no reviewed target; left meant", momentID)
                return nil
            }
            if target.pending {
                guard let old = run.proposalsByID[target.id],
                      MemoryManagerLane.contentFingerprint(old.content) == target.fingerprint else {
                    run.stagingFailed = true
                    return nil
                }
                supersededPending = old
            } else {
                do {
                    if let row = try await memory.authorityRecord(id: target.id) {
                        updateTarget = MemoryManagerExistingMemory(id: row.id, content: row.text,
                            correctionSubject: row.extras?.objectValue?["correction_subject"]?.stringValue,
                            kind: row.memoryKind)
                    }
                } catch { run.stagingFailed = true; return nil }
            }
        }
        return (supersededPending, updateTarget)
    }

    private func proposeDecision(_ run: MemoryInterpretationRun, _ decision: MemoryManagerDecision, operation: String,
                                 isCorrection: Bool, supersededPending: ProposalRecord?,
                                 updateTarget: MemoryManagerExistingMemory?) async {
        let memory = run.memory, sessionId = run.sessionId, surface = run.surface, origin = run.origin, turnId = run.turnId
        let turn = run.turn, senseReads = run.senseReads, fromReply: Bool = run.fromReply
        let assistant = run.interpretation?.redactedQuotes == true ? TurnSecretRedactor.redactText(run.assistant) : run.assistant
        let incoming: (key: String, trusted: Bool) = run.incoming
        let replacedContent = updateTarget?.content ?? supersededPending?.content
        let screened: [String] = replacedContent.map { target in
            run.comparisons.filter { $0 != target }
        } ?? run.comparisons
        do {
            try Task.checkCancellation()
            if !isCorrection, try await Self.nearDuplicate(
                decision.statement, of: screened, memory: memory
            ) != nil {
                return
            }
            let keep = fromReply
                ? MemoryManagerLane.statementRejectionReason(decision, userMessage: "", assistantMessage: assistant ?? "") == nil
                : incoming.trusted && (!isCorrection || incoming.key == CognitiveCare.ownerKey)
            let proposal = try await memory.propose(
                content: decision.statement,
                source: "\(isCorrection ? "standing-correction" : MemoryManagerLane.sourcePrefix):\(sessionId)",
                confidence: decision.confidence,
                kind: decision.kind,
                supportingSessionIDs: [sessionId],
                recurrenceCount: 1,
                extraMetadata: MemoryManagerLane.metadata(
                    for: decision, sessionId: sessionId, surface: surface,
                    observedAt: origin?.occurredAt
                ).merging(MemoryDataProvenance.turnMetadata(turnId: turnId, origin: origin)) { current, _ in current }
                    .merging(MemoryDataProvenance.sourceMetadata(sessionId: origin?.sessionId ?? sessionId,
                        messageId: origin?.messageId, turnId: turnId, at: origin?.occurredAt ?? Date(),
                        speaker: decision.grounding?.source == .reply ? "self" : incoming.key,
                        words: decision.grounding?.evidence)) { current, _ in current }
                    .merging([Self.momentOperationKey: .string(operation)]) { current, _ in current },
                context: MemoryWriteContext(turn: turn, senseReads: senseReads, telling: run.told(fromReply: decision.grounding?.source == .reply))
            )
            run.comparisons.append(decision.statement)
            guard await finishPendingSupersession(supersededPending, by: proposal.id, memory: memory) else {
                run.stagingFailed = true
                run.staged.append(proposal)
                return
            }
            let candidate = AdaptiveCandidate(
                content: decision.statement,
                score: decision.confidence,
                kind: decision.kind
            )
            run.accepted.append(candidate)
            var kept = false
            if keep {
                do {
                    _ = try await memory.acceptProposal(id: proposal.id, context: MemoryWriteContext(turn: turn, senseReads: senseReads, telling: nil))
                    kept = true
                } catch {
                    nativeLog("MemoryV2: fact \(proposal.id) left for the agent's review, not kept: \(error)")
                }
            }
            if !kept { run.staged.append(proposal) }
            if isCorrection {
                if kept { run.savedCorrections += 1 } else { run.pendingCorrections += 1 }
            }
        } catch MemoryStorageError.tombstoned {
            return
        } catch {
            run.stagingFailed = true
            if isCorrection { run.failedCorrections += 1 }
            return
        }
    }

    private func finishPendingSupersession(_ old: ProposalRecord?, by successor: String,
                                          memory: MemoryStore) async -> Bool {
        guard let old, old.id != successor else { return true }
        do {
            guard try await memory.supersedeProposal(id: old.id, by: successor) else {
                nativeLog("MemoryV2: proposal \(old.id) could not be retired by \(successor)")
                return false
            }
            return true
        } catch {
            nativeLog("MemoryV2: pending statement \(old.id) not retired by its correction: \(error)")
            return false
        }
    }
    static func nearDuplicate(
        _ statement: String,
        of others: [String],
        memory: MemoryStore
    ) async throws -> Int? {
        guard !others.isEmpty else { return nil }
        let fold = TextNormalization.lowercaseWords
        let needle = fold(statement)
        if let exact = others.firstIndex(where: {
            fold($0) == needle && MemoryStorage.sameQuantityAndNegation(statement, $0)
        }) { return exact }
        let vectors = try await memory.embedForDerivedContext([statement] + others)
        guard vectors.count == others.count + 1, let query = vectors.first, !query.isEmpty else {
            throw MemoryV2Error.underlying("the duplicate check received \(vectors.count) of \(others.count + 1) vectors")
        }
        let cosine = VectorMath.CosineQuery(query)
        for (index, (other, vector)) in zip(others, vectors.dropFirst()).enumerated() {
            if MemoryStorage.semanticDuplicate(statement, other, similarity: cosine.score(vector)) { return index }
        }
        return nil
    }
}
