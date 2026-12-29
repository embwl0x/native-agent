import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import NativeAgentShared
// Blueprint: | `AdaptiveMemoryPromoter+Interpretation.swift` | Interpret each checked moment, giving way while a user is waiting, with eligible pins, corrections and recall |
extension AdaptiveMemoryPromoter {
    func interpretMemoryManager(
        memory: MemoryStore,
        userMessage: String,
        assistantMessage: String,
        sessionId: String,
        surface: String,
        origin: AfterTurnOrigin?,
        turnId: String?,
        momentID: String,
        turn: Turn,
        senseReads: SenseTurnReads?,
        storedMeaning: AfterTurnInterpretation? = nil,
        held: Bool = false,
        retryJudgment: Bool = false,
        promiseMatchingHeld: Bool = false
    ) async -> AdaptiveMemoryObservation {
        do { try await UserWaiting.shared.giveWay(.memoryReading, serving: .upkeep) }
        catch { return Self.empty(.skipped) }
        let liveRoot: URL? = if held { nil } else { await memory.owningDataRoot() }
        guard let momentDoor = door, let moment = await momentDoor.moment(momentID), let recordedTurn = moment.input?.turn,
              moment.state != .lived, moment.state != .refused else { return Self.empty(.unavailable) }
        if !held, let recorded = moment.meaning {
            guard let meaning = Self.decodedMeaning(recorded) else {
                nativeLog("MemoryV2: moment %@ has an unreadable meaning or input; left as it is", momentID)
                return Self.empty(.failed)
            }
            return await replayRecorded(moment, turn: recordedTurn, dataRoot: momentDoor.dataRoot, memory: memory, meaning: meaning)
        }
        let speaker = Self.otherSpeaker(recordedTurn.attribution, standing: recordedTurn.standingAgentName,
            envelope: TurnEnvelope.fromPersistedMetadata(recordedTurn.envelope), surface: recordedTurn.surface,
            words: recordedTurn.user, attested: recordedTurn.userSpeakerAttested == true)
        if !held, recordedTurn.heardWaits?.isEmpty ?? true {
            guard speaker == nil, recordedTurn.standingAgentName == nil, let liveRoot, self.memory === memory,
                  SessionConversation.kind(sessionId, dataRoot: liveRoot, includingArchived: true)?.isPersonConversation == true else {
                Self.whyInterpretation(turn: turnId ?? origin?.runId ?? origin?.messageId ?? momentID, session: sessionId, surface: surface,
                    route: TurnEnvelope.current(turn: turn, surface: surface).replyRoute,
                    outcome: "deferred: not the user's turn; left owed, judged when the agent is idle", heldTurn: turn)
                return Self.empty(.deferred)
            }
        }
        let careWake = recordedTurn.isCareWake
        let recordedShare: MomentShare = recordedTurn.settlesOnly == true ? .settlement : .whole
        let run = MemoryInterpretationRun(speaker: speaker, memory: memory, userMessage: userMessage,
            assistantMessage: assistantMessage, sessionId: sessionId, surface: surface, origin: origin, turnId: turnId,
            standingAgent: recordedTurn.standingAgentName != nil, momentID: momentID, turn: turn, senseReads: senseReads, storedMeaning: storedMeaning,
            held: held, momentDoor: momentDoor, moment: moment, careWake: careWake, recordedShare: recordedShare,
            retryJudgment: retryJudgment, promiseMatchingHeld: promiseMatchingHeld)
        if let ended = await readSettlementEvidence(run) { return ended }
        if let ended = await readShareAndContext(run) { return ended }
        if let ended = await readSpeakerAndPolicy(run) { return ended }
        if let ended = await readStandingFacts(run) { return ended }
        await readShown(run)
        if let ended = await judge(run) { return ended }
        if let ended = await recordMeaning(run) { return ended }
        return await applyMeaning(run)
    }

    private static func empty(_ status: MemorySemanticExtractionStatus) -> AdaptiveMemoryObservation {
        AdaptiveMemoryObservation(proposals: [], extraction: .init(candidates: [], semanticStatus: status))
    }

    private func settleWhole(_ run: MemoryInterpretationRun, _ reason: String) async { await run.momentDoor.refuse(run.momentID, reason) }

    private func beforeJudgment(_ run: MemoryInterpretationRun, _ cause: OwedCause, route: String?? = nil) async -> OwedBasis? {
        guard run.judging else { return nil }
        return await readBasis(run.moment, cause: cause, door: run.momentDoor, route: route)
    }

