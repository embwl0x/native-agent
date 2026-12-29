import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import NativeAgentShared
// Blueprint: | `AdaptiveMemoryPromoter+Staging.swift` | Stage checked memory decisions and settle superseded proposals |
extension AdaptiveMemoryPromoter {
    static func reviewedResults(_ meaning: AfterTurnInterpretation, door: LivedMomentDoor, surface: String) async -> AfterTurnInterpretation {
        guard var memories = meaning.memories else { return meaning }
        let turns = Set(memories.compactMap(\.challenged?.turn))
        guard !turns.isEmpty else { return meaning }
        do {
            let read = try await TurnTracePersistLane(dataRootOverride: door.dataRoot).events(
                .init(subjects: Array(turns), kinds: ["mind.delivery", "tool.dispatch", "turn.part.helper"]))
            for index in memories.indices {
                guard var target = memories[index].challenged, let turn = target.turn else { continue }
                let events = read.events.filter { $0.turnId == turn }
                var through = target.at
                if let action = target.action {
                    let calls = events.filter {
                        let fields = $0.payload.objectValue
                        let receipt = fields?["receipt"]?.objectValue
                        return $0.kind == "tool.dispatch" && fields?["phase"] == .string("end")
                            && receipt?["id"] == .string(target.result) && receipt?["action"] == .string(action)
                    }
                    target.part = ToolNameAliases.authoredTool(action)
                    if calls.count == 1, let event = calls.first {
                        through = event.ts
                        let result = event.payload.objectValue?["receipt"]?.objectValue?["resultReceipt"]?.objectValue
                        let run = (result?["ability_run"] ?? result?["result"]?.objectValue?["ability_run"])?.objectValue
                        if let part = run?["id"]?.nonblankString, target.part == nil || target.part == part {
                            target.part = part
                            target.version = run?["version"]?.nonblankString
                        }
                    }
                } else {
                    let versions = Set(events.filter { $0.kind == "turn.part.helper" && $0.ts <= through }
                        .compactMap { $0.payload.objectValue?["version"]?.nonblankString })
                    if versions.count == 1 { target.version = versions.first }
                }
                if let agreement = memories[index].reviewedTarget, !agreement.pending {
                    let shown = events.filter { $0.kind == "mind.delivery" && $0.ts <= through }.compactMap(\.payload.objectValue)
                    let versions = shown.compactMap { $0["agreements"]?.objectValue?[agreement.id] }
                    if !versions.isEmpty {
                        do {
                            let records = try versions.map { try $0.decoded(as: RecalledMemory.self) }.filter { $0.recordID == agreement.id }
                            let verified = try await door.stillShown(records, surface)
                            if !verified.isEmpty { target.delivered = true }
                        } catch {
                            nativeLog("MemoryV2: challenged agreement delivery could not be verified: %@", error.localizedDescription)
                        }
                    } else if read.isClean, shown.contains(where: { $0["opening"] == .bool(true) && $0["agreements"]?.objectValue != nil }) {
                        target.delivered = false
                    }
                }
                memories[index].challenged = target
            }
            var resolved = meaning
            resolved.memories = memories
            return resolved
        } catch {
            nativeLog("MemoryV2: delivery and version of the challenged result unavailable: %@", error.localizedDescription)
            return meaning
        }
    }

    func stageFacts(_ run: MemoryInterpretationRun) async {
        let decisions: [MemoryManagerDecision] = run.decisions, memory = run.memory, moment = run.moment
        guard !decisions.isEmpty else { return }
        let momentID = run.momentID
        run.comparisons = run.existing.map(\.content) + run.pendingRows.map(\.content)
        let operations = decisions.indices.map { "\(moment.life)|\(momentID)|\($0)" }
        let targets = decisions.compactMap { decision -> String? in
            guard decision.action == .update, let target = decision.reviewedTarget, target.pending else { return nil }
            return target.id
        }
        do {
            for proposal in try await memory.proposalsForSettlement(operations: operations, targets: targets) {
                run.proposalsByID[proposal.id] = proposal
                if let op = proposal.metadata?.objectValue?[Self.momentOperationKey]?.stringValue { run.priorOps[op] = proposal }
            }
        } catch {
            run.stagingFailed = true
            stillOwed(momentID, error.localizedDescription)
            return
        }
        for (decision, operation) in zip(decisions, operations) {
            if run.stagingFailed { break }
            await stageDecision(run, decision, operation: operation)
        }
        if let failure = run.correctionProfileFailure {
            run.stagingFailed = true
            stillOwed(momentID, failure)
        }
    }

