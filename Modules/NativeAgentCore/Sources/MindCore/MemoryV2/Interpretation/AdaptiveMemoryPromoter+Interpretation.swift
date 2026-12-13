import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import NativeAgentShared
// Blueprint: | `AdaptiveMemoryPromoter+Interpretation.swift` | Gather turn evidence, record checked judgments and stage MemoryV2 facts |
extension AdaptiveMemoryPromoter {
    func runMemoryManager(
        memory: MemoryStore,
        userMessage: String, assistantMessage: String, sessionId: String, surface: String,
        origin: AfterTurnOrigin?, turnId: String?,
        momentID: String,
        turn: Turn,
        senseReads: SenseTurnReads?
    ) async -> AdaptiveMemoryObservation {
        guard let door, let moment = await door.moment(momentID), let recordedTurn = moment.input?.turn,
              moment.state != .lived, moment.state != .refused else {
            return AdaptiveMemoryObservation(proposals: [], extraction: .init(candidates: [], semanticStatus: .unavailable))
        }
        if let recorded = moment.meaning {
            guard let meaning = Self.decodedMeaning(recorded) else {
                nativeLog("MemoryV2: moment %@ has an unreadable meaning or input; left as it is", momentID)
                return AdaptiveMemoryObservation(proposals: [], extraction: .init(candidates: [], semanticStatus: .failed))
            }
            return await replayRecorded(moment, turn: recordedTurn, dataRoot: door.dataRoot, memory: memory, meaning: meaning)
        }
        let isPersonConversation = await conversationKind(sessionId)?.isPersonConversation == true
        let speaker = Self.recordedPeerSpeaker(recordedTurn)
        let isPersonTurn = speaker == nil && recordedTurn.standingAgentName == nil && isPersonConversation
        if !isPersonTurn {
            Self.whyInterpretation(turn: turnId ?? origin?.runId ?? origin?.messageId ?? momentID, session: sessionId, surface: surface,
                route: TurnEnvelope.current(turn: turn, surface: surface).replyRoute,
                outcome: "deferred: not the user's turn; left owed, judged when the agent is idle", heldTurn: turn)
            return AdaptiveMemoryObservation(proposals: [],
                extraction: AdaptiveExtractionReport(candidates: [], semanticStatus: .deferred))
        }
        return await interpretMemoryManager(memory: memory,
            userMessage: userMessage, assistantMessage: assistantMessage, sessionId: sessionId,
            surface: surface, origin: origin, turnId: turnId,
            momentID: momentID, turn: turn, senseReads: senseReads)
    }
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
        guard let momentDoor = door, let moment = await momentDoor.moment(momentID), let recordedTurn = moment.input?.turn,
              moment.state != .lived, moment.state != .refused else { return Self.empty(.unavailable) }
        let careWake = recordedTurn.isCareWake
        let recordedShare: MomentShare = recordedTurn.settlesOnly == true ? .settlement : .whole
        let run = MemoryInterpretationRun(speaker: Self.recordedPeerSpeaker(recordedTurn), memory: memory, userMessage: userMessage,
            assistantMessage: assistantMessage, sessionId: sessionId, surface: surface, origin: origin, turnId: turnId,
            standingAgent: recordedTurn.standingAgentName != nil, momentID: momentID, turn: turn, senseReads: senseReads, storedMeaning: storedMeaning,
            held: held, momentDoor: momentDoor, moment: moment, careWake: careWake, recordedShare: recordedShare,
            retryJudgment: retryJudgment, promiseMatchingHeld: promiseMatchingHeld)
        if let ended = await readSettlementEvidence(run) { return ended }
        if let ended = await readShareAndContext(run) { return ended }
        if let ended = await readSpeakerAndPolicy(run) { return ended }
        if let ended = await readStandingFacts(run) { return ended }
        if let ended = await judge(run) { return ended }
        if let ended = await recordMeaning(run) { return ended }
        return await applyMeaning(run)
    }

    private static func recordedPeerSpeaker(_ recorded: CognitiveMomentTurn) -> String? {
        peerSpeaker(recorded.standingAgentName, recorded.user, userAttested: recorded.userSpeakerAttested == true)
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
        var openMoments: [DeskItem] = []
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
        var memoryBasis: OwedBasis?
        var pendingRows: [ProposalRecord] = []
        var factsReadable = true
        var blockedJudgments: [AfterTurnPart: String] = [:]
        var pending: [String]!
        var interpretation: AfterTurnInterpretation?
        var newJudgment: AfterTurnInterpretation?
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
        var judging: Bool { AfterTurnPart.allCases.contains(where: judges) }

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
                completedActs = try await Self.completedActs(recorded, dataRoot: momentDoor.dataRoot)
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
        if run.judging, recordedShare == .whole, let recorded = moment.input?.turn {
            replyDelivered = await self.replyDelivered(recorded)
        }
        var openMoments: [DeskItem] = []
        if run.judges(.settled) || run.judges(.promises),
           !personWords.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !completedActs.isEmpty || replyDelivered {
            run.deskBasis = await beforeJudgment(run, .desk)
            do {
                openMoments = try await DeskStore(dataRoot: momentDoor.dataRoot).liveState().items
                    .filter { MyQueue.entry($0) != nil }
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
                oweRecoveryRepair(momentID, cause: words, door: momentDoor)
                return nil
            }
            let requested = Set(AfterTurnPart.allCases.filter(run.judges))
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
                oweRecoveryRepair(momentID, cause: error.localizedDescription, door: momentDoor)
            }
        }
        return nil
    }

    private func readSpeakerAndPolicy(_ run: MemoryInterpretationRun) async -> AdaptiveMemoryObservation? {
        let surface = run.surface, speaker = run.speaker, context = run.context, momentID = run.momentID, careWake = run.careWake
        let share = run.recordedShare, assistant: String = run.assistant
        let settlement = share == .settlement, sessionId = run.sessionId, momentDoor = run.momentDoor
        let source = context?.event.sourceClass ?? run.moment.input?.deferred?.event.sourceClass
        let author = MemoryDataProvenance.author(surface: surface, peer: speaker != nil || source == .imported)
        let isPeer = author != "user"
        if run.judging || (run.unsettled(.memories) && run.storedMeaning?.memories != nil) {
            do { run.originalHumanName = try personName?() }
            catch {
                if Self.isCancellation(error) { return Self.empty(.deferred) }
                let words = "The user's saved profile could not be read: " + error.localizedDescription
                run.blockJudgment(.memories, because: words)
                run.factsReadable = false
                oweRecoveryRepair(momentID, cause: words, door: momentDoor)
            }
        }
        let fromReply = author == "app" || careWake || settlement
        let incoming = fromReply ? (key: "self", trusted: false)
            : Self.incomingSpeaker(isPeer: isPeer, speaker: speaker, sessionId: sessionId, dataRoot: momentDoor.dataRoot)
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
                let principal = appPrompt ? nil : recorded?.originPrincipal
                let envelope = TurnEnvelope.fromPersistedMetadata(recorded?.envelope)
                let admission = run.moment.input?.deferred
                let admittedLive = admission?.admittedLive ?? (admission?.outcomeKey != nil)
                let anchor: String?
                if principal == "person", run.isPeer == false, run.personWords.trimmedNonEmpty != nil, user.count < 240,
                   !PeerTurnEffectPolicy.isPeerBridge(surface: surface), admittedLive,
                   let caring = run.context?.caring, !caring.relayed, caring.session == run.sessionId,
                   let prior = caring.context.last?.text.trimmedNonEmpty {
                    anchor = String(TurnSecretRedactor.redactText(prior).prefix(240))
                } else { anchor = nil }
                let replyToPerson = run.replyDelivered && principal == "person" && run.isPeer == false
                let replyToContact: String?
                if let route = envelope?.deliveryRoute, route.surface == "caller-result",
                   let id = route.destinationId, UUID(uuidString: id) != nil {
                    replyToContact = PeerDataTaint.sourceName(momentDoor.dataRoot, "peer:" + id)?.trimmedNonEmpty
                } else { replyToContact = nil }
                let query = MemoryV2RecallRequest(text: "\(user)\n\(assistant)", topK: MemoryManagerLane.recallTopK, surface: surface)
                let recalled = try await memory.recall(query, recordingUsage: false) { names in
                    let speaker: String?
                    switch MemoryManagerRequest.Origin(recordedPrincipal: principal) {
                    case .person: speaker = names.user
                    case .agent: speaker = names.agent
                    case .peer:
                        let source = principal.map { String($0.dropFirst("agent:".count)) }
                        let contact: String?
                        if source == "agent" || source == "peer" {
                            contact = envelope?.agent == "peer" ? envelope?.verifiedUserId.map { "peer:" + $0 } : nil
                        } else { contact = source }
                        speaker = contact.flatMap { PeerDataTaint.sourceName(momentDoor.dataRoot, $0)?.trimmedNonEmpty }
                    case nil: speaker = nil
                    }
                    let incoming = MemoryRecallQueryExpansion.rewrite(user, speaker: speaker, addressee: appPrompt ? nil : names.agent)
                    let reply = MemoryRecallQueryExpansion.rewrite(assistant, speaker: names.agent, addressee: replyToPerson ? names.user : replyToContact)
                    guard incoming != nil || reply != nil || anchor != nil else { return nil }
                    return ([incoming ?? user] + (anchor.map { [$0] } ?? []) + [reply ?? assistant]).joined(separator: "\n")
                }.scored.map {
                    MemoryManagerExistingMemory(id: $0.record.id, content: $0.record.text,
                        correctionSubject: $0.record.extras?.objectValue?["correction_subject"]?.stringValue,
                        kind: $0.record.memoryKind)
                }
                let now = Date()
                let eligible = try await memory.listMemory(kind: nil).filter {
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
                existing = standingRecords.map { record in
                    MemoryManagerExistingMemory(id: record.id, content: record.text,
                        correctionSubject: record.extras?.objectValue?["correction_subject"]?.stringValue, kind: record.memoryKind)
                }
                standing = existing.count
                for row in recalled where !existing.contains(where: { $0.id == row.id }) { existing.append(row) }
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
        let pending: [String] = pendingRows.map(\.content)
        if let error = factsFailure {
            let words = "Existing memories could not be read: " + error.localizedDescription
            if Self.isCancellation(error) {
                let failure = AfterTurnMemoryFailure(reason: .cancelled, recovery: words, model: nil, surface: surface)
                return AdaptiveMemoryObservation(proposals: [], extraction: .init(candidates: [], semanticStatus: .failed, failure: failure))
            }
            run.blockJudgment(.memories, because: words)
            oweRecoveryRepair(momentID, cause: words, door: momentDoor)
        }
        run.existing = existing
        run.standing = standing
        run.pendingRows = pendingRows
        run.pending = pending
        return nil
    }

    private func judge(_ run: MemoryInterpretationRun) async -> AdaptiveMemoryObservation? {
        let user: String = run.user, assistant: String = run.assistant, existing = run.existing, standing = run.standing
        let pendingRows = run.pendingRows, fromReply: Bool = run.fromReply, speaker = run.speaker
        let originalHumanName = run.originalHumanName, standingAgent = run.standingAgent, origin = run.origin
        let personWords: String = run.personWords, openMoments = run.openMoments, completedActs = run.completedActs
        let completedActsUnavailable = run.completedActsUnavailable, replyDelivered = run.replyDelivered
        let settlement = run.recordedShare == .settlement, storedMeaning = run.storedMeaning, momentID = run.momentID
        let momentDoor = run.momentDoor, surface = run.surface, context = run.context, factsEnabled = run.factsEnabled
        let factsReadable = run.factsReadable, turn = run.turn, held = run.held, sessionId = run.sessionId
        let recorded = run.moment.input?.turn
        let personReplyAt = replyDelivered && !fromReply && !run.isPeer && recorded?.originPrincipal == "person"
            ? recorded?.repliedAt : nil
        let request = MemoryManagerRequest(
            userMessage: user,
            assistantMessage: assistant,
            existing: existing,
            standing: standing,
            pendingTargets: pendingRows.map { MemoryManagerExistingMemory(id: $0.id, content: $0.content) },
            personName: fromReply ? "NativeAgent" : speaker ?? originalHumanName,
            standingAgent: standingAgent, appAuthored: fromReply, took: origin?.took,
            occurredAt: origin?.occurredAt,
            personWords: personWords, openMoments: openMoments, completedActs: completedActs,
            completedActsUnavailable: completedActsUnavailable, replyDelivered: replyDelivered, settlesOnly: settlement,
            personReplyAt: personReplyAt, origin: MemoryManagerRequest.Origin(recordedPrincipal: recorded?.originPrincipal),
            turnId: recorded?.turnId, careWake: run.careWake, judgmentRejections: run.judgmentRejections,
            blockedJudgments: run.blockedJudgments
        )
        run.interpretation = storedMeaning
        guard run.judging else { return nil }
        let interpretation: AfterTurnInterpretation
        let admitted: Result<(admission: ModelAdmission, key: String), any Error>
        do { admitted = .success(try await judgmentRoute()) } catch { admitted = .failure(error) }
        let routeKey = try? admitted.get().key
        let attemptBasis = await beforeJudgment(run, .provider, route: routeKey)
        let judgmentBasis = await beforeJudgment(run, .judgment, route: routeKey)
        do {
            guard let memoryManager else {
                let words = "The memory judgment owner is unavailable."
                oweRecoveryRepair(momentID, cause: words, door: momentDoor)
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
            await answered(momentID, route: route.key, door: momentDoor)
            interpretation = MemoryManagerLane.resolvingTargets(judged, request: request)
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
                let shape = [AfterTurnMemoryFailure.Reason.invalidJSON, .missingSections,
                             .invalidCaring, .invalidAffect, .invalidMemories, .invalidCares]
                    .contains(failure.reason)
                await waitForChange(momentID, since: shape ? judgmentBasis : attemptBasis,
                    cause: shape ? .judgment : .provider, words: failure.localizedDescription)
            }
            return AdaptiveMemoryObservation(proposals: [], extraction: .init(candidates: [],
                semanticStatus: failure.reason == .deadline ? .timedOut : .failed, failure: failure))
        }
        run.newJudgment = interpretation
        return nil
    }

    private func recordMeaning(_ run: MemoryInterpretationRun) async -> AdaptiveMemoryObservation? {
        let momentDoor = run.momentDoor
        let momentID = run.momentID, moment = run.moment, surface = run.surface
        if let interpretation = run.newJudgment {
            let recorded = await settle {
                guard let meaning = Self.encodedMeaning(interpretation) else { return false }
                return await momentDoor.meant(momentID, meaning)
            }
            if recorded {
                run.interpretation = await momentDoor.moment(momentID)?.meaning.flatMap(Self.decodedMeaning)
                guard run.interpretation != nil else {
                    return Self.empty(.unavailable)
                }
            } else {
                do {
                    var saved = try checkpoint(await momentDoor.moment(momentID) ?? moment)
                    saved.judgment = interpretation
                    saved.wait = nil
                    try await keepCheckpoint(momentID, saved, door: momentDoor)
                } catch { oweRecoveryRepair(momentID, cause: error.localizedDescription, door: momentDoor) }
                let failure = AfterTurnMemoryFailure(reason: .provider,
                    recovery: "The journal could not record this interpretation; its retained judgment retries on the next drain without a model call.",
                    model: interpretation.model, surface: surface)
                return AdaptiveMemoryObservation(proposals: [], extraction: .init(candidates: [],
                    semanticStatus: .failed, failure: failure))
            }
        }
        return nil
    }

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
        if isCorrection, let kept = existing.first(where: {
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
        for (index, (other, vector)) in zip(others, vectors.dropFirst()).enumerated() {
            if MemoryStorage.semanticDuplicate(statement, other, similarity: VectorMath.cosine(query, vector)) { return index }
        }
        return nil
    }
    static func incomingSpeaker(isPeer: Bool, speaker: String?, sessionId: String, dataRoot: URL) -> (key: String, trusted: Bool) {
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