    final class MemoryInterpretationRun {
        let speaker: String?
        let memory: MemoryStore
        let userMessage: String
        let assistantMessage: String
        let sessionId: String
        let surface: String
        let origin: AfterTurnOrigin?
        let turnId: String?
        let standingAgent: Bool
        let momentID: String
        let turn: Turn
        let senseReads: SenseTurnReads?
        let storedMeaning: AfterTurnInterpretation?
        let held: Bool
        let retryJudgment: Bool
        let promiseMatchingHeld: Bool
        let momentDoor: LivedMomentDoor
        let moment: CognitiveLivedMoment
        let careWake: Bool
        let recordedShare: MomentShare
        var completedActs: [MemoryManagerAct] = []
        var completedActsUnavailable: String?
        var user: String!
        var assistant: String!
        var personWords: String!
        var replyDelivered = false
        var callerReply: String?
        var openMoments: [DeskItem] = []
        var openMomentsUnavailable: String?
        var deskBasis: OwedBasis?
        var context: AfterTurnContext?
        var factsOnly: Bool!
        var isPeer: Bool!
        var originalHumanName: String?
        var fromReply: Bool!
        var incoming: (key: String, trusted: Bool)!
        var factsEnabled = false
        var existing: [MemoryManagerExistingMemory] = []
        var standing = 0
        var recalled: AskedRecall?
        var memoryBasis: OwedBasis?
        var pendingRows: [ProposalRecord] = []
        var factsReadable = true
        var blockedJudgments: [AfterTurnPart: String] = [:]
        var interpretation: AfterTurnInterpretation?
        var newJudgment: (AfterTurnInterpretation, String)?
        var decisions: [MemoryManagerDecision] = []
        var applicationFailed = false
        var staged: [ProposalRecord] = []
        var accepted: [AdaptiveCandidate] = []
        var savedCorrections = 0
        var pendingCorrections = 0
        var failedCorrections = 0
        var correctionProfileFailure: String?
        var stagingFailed = false
        var comparisons: [String] = []
        var priorOps: [String: ProposalRecord] = [:]
        var proposalsByID: [String: ProposalRecord] = [:]

        init(speaker: String?, memory: MemoryStore, userMessage: String, assistantMessage: String, sessionId: String,
             surface: String, origin: AfterTurnOrigin?, turnId: String?, standingAgent: Bool, momentID: String, turn: Turn,
             senseReads: SenseTurnReads?, storedMeaning: AfterTurnInterpretation?, held: Bool, momentDoor: LivedMomentDoor,
             moment: CognitiveLivedMoment, careWake: Bool, recordedShare: MomentShare, retryJudgment: Bool, promiseMatchingHeld: Bool) {
            self.speaker = speaker
            self.memory = memory
            self.userMessage = userMessage
            self.assistantMessage = assistantMessage
            self.sessionId = sessionId
            self.surface = surface
            self.origin = origin
            self.turnId = turnId
            self.standingAgent = standingAgent
            self.momentID = momentID
            self.turn = turn
            self.senseReads = senseReads
            self.storedMeaning = storedMeaning
            self.held = held
            self.retryJudgment = retryJudgment
            self.promiseMatchingHeld = promiseMatchingHeld
            self.momentDoor = momentDoor
            self.moment = moment
            self.careWake = careWake
            self.recordedShare = recordedShare
        }

        var judgmentRejections: [AfterTurnPart: String] { retryJudgment ? storedMeaning?.rejections ?? [:] : [:] }
        var judging: Bool { AfterTurnPart.judged.contains(where: judges) }

        func judges(_ part: AfterTurnPart) -> Bool {
            (storedMeaning == nil || judgmentRejections[part] != nil) && blockedJudgments[part] == nil
        }

        func blockJudgment(_ part: AfterTurnPart, because words: String) {
            guard judges(part) else { return }
            blockedJudgments[part] = judgmentRejections[part] ?? String(TurnSecretRedactor.redactText(words).prefix(480))
        }

        func unsettled(_ part: AfterTurnPart) -> Bool {
            moment.partProgress[part]?.settled != true && (judgmentRejections.isEmpty || judgmentRejections[part] != nil)
        }

        func told(fromReply reply: Bool) -> MemoryRoot.Telling {
            let incoming: (key: String, trusted: Bool) = self.incoming
            if reply || incoming.key == "self" { return MemoryRoot.Telling(how: .noticed) }
            if let author = moment.input?.turn?.attribution { return author.telling(dataRoot: momentDoor.dataRoot) }
            if incoming.key == CognitiveCare.ownerKey { return MemoryDataProvenance.toldByPerson(dataRoot: momentDoor.dataRoot) }
            return MemoryRoot.Telling(how: .told, by: PeerDataTaint.sourceName(momentDoor.dataRoot, incoming.key) ?? incoming.key)
        }
    }