    private func stageDecision(_ run: MemoryInterpretationRun, _ decision: MemoryManagerDecision, operation: String) async {
        let memory = run.memory, momentID = run.momentID, turn = run.turn, senseReads = run.senseReads
        let fromReply: Bool = run.fromReply, incoming: (key: String, trusted: Bool) = run.incoming
        let origin = run.origin, sessionId = run.sessionId, user: String = run.user, isPeer: Bool = run.isPeer
        let originalHumanName = run.originalHumanName, turnId = run.turnId
        let redactedQuotes = run.interpretation?.redactedQuotes == true
        let assistant = redactedQuotes ? TurnSecretRedactor.redactText(run.assistant) : run.assistant
        guard let resolved = await resolveUpdateTarget(run, decision) else { return }
        let supersededPending = resolved.supersededPending, updateTarget = resolved.updateTarget
        guard decision.action != .skip, decision.confidence >= MemoryManagerLane.confidenceFloor else { return }
        guard decision.grounding != nil else {
            run.stagingFailed = true
            nativeLog("MemoryV2: decision in moment %@ has no attributed grounding; left meant", momentID)
            return
        }
        if decision.action == .restate {
            guard let target = decision.reviewedTarget, target.id == decision.updatesId else { return }
            await recordRestatement(run, review: correctionReview(run, decision, agreement: target), kind: decision.kind)
            return
        }
        if decision.action == .ended {
            await endFact(run, decision)
            return
        }
        if decision.plan != nil {
            guard !fromReply, decision.grounding?.source == .incoming, decision.grounding?.attribution == .speaker else { return }
        }
        let isCorrection = decision.kind == "correction"
        let keep = fromReply
            ? MemoryManagerLane.statementRejectionReason(decision, userMessage: "", assistantMessage: assistant ?? "") == nil
            : incoming.trusted && (!isCorrection || incoming.key == CognitiveCare.ownerKey)
        if let prior = run.priorOps[operation] {
            if supersededPending != nil, let target = decision.reviewedTarget {
                do { try await memory.replayReplacement(target, successor: prior.id, operation: operation) }
                catch is MemoryStorage.StalePendingReplacement { return }
                catch {
                    run.stagingFailed = true
                    nativeLog("MemoryV2: pending replacement could not be settled: \(error)")
                    return
                }
            }
            if prior.status == "pending", keep, await accept(prior, run) {
                run.accepted.append(AdaptiveCandidate(content: decision.statement, score: decision.confidence, kind: decision.kind))
                if isCorrection { run.savedCorrections += 1 }
            }
            return
        }
        if isCorrection {
            guard let sourceDate = origin?.occurredAt, origin?.sessionId == sessionId, let subject = decision.correctionSubject else {
                run.failedCorrections += 1
                nativeLog("MemoryV2: standing correction not saved: originating turn or subject unavailable")
                return
            }
            if let created = updateTarget?.createdAt ?? supersededPending?.createdAt {
                let observed = updateTarget?.observedAt ?? supersededPending?.metadata?.objectValue?["observed_at"]?.stringValue
                do {
                    try MemoryStorage.checkCorrectionTarget(updateTarget?.extras ?? supersededPending?.metadata,
                        created: created, observed: observed, subject: subject, at: sourceDate)
                } catch {
                    run.failedCorrections += 1
                    nativeLog("MemoryV2: standing correction not saved: \(error)")
                    return
                }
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
        if let on = decision.plan?.on, let due = MemoryDueDateStamp.due(on), due.dayEnds <= origin?.occurredAt ?? Date() { return }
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
        await proposeDecision(run, decision, operation: operation, keep: keep,
                              supersededPending: supersededPending, updateTarget: updateTarget)
    }

    private func correctionReview(_ run: MemoryInterpretationRun, _ decision: MemoryManagerDecision,
                                  agreement: MemoryManagerReviewedTarget?) -> CorrectionReview? {
        guard !run.isPeer, !run.fromReply, !run.turn.untrustedSteering, run.incoming.trusted, run.incoming.key == CognitiveCare.ownerKey,
              run.origin?.occurredAt != nil, run.origin?.sessionId == run.sessionId,
              let grounding = decision.grounding, grounding.standing, grounding.eligible,
              grounding.source == .incoming, grounding.attribution == .speaker,
              grounding.evidence.trimmedNonEmpty != nil, run.personWords.contains(grounding.evidence),
              MemoryManagerLane.unquotedHumanMessage(run.personWords).contains(grounding.evidence),
              !ContextSecretContentPolicy.containsSecretLikeContent(grounding.evidence) else { return nil }
        return CorrectionReview(agreement: agreement, evidence: grounding.evidence, target: decision.challenged)
    }

    private func recordRestatement(_ run: MemoryInterpretationRun, review: CorrectionReview?, kind: String, limit: JSONValue? = nil) async {
        guard let review, let target = review.agreement else { return }
        var metadata = MemoryDataProvenance.turnMetadata(turnId: run.turnId, origin: run.origin)
        metadata[MemoryLimit.key] = limit
        do {
            if try await run.memory.repeatCorrection(target, kind: kind, surface: run.surface, turnMetadata: metadata, review: review,
                context: MemoryWriteContext(turn: run.turn, senseReads: run.senseReads, telling: run.told(fromReply: false))) {
                run.savedCorrections += 1
            }
        } catch {
            run.stagingFailed = true
            nativeLog("MemoryV2: repeated standing correction's turn not kept: \(error)")
        }
    }

    private func endFact(_ run: MemoryInterpretationRun, _ decision: MemoryManagerDecision) async {
        let incoming: (key: String, trusted: Bool) = run.incoming, fromReply: Bool = run.fromReply, user: String = run.user
        guard fromReply || incoming.trusted, let grounding = decision.grounding,
              let target = decision.reviewedTarget, !target.pending, target.id == decision.updatesId,
              !MemoryKindStamp.agreementKinds.contains(decision.kind)
                || (grounding.source == .incoming && incoming.key == CognitiveCare.ownerKey) else { return }
        if decision.kind == "schedule", grounding.source == .reply {
            guard !fromReply, !run.isPeer, incoming.key == CognitiveCare.ownerKey,
                  let recorded = run.moment.input?.turn, Self.personSpoke(recorded) else { return }
            let delivered = run.judging ? run.replyDelivered : await replyDelivered(recorded)
            guard delivered else { return }
        }
        let redacted = run.interpretation?.redactedQuotes == true
        let said = redacted ? TurnSecretRedactor.redactText(user) : user
        let reply = redacted ? TurnSecretRedactor.redactText(run.assistant) : run.assistant
        guard MemoryManagerLane.groundingRejectionReason(decision, userMessage: fromReply ? "" : said, assistantMessage: reply ?? "") == nil else { return }
        do {
            let told = grounding.source == .reply
            try await run.memory.endMemory(id: target.id, fingerprint: target.fingerprint, ending: .init(
                at: (told ? run.moment.input?.turn?.repliedAt : nil) ?? run.origin?.occurredAt ?? Date(), by: told ? "self" : incoming.key,
                words: grounding.evidence, session: run.origin?.sessionId ?? run.sessionId, message: told ? nil : run.origin?.messageId),
                context: MemoryWriteContext(turn: run.turn, senseReads: run.senseReads, telling: nil))
        } catch {
            run.stagingFailed = true
            nativeLog("MemoryV2: a finished memory was not ended: \(error)")
        }
    }

    private func resolveUpdateTarget(_ run: MemoryInterpretationRun, _ decision: MemoryManagerDecision) async
        -> (supersededPending: ProposalRecord?, updateTarget: MemoryRecord?)? {
        let memory = run.memory, momentID = run.momentID
        var supersededPending: ProposalRecord?
        var updateTarget: MemoryRecord?
        if decision.action == .update {
            guard let target = decision.reviewedTarget, target.id == decision.updatesId else {
                run.stagingFailed = true
                nativeLog("MemoryV2: update in moment %@ has no reviewed target; left meant", momentID)
                return nil
            }
            if target.pending {
                guard let old = run.proposalsByID[target.id] else { return nil }
                supersededPending = old
            } else {
                do {
                    guard let row = try await memory.authorityRecord(id: target.id),
                          MemoryManagerLane.contentFingerprint(row.text) == target.fingerprint else { return nil }
                    updateTarget = row
                } catch { run.stagingFailed = true; return nil }
            }
        }
        return (supersededPending, updateTarget)
    }

    private func proposeDecision(_ run: MemoryInterpretationRun, _ decision: MemoryManagerDecision, operation: String,
                                 keep: Bool, supersededPending: ProposalRecord?,
                                 updateTarget: MemoryRecord?) async {
        let memory = run.memory, sessionId = run.sessionId, surface = run.surface, origin = run.origin, turnId = run.turnId
        let turn = run.turn, senseReads = run.senseReads, fromReply: Bool = run.fromReply
        let isCorrection = decision.kind == "correction"
        let incoming: (key: String, trusted: Bool) = run.incoming
        let replacedContent = updateTarget?.text ?? supersededPending?.content
        do {
            try Task.checkCancellation()
            let words = MemoryStorage.sameWordsKey(decision.statement)
            if !isCorrection, run.comparisons.contains(where: {
                $0 != replacedContent && MemoryStorage.sameWordsKey($0) == words
            }) { return }
            var source = MemoryDataProvenance.sourceMetadata(sessionId: origin?.sessionId ?? sessionId,
                messageId: origin?.messageId, turnId: turnId, at: origin?.occurredAt ?? Date(),
                speaker: decision.grounding?.source == .reply ? "self" : incoming.key, words: decision.grounding?.evidence)
            let heldLimit = (updateTarget?.extras ?? supersededPending?.metadata)?.objectValue?[MemoryLimit.key]
            let checksLimit = heldLimit?.objectValue != nil || (decision.limit != nil && decision.limit != .plain)
            let repeated = isCorrection && decision.action == .add ? run.existing.first {
                MemoryKindStamp.agreementKinds.contains($0.kind ?? "") &&
                    MemoryStorage.contentHash($0.content) == MemoryStorage.contentHash(decision.statement)
            } : nil
            let agreement = repeated.map {
                MemoryManagerReviewedTarget(id: $0.id, fingerprint: MemoryManagerLane.contentFingerprint($0.content), pending: false)
            } ?? decision.reviewedTarget
            let review = isCorrection || checksLimit ? correctionReview(run, decision, agreement: agreement) : nil
            if checksLimit {
                guard let limit = decision.limit, let at = origin?.occurredAt, review != nil,
                      limit.stamp(&source, words: run.personWords, at: at) else { return }
                if let held = supersededPending?.metadata?.objectValue { MemoryLimit.carry(from: held, into: &source) }
            }
            if let repeated {
                await recordRestatement(run, review: review, kind: repeated.kind ?? decision.kind, limit: source[MemoryLimit.key] ?? .null)
                return
            }
            if !fromReply, !run.isPeer, incoming.trusted, incoming.key == CognitiveCare.ownerKey,
               let grounding = decision.grounding, grounding.source == .incoming, grounding.attribution == .speaker,
               run.personWords.contains(grounding.evidence), !ContextSecretContentPolicy.containsSecretLikeContent(grounding.evidence),
               let names = MemoryPersonNames.checked(grounding.person, evidence: source["evidence"]) {
                source[MemoryPersonNames.key] = .array(names.map(JSONValue.string))
            }
            var context = MemoryWriteContext(turn: turn, senseReads: senseReads, telling: run.told(fromReply: decision.grounding?.source == .reply))
            if isCorrection { context.correctionReview = review }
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
                    .merging(source) { current, _ in current }
                    .merging([Self.momentOperationKey: .string(operation)]) { current, _ in current },
                replacing: supersededPending == nil ? nil : decision.reviewedTarget, context: context
            )
            run.comparisons.append(decision.statement)
            run.accepted.append(AdaptiveCandidate(content: decision.statement, score: decision.confidence, kind: decision.kind))
            let kept = keep ? await accept(proposal, run) : false
            if !kept { run.staged.append(proposal) }
            if isCorrection {
                if kept { run.savedCorrections += 1 } else { run.pendingCorrections += 1 }
            }
        } catch is MemoryStorage.StalePendingReplacement {
            return
        } catch MemoryStorageError.tombstoned {
            return
        } catch {
            run.stagingFailed = true
            if isCorrection { run.failedCorrections += 1 }
            return
        }
    }

    private func accept(_ proposal: ProposalRecord, _ run: MemoryInterpretationRun) async -> Bool {
        do {
            _ = try await run.memory.acceptProposal(id: proposal.id, context: MemoryWriteContext(turn: run.turn, senseReads: run.senseReads, telling: nil))
            return true
        } catch {
            nativeLog("MemoryV2: fact \(proposal.id) left for the agent's review, not kept: \(error)")
            return false
        }
    }
}