    private func readSettlementEvidence(_ run: MemoryInterpretationRun) async -> AdaptiveMemoryObservation? {
        let moment = run.moment, momentDoor = run.momentDoor, momentID = run.momentID
        let surface = run.surface, sessionId = run.sessionId, turnId = run.turnId, turn = run.turn, recordedShare = run.recordedShare
        let origin = run.origin, userMessage = run.userMessage, assistantMessage = run.assistantMessage
        var completedActs: [MemoryManagerAct] = []
        var completedActsUnavailable: String?
        if run.judges(.settled) || run.judges(.promises) {
            do {
                guard let recorded = moment.input?.turn else {
                    throw ToolFailureError("The moment has no recorded turn for its completed acts.", effects: .none)
                }
                completedActs = try await MemoryManagerAct.completedActs(recorded, dataRoot: momentDoor.dataRoot)
            } catch {
                if Self.isCancellation(error) {
                    return AdaptiveMemoryObservation(proposals: [], extraction: .init(candidates: [], semanticStatus: .failed,
                        failure: AfterTurnMemoryFailure(reason: .cancelled,
                            recovery: error.localizedDescription, model: nil, surface: surface)))
                }
                if recordedShare == .settlement, run.storedMeaning == nil {
                    return AdaptiveMemoryObservation(proposals: [], extraction: .init(candidates: [], semanticStatus: .failed,
                        failure: AfterTurnMemoryFailure(reason: .provider,
                            recovery: "Completed acts could not be read; settlement remains owed: " + error.localizedDescription,
                            model: nil, surface: surface)))
                }
                if recordedShare == .settlement {
                    run.blockJudgment(.settled, because: "Completed acts could not be read: " + error.localizedDescription)
                }
                completedActsUnavailable = error.localizedDescription
                TurnTraceBus.fire(TurnTraceEvent(turnId: turnId ?? momentID, kind: "memory.promise.evidence",
                    sessionId: sessionId, surface: surface,
                    payload: .object(["unavailable": .string(error.localizedDescription)]), turn: turn))
            }
        }
        let user = origin?.userMessage ?? userMessage
        let assistant = assistantMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        let personWords = recordedShare == .whole ? (moment.input?.turn).map(Self.settlementWords) ?? "" : ""
        var replyDelivered = false
        if recordedShare == .whole, let recorded = moment.input?.turn,
           run.judges(.promises) || run.judges(.settled) || run.judges(.cares) || run.judges(.memories) {
            replyDelivered = await self.replyDelivered(recorded)
            if run.judges(.promises) || run.judges(.settled), let runID = recorded.runId, recorded.repliedAt != nil,
               let envelope = TurnEnvelope.fromPersistedMetadata(recorded.envelope),
               AgentBridgeCompletionRoute.Kind(surface: envelope.replyRoute.surface) == .callerResult,
               let heard = envelope.answerExperienceID {
                do {
                    if let answer = try ExperienceStore.at(momentDoor.dataRoot).recordedExperience(Experience.answer(run: runID)),
                       answer.kind == .answer, answer.cause.first == heard,
                       let delivery = answer.owes["deliver:conversation"], delivery.phase == .accepted,
                       delivery.to == "conversation:" + recorded.sessionId, delivery.evidence != nil {
                        run.callerReply = answer.face?.words.trimmedNonEmpty
                    }
                } catch {
                    for part in [AfterTurnPart.promises, .settled] {
                        run.blockJudgment(part, because: "Caller delivery could not be read: " + error.localizedDescription)
                    }
                }
            }
        }
        var openMoments: [DeskItem] = []
        var openMomentsUnavailable: String? = "Not read: no part asked for here judges them."
        if run.judges(.settled) || run.judges(.promises) {
            run.deskBasis = await beforeJudgment(run, .desk)
            do {
                let items = try await DeskStore(dataRoot: momentDoor.dataRoot).liveState().items
                if (run.careWake || recordedShare == .settlement), completedActsUnavailable == nil {
                    openMoments = completedActs.isEmpty ? [] : items.filter { MemoryManagerAct.canSettle($0, with: completedActs) }
                } else if !run.careWake, recordedShare == .whole, run.judges(.promises), !assistant.isEmpty {
                    openMoments = items.filter(MyQueue.carries)
                } else {
                    openMoments = items.filter { MyQueue.entry($0) != nil }
                }
                if recordedShare == .whole, let heard = moment.input?.turn?.heardWaits, !heard.isEmpty {
                    let ids = Set(heard)
                    let current = items.filter { ids.contains($0.handle) && MyQueue.entry($0) != nil }
                    openMoments = current + openMoments.filter { !ids.contains($0.handle) }
                }
                openMomentsUnavailable = nil
            } catch {
                if Self.isCancellation(error) || recordedShare == .settlement && run.storedMeaning == nil {
                    let cancelled = Self.isCancellation(error)
                    if !cancelled {
                        await waitForChange(momentID, since: run.deskBasis, cause: .desk, words: error.localizedDescription)
                    }
                    return AdaptiveMemoryObservation(proposals: [], extraction: .init(candidates: [], semanticStatus: .failed,
                        failure: AfterTurnMemoryFailure(reason: cancelled ? .cancelled : .provider,
                            recovery: "Open moments could not be read; settlement remains owed: " + error.localizedDescription,
                            model: nil, surface: surface)))
                }
                openMomentsUnavailable = error.localizedDescription
                for part in [AfterTurnPart.promises, .settled] {
                    run.blockJudgment(part, because: "Open moments could not be read: " + error.localizedDescription)
                }
            }
        }
        run.completedActs = completedActs
        run.completedActsUnavailable = completedActsUnavailable
        run.user = user
        run.assistant = assistant
        run.personWords = personWords
        run.replyDelivered = replyDelivered
        run.openMoments = openMoments
        run.openMomentsUnavailable = openMomentsUnavailable
        return nil
    }

    private func readShareAndContext(_ run: MemoryInterpretationRun) async -> AdaptiveMemoryObservation? {
        let completedActs = run.completedActs, openMoments = run.openMoments, storedMeaning = run.storedMeaning
        let recordedShare = run.recordedShare, user: String = run.user, assistant: String = run.assistant
        let replyDelivered = run.replyDelivered, moment = run.moment, origin = run.origin, sessionId = run.sessionId
        let momentID = run.momentID, momentDoor = run.momentDoor, surface = run.surface
        if recordedShare != .settlement || storedMeaning == nil {
            guard await self.share(whole: recordedShare == .whole, settles: { !completedActs.isEmpty && !openMoments.isEmpty }) != nil else {
                await settleWhole(run, "a turn without an incoming message settled nothing")
                return Self.empty(.skipped)
            }
            guard !user.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !completedActs.isEmpty
                || (replyDelivered && !openMoments.isEmpty) || storedMeaning != nil else {
                await settleWhole(run, "no incoming words")
                return Self.empty(.emptyInput)
            }
        }
        let factsOnly = moment.input?.factsOnly == true
        let contextParts = AfterTurnPart.cognition + [.memories]
        let readsContext = contextParts.contains {
            run.judges($0) || (run.unsettled($0) && storedMeaning?.accepted($0) == true)
        }
        run.factsOnly = factsOnly
        if !factsOnly, readsContext {
            guard let origin, origin.sessionId == sessionId else {
                let words = "The recorded moment has no matching turn origin; repair that row."
                for part in contextParts { run.blockJudgment(part, because: words) }
                run.factsReadable = false
                stillOwed(momentID, words)
                return nil
            }
            let requested = Set(AfterTurnPart.judged.filter(run.judges))
            do {
                do {
                    run.context = try await momentDoor.prepare(momentID, origin, assistant, requested)
                } catch LivedMomentPreparationFailure.embedding(let words) where requested.contains(.cares) {
                    run.blockJudgment(.cares, because: words)
                    run.context = try await momentDoor.prepare(momentID, origin, assistant, requested.subtracting([.cares]))
                }
            } catch {
                if Self.isCancellation(error) {
                    return AdaptiveMemoryObservation(proposals: [], extraction: .init(candidates: [], semanticStatus: .failed,
                        failure: AfterTurnMemoryFailure(reason: .cancelled, recovery: "Context preparation was cancelled; due on the next drain.",
                            model: nil, surface: surface)))
                }
                for part in contextParts { run.blockJudgment(part, because: error.localizedDescription) }
                run.factsReadable = false
                stillOwed(momentID, error.localizedDescription)
            }
        }
        return nil
    }

    private func readSpeakerAndPolicy(_ run: MemoryInterpretationRun) async -> AdaptiveMemoryObservation? {
        let surface = run.surface, speaker = run.speaker, context = run.context, momentID = run.momentID, careWake = run.careWake
        let share = run.recordedShare, assistant: String = run.assistant
        let settlement = share == .settlement, sessionId = run.sessionId, momentDoor = run.momentDoor
        let source = context?.event.sourceClass ?? run.moment.input?.deferred?.event.sourceClass
        let attribution = run.moment.input?.turn?.attribution
        let other = attribution.map { $0.speaker != .owner } ?? (speaker != nil || source == .imported)
        let author = MemoryDataProvenance.author(surface: surface, peer: other)
        let isPeer = author != "user"
        if !isPeer, run.judging || (run.unsettled(.memories) && run.storedMeaning?.memories != nil) {
            do { run.originalHumanName = try personName?() }
            catch {
                if Self.isCancellation(error) { return Self.empty(.deferred) }
                let words = "The user's saved profile could not be read: " + error.localizedDescription
                run.blockJudgment(.memories, because: words)
                run.factsReadable = false
                stillOwed(momentID, words)
            }
        }
        let fromReply = author == "app" || attribution?.speakerKey == "self" || careWake || settlement
        let incoming: (key: String, trusted: Bool)
        if fromReply {
            incoming = ("self", false)
        } else if let attribution {
            let key = attribution.speakerKey
            incoming = (key, attribution.trustedSpeaker(PeerDataTaint.ownerTrusts(momentDoor.dataRoot, key)))
        } else {
            incoming = Self.unattributedSpeaker(isPeer: isPeer, speaker: speaker,
                envelope: TurnEnvelope.fromPersistedMetadata(run.moment.input?.turn?.envelope), sessionId: sessionId, dataRoot: momentDoor.dataRoot)
        }
        var factsEnabled = false
        if share == .whole, !careWake, !assistant.isEmpty, run.unsettled(.memories), run.factsReadable {
            let authorityBasis = await beforeJudgment(run, .trust)
            do { factsEnabled = try await promotionPolicyEnabled() }
            catch {
                let unavailable = await unavailablePromotionPolicy(error, surface: surface, momentID: momentID, basis: authorityBasis)
                if Self.isCancellation(error) { return unavailable }
                run.blockJudgment(.memories, because: error.localizedDescription)
                run.factsReadable = false
            }
        }
        guard factsEnabled || context != nil || settlement || run.storedMeaning != nil || !run.blockedJudgments.isEmpty else {
            await settleWhole(run, "nothing to interpret")
            return Self.empty(.skipped)
        }
        run.isPeer = isPeer
        run.fromReply = fromReply
        run.incoming = incoming
        run.factsEnabled = factsEnabled
        return nil
    }

    private func readStandingFacts(_ run: MemoryInterpretationRun) async -> AdaptiveMemoryObservation? {
        let factsEnabled = run.factsEnabled, memory = run.memory, user: String = run.user, assistant: String = run.assistant
        let surface = run.surface, momentID = run.momentID, momentDoor = run.momentDoor
        var existing: [MemoryManagerExistingMemory] = []
        var standing = 0
        var pendingRows: [ProposalRecord] = []
        var factsFailure: Error?
        if factsEnabled, run.factsReadable {
            run.memoryBasis = await beforeJudgment(run, .memory)
            do {
                let appPrompt = run.fromReply == true
                let recorded = run.moment.input?.turn
                let attribution = recorded?.attribution
                let principal = appPrompt ? nil : recorded?.originPrincipal
                let owner = !appPrompt && !run.isPeer && (attribution.map { $0.speaker == .owner } ?? (principal == "person"))
                let envelope = TurnEnvelope.fromPersistedMetadata(recorded?.envelope)
                let admission = run.moment.input?.deferred
                let admittedLive = admission?.admittedLive ?? (admission?.outcomeKey != nil)
                let anchor: String?
                if owner, run.personWords.trimmedNonEmpty != nil, user.count < 240,
                   !PeerTurnEffectPolicy.isPeerBridge(surface: surface), admittedLive,
                   let caring = run.context?.caring, !caring.relayed, caring.session == run.sessionId,
                   let prior = caring.context.last?.text.trimmedNonEmpty {
                    anchor = String(TurnSecretRedactor.redactText(prior).prefix(240))
                } else { anchor = nil }
                let replyToPerson = run.replyDelivered && owner
                let replyToContact: String?
                if attribution == nil, let route = envelope?.deliveryRoute, route.surface == "caller-result",
                   let id = route.destinationId, UUID(uuidString: id) != nil {
                    replyToContact = PeerDataTaint.sourceName(momentDoor.dataRoot, "peer:" + id)?.trimmedNonEmpty
                } else { replyToContact = nil }
                let query = MemoryV2RecallRequest(text: "\(user)\n\(assistant)", topK: MemoryManagerLane.recallTopK, surface: surface)
                func evidence(_ record: MemoryRecord) -> MemoryManagerExistingMemory {
                    MemoryManagerExistingMemory(id: record.id, content: record.text,
                        correctionSubject: record.extras?.objectValue?["correction_subject"]?.stringValue, kind: record.memoryKind, metadata: record.extras)
                }
                let recalled = try await memory.recallPage(query) { names in
                    let speaker: String?
                    if let attribution {
                        speaker = attribution.speakerName(dataRoot: momentDoor.dataRoot, user: names.user, agent: names.agent)
                    } else {
                        speaker = Self.unattributedName(principal: principal, envelope: envelope, names: names, dataRoot: momentDoor.dataRoot)
                    }
                    let addressed = replyToPerson ? names.user : (attribution?.observationSource == .imported ? speaker : replyToContact)
                    let incoming = MemoryRecallQueryExpansion.rewrite(user, speaker: speaker, addressee: appPrompt ? nil : names.agent)
                    let reply = MemoryRecallQueryExpansion.rewrite(assistant, speaker: names.agent, addressee: addressed)
                    guard incoming != nil || reply != nil || anchor != nil else { return nil }
                    return ([incoming ?? user] + (anchor.map { [$0] } ?? []) + [reply ?? assistant]).joined(separator: "\n")
                }.hits.map { evidence($0.memory.record) }
                let now = Date()
                let eligible = try await memory.standingMemoryCandidates().filter {
                    $0.status == "active"
                        && !MemoryStorage.metadataFlag($0.extras, MemoryStorage.pendingAdmissionKey)
                        && MemoryRecallScoring.hasStarted(validFrom: $0.validFrom, at: now)
                        && MemoryRecordDisclosurePolicy.classify($0, at: now)?.permits(surface: surface, personaID: nil) == true
                }
                var standingRecords = eligible.filter { $0.pinned == true }.sorted {
                    ($0.createdAt, $0.id) < ($1.createdAt, $1.id)
                }
                for record in eligible.filter({ $0.memoryKind == "correction" })
                    .sorted(by: { $0.createdAt > $1.createdAt }).prefix(24) where record.pinned != true {
                    standingRecords.append(record)
                }
                existing = standingRecords.map(evidence)
                standing = existing.count
                let plans = owner
                    ? try await memory.standingPlans(shownTo: surface).prefix(MemoryManagerLane.planCap).map {
                        MemoryManagerExistingMemory(id: $0.id, content: $0.statement, kind: "schedule")
                    } : []
                for row in plans + recalled where !existing.contains(where: { $0.id == row.id }) { existing.append(row) }
                pendingRows = Array(try await memory.listProposals(status: "pending").lazy.filter {
                    !MemoryMoments.isMoment($0.metadata) && MemoryRecordDisclosurePolicy.classify(personaID: $0.personaId,
                        status: "active", lifecycle: nil, tags: nil, metadata: $0.metadata)?.permits(surface: surface, personaID: nil) == true
                }.prefix(MemoryManagerLane.pendingCap))
            } catch {
                factsFailure = error
                run.factsReadable = false
                existing = []
                standing = 0
                nativeLog("MemoryV2: fact lane held this turn, the memory store could not be read: \(error.localizedDescription)")
            }
        }
        if let error = factsFailure {
            let words = "Existing memories could not be read: " + error.localizedDescription
            if Self.isCancellation(error) {
                let failure = AfterTurnMemoryFailure(reason: .cancelled, recovery: words, model: nil, surface: surface)
                return AdaptiveMemoryObservation(proposals: [], extraction: .init(candidates: [], semanticStatus: .failed, failure: failure))
            }
            run.blockJudgment(.memories, because: words)
            stillOwed(momentID, words)
        }
        run.existing = existing
        run.standing = standing
        run.pendingRows = pendingRows
        return nil
    }

    private func readShown(_ run: MemoryInterpretationRun) async {
        guard run.judging, run.recordedShare == .whole, !run.careWake, run.storedMeaning == nil,
              let shown = run.moment.input?.turn?.recalled else { return }
        do {
            run.recalled = AskedRecall(shown, standing: try await run.momentDoor.stillShown(shown.memories, run.surface))
        } catch {
            nativeLog("MemoryV2: what recall showed moment %@ could not be read again, so its use is not judged: %@",
                run.momentID, error.localizedDescription)
        }
    }

    private func judge(_ run: MemoryInterpretationRun) async -> AdaptiveMemoryObservation? {
        run.interpretation = run.storedMeaning
        guard run.judging else { return nil }
        let user: String = run.user, assistant: String = run.assistant, existing = run.existing, standing = run.standing
        let pendingRows = run.pendingRows, fromReply: Bool = run.fromReply, speaker = run.speaker
        let originalHumanName = run.originalHumanName, standingAgent = run.standingAgent, origin = run.origin
        let personWords: String = run.personWords, openMoments = run.openMoments, completedActs = run.completedActs
        let completedActsUnavailable = run.completedActsUnavailable, replyDelivered = run.replyDelivered
        let settlement = run.recordedShare == .settlement, storedMeaning = run.storedMeaning, momentID = run.momentID
        let surface = run.surface, context = run.context, factsEnabled = run.factsEnabled
        let factsReadable = run.factsReadable, turn = run.turn, held = run.held, sessionId = run.sessionId
        let recorded = run.moment.input?.turn
        let personReplyAt = replyDelivered && !fromReply && !run.isPeer && recorded.map(Self.personSpoke) == true
            ? recorded?.repliedAt : nil
        let request = MemoryManagerRequest(
            userMessage: user,
            assistantMessage: assistant,
            existing: existing,
            standing: standing,
            pendingTargets: pendingRows.map { MemoryManagerExistingMemory(id: $0.id, content: $0.content, metadata: $0.metadata) },
            personName: fromReply ? "NativeAgent" : recorded?.attribution?.personLabel ?? speaker ?? originalHumanName,
            standingAgent: standingAgent, appAuthored: fromReply, took: origin?.took,
            occurredAt: origin?.occurredAt,
            personWords: personWords, openMoments: openMoments, openMomentsUnavailable: run.openMomentsUnavailable,
            priorSettlements: storedMeaning?.settled ?? [], completedActs: completedActs,
            completedActsUnavailable: completedActsUnavailable, replyDelivered: replyDelivered, callerReply: run.callerReply, settlesOnly: settlement,
            personReplyAt: personReplyAt, origin: MemoryManagerRequest.Origin(recordedPrincipal: recorded?.originPrincipal),
            attribution: recorded?.attribution, turnId: recorded?.turnId, careWake: run.careWake, judgmentRejections: run.judgmentRejections,
            blockedJudgments: run.blockedJudgments, recalled: run.recalled
        )
        let admitted: Result<(admission: ModelAdmission, key: String), any Error>
        do { admitted = .success(try await judgmentRoute()) } catch { admitted = .failure(error) }
        let routeKey = try? admitted.get().key
        let attemptBasis = await beforeJudgment(run, .provider, route: routeKey)
        let judgmentBasis = await beforeJudgment(run, .judgment, route: routeKey)
        do {
            guard let memoryManager else {
                let words = "The memory judgment owner is unavailable."
                stillOwed(momentID, words)
                if storedMeaning != nil { return nil }
                return AdaptiveMemoryObservation(proposals: [], extraction: .init(candidates: [], semanticStatus: .failed,
                    failure: AfterTurnMemoryFailure(reason: .provider, recovery: words, model: nil, surface: surface)))
            }
            let route = try admitted.get()
            guard let judged = try await memoryManager.interpret(request, context: context,
                factsEnabled: factsEnabled && factsReadable, admitted: route.admission,
                call: LLMCall(turn: turn, surface: surface, purpose: held ? "memory_held" : "memory_interpret")) else {
                throw AfterTurnMemoryFailure(reason: .missingSections, recovery: "The judgment returned no usable section.", model: nil, surface: surface)
            }
            let resolved = MemoryManagerLane.resolvingTargets(judged, request: request)
            run.newJudgment = (await Self.reviewedResults(resolved, door: run.momentDoor, surface: surface), route.key)
            if let faults = judged.careFaults, !faults.isEmpty {
                Self.whyInterpretation(turn: turn.id, session: sessionId, surface: surface,
                    route: TurnEnvelope.current(turn: turn, surface: surface).replyRoute,
                    outcome: "judged with faulty entries or assertions dropped", heldTurn: turn, careFaults: faults)
            }
        } catch {
            if storedMeaning != nil, !Self.isCancellation(error) {
                Self.whyInterpretation(turn: turn.id, session: sessionId, surface: surface,
                    route: TurnEnvelope.current(turn: turn, surface: surface).replyRoute,
                    outcome: "the retry could not judge its owed parts: " + TurnSecretRedactor.redactText(error.localizedDescription), heldTurn: turn)
                return nil
            }
            if let refusal = error as? PartCallError, !Self.isCancellation(error) {
                let detail = TurnSecretRedactor.redactText(refusal.message)
                let cause: OwedCause = switch refusal.code {
                case "digest_desk_limit": .desk
                case "digest_memory_limit": .memory
                case "digest_record_limit": .record
                default: .judgment
                }
                let helperUnavailable = refusal.code == "digest_helper_unavailable"
                let words = if cause != .judgment { detail }
                else if helperUnavailable {
                    "The NativeAgent sense helper could not run the turn digest. The moment remains due on the next recovery drain. \(detail)"
                } else {
                    """
                    The native-turn-digest part could not supply a judgment (\(refusal.code)). \(detail) Read its selected revision and reported \
                    refusal with app {action:"ability.read",args:{id:"native-turn-digest"}}.
                    """
                }
                let failure = AfterTurnMemoryFailure(reason: helperUnavailable ? .provider : .requestRejected,
                    recovery: words, model: nil, surface: surface)
                if !helperUnavailable {
                    let basis: OwedBasis? = switch cause {
                    case .desk: run.deskBasis
                    case .memory: run.memoryBasis
                    case .record: await beforeJudgment(run, .record)
                    default: judgmentBasis
                    }
                    await waitForChange(momentID, since: basis, cause: cause, words: failure.localizedDescription)
                }
                return AdaptiveMemoryObservation(proposals: [], extraction: .init(candidates: [], semanticStatus: .failed, failure: failure))
            }
            let reason: AfterTurnMemoryFailure.Reason
            if Self.isCancellation(error) { reason = .cancelled }
            else {
                switch error as? AfterTurnInterpretationFailure {
                case .authentication: reason = .authExpired
                case .deadline: reason = .deadline
                case .cancellation: reason = .cancelled
                case .envelope: reason = .invalidJSON
                case .caring: reason = .invalidCaring
                case .affect: reason = .invalidAffect
                case .memories: reason = .invalidMemories
                case .cares: reason = .invalidCares
                default: reason = .provider
                }
            }
            let failure = (error as? AfterTurnMemoryFailure) ?? AfterTurnMemoryFailure(
                reason: reason,
                recovery: "Check the selected memory model in Settings; the turn stays owed until its failed dependency changes.",
                model: nil, surface: surface)
            if reason != .cancelled, failure.reason != .cancelled {
                let shape = failure.reason.isJudgmentRejection
                await waitForChange(momentID, since: shape ? judgmentBasis : attemptBasis,
                    cause: shape ? .judgment : .provider, words: failure.localizedDescription)
            }
            return AdaptiveMemoryObservation(proposals: [], extraction: .init(candidates: [],
                semanticStatus: failure.reason == .deadline ? .timedOut : .failed, failure: failure))
        }
        return nil
    }

    private func recordMeaning(_ run: MemoryInterpretationRun) async -> AdaptiveMemoryObservation? {
        let momentDoor = run.momentDoor
        let momentID = run.momentID, moment = run.moment, surface = run.surface
        if let (interpretation, route) = run.newJudgment {
            let recorded = await settle {
                guard let meaning = Self.encodedMeaning(interpretation) else { return false }
                return await momentDoor.meant(momentID, meaning, route)
            }
            if recorded {
                run.interpretation = await momentDoor.moment(momentID)?.meaning.flatMap(Self.decodedMeaning)
                guard run.interpretation != nil else {
                    return Self.empty(.unavailable)
                }
            } else {
                do {
                    var saved = checkpoint(await momentDoor.moment(momentID) ?? moment)
                    saved.judgment = interpretation
                    saved.wait = nil
                    try await keepCheckpoint(momentID, saved, door: momentDoor, answered: route)
                } catch { stillOwed(momentID, error.localizedDescription) }
                let failure = AfterTurnMemoryFailure(reason: .provider,
                    recovery: "The journal could not record this interpretation; its retained judgment retries on the next drain without a model call.",
                    model: interpretation.model, surface: surface)
                return AdaptiveMemoryObservation(proposals: [], extraction: .init(candidates: [],
                    semanticStatus: .failed, failure: failure))
            }
        }
        return nil
    }

    func recordReflection(_ judgment: AfterTurnInterpretation, _ run: MemoryInterpretationRun) async throws {
        let principal = run.moment.input?.turn?.originPrincipal
        let subject = Self.reflectionClass(surface: run.surface, session: run.sessionId, principal: principal,
            whole: run.recordedShare == .whole, peer: run.speaker != nil || (principal == nil && run.isPeer == true),
            reply: run.assistantMessage)
        let yielded = judgment.memories?.contains { $0.action != .skip } == true || judgment.affect?.beliefReaction != nil
            || judgment.affect?.chosenRegister != nil || judgment.caring?.kind != nil || judgment.cares?.isEmpty == false
            || judgment.promises?.isEmpty == false || judgment.settled?.isEmpty == false
        if !yielded, judgment.careFaults?.isEmpty == false { return }
        let made: [(String, Bool)] = [("memory", !run.accepted.isEmpty), ("care", judgment.cares?.isEmpty == false),
            ("promise", judgment.promises?.isEmpty == false), ("settlement", judgment.settled?.isEmpty == false),
            ("affect", judgment.affect?.beliefReaction != nil || judgment.affect?.chosenRegister != nil),
            ("caring", judgment.caring?.kind != nil), ("fault", judgment.careFaults?.isEmpty == false)]
        var fields: [String: JSONValue] = ["outcome": .string((yielded ? ExperienceOutcome.yielded : .empty).rawValue),
            "yield": .array(made.filter { $0.1 }.map { JSONValue.string($0.0) })]
        fields["turn"] = (run.moment.input?.turn?.turnId ?? run.turnId).map(JSONValue.string)
        let row = try JSONValue.object(fields).serializedData(pretty: false)
        try await ExperienceStore.at(run.momentDoor.dataRoot).note([.init(source: "mind", at: Date(),
            subject: subject, kind: "reflection", row: row, once: "reflection|" + run.moment.life + "|" + run.momentID)], durable: true)
    }

    private static func unattributedName(principal: String?, envelope: TurnEnvelope?, names: MemoryRecallQueryExpansion.Names,
                                         dataRoot: URL) -> String? {
        switch MemoryManagerRequest.Origin(recordedPrincipal: principal) {
        case .person: return envelope?.otherSender == nil ? names.user : nil
        case .agent: return names.agent
        case .peer:
            let source = principal.map { String($0.dropFirst("agent:".count)) }
            let contact: String?
            if source == "agent" || source == "peer" {
                contact = envelope?.agent == "peer" ? envelope?.verifiedUserId.map { "peer:" + $0 } : nil
            } else { contact = source }
            return contact.flatMap { PeerDataTaint.sourceName(dataRoot, $0)?.trimmedNonEmpty }
        case nil: return nil
        }
    }

    private static func unattributedSpeaker(isPeer: Bool, speaker: String?, envelope: TurnEnvelope?, sessionId: String,
                                dataRoot: URL) -> (key: String, trusted: Bool) {
        if let sender = envelope?.otherSender { return (sender, false) }
        guard isPeer else { return (CognitiveCare.ownerKey, true) }
        let door = CognitiveSubstrate.peerIdentity(metadata: ["sessionId": .string(sessionId)], dataRoot: dataRoot)
        let key = PeerDataTaint.principal(dataRoot, door ?? speaker ?? "another agent")
        return (key, PeerDataTaint.ownerTrusts(dataRoot, key))
    }
    static func bridgeSender(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let peer = PeerTurnEffectPolicy.peerName(inTurnHeader: t) { return peer }
        guard let sender = BridgeRoutingPrefix.header(in: t)?.name else { return nil }
        let name = sender.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = name.first else { return nil }
        return String(first).uppercased() + name.dropFirst()
    }
}
