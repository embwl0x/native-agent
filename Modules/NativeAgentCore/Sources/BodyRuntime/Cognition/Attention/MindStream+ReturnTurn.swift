import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import SenseCore
// Blueprint: | `MindStream+ReturnTurn.swift` | Run one return batch as a turn where it was asked for, under the narrowest reach of what made it; what has no place left is told in the agent's own stream |

extension MindStream {
    struct Misplaced: Error { let why: String }

    func tell(_ members: [Experience], _ misplaced: Misplaced) async throws {
        for experience in members {
            guard let returned = experience.happening else { throw Attention.RecordError.missingHappening(experience.id) }
            var peers = returned.peers ?? [], elevated = returned.elevated ?? [], access = returned.taskAccess ?? .init()
            if returned.subject.hasPrefix("job:"),
               let job = try AgentJobStore(dataRoot: dataRoot).jobs().first(where: { "job:" + $0.id == returned.subject }) {
                peers += job.peers ?? []
                elevated += job.elevated ?? []
                access = access.intersecting(job.fileAccess ?? .init())
            }
            let shows = [misplaced.why, returned.admittedWords.count > Happening.wordsLimit ? returned.admittedWords : nil, returned.shows]
            try await Attention.postMoment(Happening(.returned, subject: Happening.retoldPrefix + experience.id, door: returned.door, who: returned.who,
                words: returned.admittedWords, once: "told:" + returned.once, peers: Array(Set(peers)).sorted(), elevated: Array(Set(elevated)).sorted(),
                whose: returned.brought, shows: shows.compactMap { $0 }.joined(separator: "\n"), cause: experience.id, taskAccess: access.modes.isEmpty ? nil : access),
                dataRoot: dataRoot)
        }
    }

    static func returnDigest(_ happenings: [Experience]) throws -> String {
        SHA256Hex.of(utf8: try happenings.map { try returnText($0) }.joined(separator: "\n"))
    }

    private static func returnText(_ experience: Experience) throws -> String {
        guard let happening = experience.happening else { throw Attention.RecordError.missingHappening(experience.id) }
        return happening.admittedWords + (happening.shows.map { "\n" + EvidenceFrame.quoted($0) } ?? "")
    }

    private func presented(_ experience: Experience, work: WorkAtHand?) throws -> String {
        guard let happening = experience.happening, happening.kind == .moment, happening.taskRange != nil, let item = work?.item,
              happening.subject == "queue:" + item.handle, let born = DeskClock.parseISO(experience.at),
              let changed = DeskClock.parseISO(item.updatedAt), changed > born else { return try Self.returnText(experience) }
        if MyQueue.isRoomLoss(happening) {
            return MyQueueReady.roomLossLine(item).head + (happening.shows.map { "\n" + EvidenceFrame.quoted($0) } ?? "")
        }
        let line = MyQueueReady.line(item, at: Date(), dataRoot: dataRoot)
        let task = String(line.head.dropFirst(line.taskRange.lowerBound).prefix(line.taskRange.count))
        guard task != happening.taskWords else { return try Self.returnText(experience) }
        return line.head + "\n" + EvidenceFrame.quoted([happening.shows, line.rest].compactMap(\.trimmedNonEmpty).joined(separator: "\n"))
    }

    struct WorkReturn: NativeAgentCore.TurnPart, Sendable {
        static let unset: WorkReturn? = nil
        let owner: MindStream
        let batch: Attention.Batch
        let revision: String?
        let joining: String?
        let reply: ChatToolSessionContext.ReplyRoute?

        func current() async -> Bool {
            do { return try await owner.stillOwed(self) }
            catch {
                nativeLog("MindStream: %@ waits for a checked reading: %@", batch.deliveryID, error.localizedDescription)
                return false
            }
        }
    }

    private func stillOwed(_ offer: WorkReturn) async throws -> Bool {
        let batch = offer.batch
        let rows = try await Attention.members(of: batch, dataRoot: dataRoot)
        guard try await stands(rows, on: batch.route),
              try await workAtHand(on: batch.route)?.item.updatedAt == offer.revision else { return false }
        return try classifyReturns(rows, on: batch.route).read.isEmpty
    }

    func attemptReturn(_ batch: Attention.Batch, joining: (turn: String, waiter: ScopedWaiter)? = nil) async throws -> ReturnEnding? {
        let session = batch.route, deliveryID = batch.deliveryID, digest = batch.digest
        if let status = try await lifecycle.attentionReturnState(batch) { return recordedEnding(status, of: batch) }
        guard let opening = try await openReturn(batch, joining: joining?.turn) else { return .superseded(batch) }
        let turn = opening.turn, arrival = opening.arrival
        defer { turn[ChatTurnSteering.Speech.self]?.leave() }
        if let joining {
            try Task.checkCancellation()
            guard await ChatTurnSteering.shared.offerWork(arrival, turn: turn, in: session, waiter: joining.waiter) else {
                return .superseded(batch)
            }
            return nil
        }
        let lifecycle = lifecycle
        let client = try engine.resolve().chatClient(profile: .bridge)
        try Task.checkCancellation()
        guard let release = lifecycle.carry(deliveryID) else { throw ReplyCompletionLedger.LifecycleError.requestConflict }
        defer { release() }
        let stopped = ReturnEnding(kind: .stopped, evidence: .init(source: "codex-completion-lifecycle", id: deliveryID), turn: turn.id)
        let admitted: TurnAdmission.Admitted<ReturnedRound>
        do {
            admitted = try await TurnAdmission.admittedRun(turn: turn, arrival: arrival,
                dataRoot: dataRoot, waitForCapacity: true) { turn in
                try await self.runReturn(opening, batch: batch, turn: turn, client: client, lifecycle: lifecycle)
            }
        } catch where !(error is ReturnEnding) && stoppedByUser(batch) { return stopped }
        try Task.checkCancellation()
        switch admitted {
        case .steered(let reading):
            if opening.evidenceOnly {
                guard let state = try await Attention.batch(deliveryID, on: session, dataRoot: dataRoot),
                      state.end?.status == .completed, state.end?.evidence == Experience.Ref(source: "turn", id: reading.runID) else {
                    throw ExperienceStore.LawError.otherAttempt(deliveryID, reading.runID)
                }
                return nil
            }
            try await claimReturn(batch, route: nil)
            await HeldSends.delivered(HeldSends.answers(inNews: opening.happenings), via: "news", dataRoot: dataRoot)
            try await settle {
                try await lifecycle.recordDelivery(.init(status: "steered", surface: "chat",
                    delivery: "read_in_turn:" + reading.turnID, artifactCount: 0, attempts: 0,
                    reason: "The agent's turn in progress read it; that turn's reply answers it."), deliveryId: deliveryID, requestDigest: digest)
            }
            return .init(kind: .completed, evidence: Self.readIn(session), turn: reading.turnID, admitted: opening.work?.item.updatedAt, readInTurn: true)
        case .ran(let (response, heldTurn, target, revision, round)):
            guard response.terminalState != .stopped else {
                if stoppedByUser(batch) { return stopped }
                throw CancellationError()
            }
            let evidence = try await deliverReturn(response, turn: heldTurn, target: target, contact: opening.contact,
                session: session, deliveryID: deliveryID, digest: digest, client: client)
            return .init(kind: .completed, evidence: evidence, turn: heldTurn.id, admitted: revision, round: round)
        }
    }

    private struct ReturnOpening: Sendable {
        let happenings: [Experience]
        let work: WorkAtHand?
        let contact: AgentPeerContact?
        let fileAccess: ICloudChatFileAccessPolicy.Ceiling
        let reply: ChatToolSessionContext.ReplyRoute?
        let evidenceOnly: Bool
        let way: WorkRound.Kind
        let wait: DeskStep.CausalWait?
        let request: TurnRequest
        let turn: Turn
        let arrival: TurnArrival
    }

    private func openReturn(_ batch: Attention.Batch, joining: String?) async throws -> ReturnOpening? {
        let session = batch.route, deliveryID = batch.deliveryID, digest = batch.digest
        let happenings = try await Attention.members(of: batch, dataRoot: dataRoot)
        let addresses = happenings.filter { !Self.receiptOnly($0) && !Self.isHour([$0]) }
        let replies = Set(addresses.map { $0.happening?.reply })
        guard replies.count < 2, try Self.returnDigest(happenings) == digest, try await stands(happenings, on: session) else {
            return nil
        }
        let addressed = try await workAtHand(on: session)
        guard addressed != nil || WorkConversation.handle(session) == nil else {
            throw Misplaced(why: "The piece of work this came back to is no longer on the Desk.")
        }
        let work = Self.independentlyRequested(happenings, in: addressed?.item) ? nil : addressed
        if let work, let context = batch.context,
           try JSONDecoder().decode(ReturnedWords.Opening.self, from: context).stepTurn != work.step?.turn {
            return nil
        }
        guard let kind = try SessionConversation(dataRoot: dataRoot, includingArchived: true).kind(session),
              NativeAgentChatSessionID.normalizedPathComponent(session) == session else {
            throw Misplaced(why: "The conversation this came back to is gone.")
        }
        let (returned, taint, fileAccess, contact) = try prepareReturn(happenings, session: session, kind: kind, step: addressed?.step)
        let reply: ChatToolSessionContext.ReplyRoute?
        if contact != nil || addressed != nil { reply = nil }
        else if let raw = addresses.first?.happening?.reply {
            guard let value = try? JSONValue.parse(Data(raw.utf8)), let asked = TurnEnvelope.fromPersistedMetadata(value),
                  HumanConversationReader.routeAvailable(asked) else {
                throw Misplaced(why: "The place this was asked for from can no longer be reached.")
            }
            reply = asked.replyRoute
        } else {
            guard !addresses.contains(where: {
                $0.happening?.subject.hasPrefix("job:") == true || $0.happening?.subject.hasPrefix("conversation:") == true
            }) else { throw Misplaced(why: "I have no saved reply address for this work.") }
            reply = nil
        }
        let again = try await Attention.batches(on: session, dataRoot: dataRoot).contains {
            $0.end?.evidence.source == ReturnEnding.lostSource && !Set($0.batch.members).isDisjoint(with: batch.members)
        }
        let care = again ? " An earlier attempt at this left no record of what it did: check what already happened before doing any of it again." : ""
        let audience = Self.audience(contact: contact, work: work) + care
        let way = WorkRound.kind(returned, of: work?.item)
        let evidenceOnly = !again && !happenings.isEmpty && happenings.allSatisfy(Self.workEvidence)
        if joining != nil, !evidenceOnly { return nil }
        let opening: String? = if joining == nil, let item = work?.item, item.takesRounds,
                                  !returned.allSatisfy({ MyQueue.isRoomLoss($0) }) {
            await WorkRound.opens(item, as: way, dataRoot: dataRoot)
        } else { nil }
        let evidence: [String] = try way == .look ? [] : happenings.map { try presented($0, work: work) }
        let news = (evidence + [opening].compactMap { $0 }).joined(separator: "\n")
        let causes = Set(happenings.map { $0.happening?.cause })
        let binding = CodexCompletionTranscriptBinding(deliveryId: deliveryID, requestDigest: digest, model: "", reasoningEffort: nil)
        var origin = ChatMessageOrigin(surface: Attention.stream, agent: "self", authored: .agent)
        origin.peerSources = taint.checkpointSources
        let surface = work != nil && Self.isHour(happenings) ? NativeCognitionRuntime.studioWanderSurface : "chat"
        let photos = try ZoneHand.photos(returned, root: dataRoot)
        let request = TurnRequest(message: "[" + audience + "]\n" + news, sessionID: session, fileAccess: fileAccess.mode ?? "auto",
            attachments: photos, surface: surface,
            suppressUserAppend: true, envelope: TurnEnvelope(surface: surface, agent: "self", declaredRemote: false,
                                   workIdentity: WorkConversation.handle(session).map(WorkConversation.identity)),
            verifiedSessionID: session, origin: origin,
            attribution: MessageAttribution(.myself, relay: .init(surface: Attention.stream)),
            pinnedRunID: CausalTransitionEvidence.opaqueIdentity(deliveryID), codexCompletion: binding, threadKind: kind)
        var turn = request.turn(dataRoot: dataRoot).with(\.fileAccessCeiling, fileAccess)
        turn.modelSurface = addressed != nil && contact == nil && surface == "chat" ? "desk" : surface
        turn.ownWork = work?.item.isOwnWork == true
        if work != nil, Self.isHour(happenings) { turn.attended = try await hourReading(happenings) }
        turn.peerSteering = taint
        turn.causes = happenings.map(\.id)
        for happening in returned { happening.tell(turn) }
        let wake = work.map { Self.wake(returned, records: happenings, of: $0) }
        turn[WorkConversation.Wake.self] = wake
        if let answer = work?.answer, answer.session != session, contact == nil {
            turn[ChatTurnSteering.Speech.self] = .init(into: answer.session, from: turn)
        }
        let admittedWait = wake?.trigger == nil ? nil : work?.step?.causalWait
        if evidenceOnly {
            turn[WorkReturn.self] = WorkReturn(owner: self, batch: batch, revision: addressed?.item.updatedAt, joining: joining, reply: reply)
        }
        let words = evidenceOnly ? evidence.joined(separator: "\n") : news + "\n[It came back while I was working, and I go on with it in hand.\(care)]"
        let arrival = TurnArrival(words: words, attachments: photos, surface: surface, row: .hidden, setGoingBy: causes.count == 1 ? causes.first ?? nil : nil,
                                  fresh: way == .look || again || !evidenceOnly && (reply != nil || happenings.contains(where: Self.workEvidence)))
        return ReturnOpening(happenings: happenings, work: work, contact: contact, fileAccess: fileAccess,
            reply: reply, evidenceOnly: evidenceOnly, way: way, wait: admittedWait, request: request, turn: turn, arrival: arrival)
    }

    private typealias ReturnedRound = (ChatResponse, Turn, AgentBridgeCompletionRoute, String?, DeskRound?)

    private func runReturn(_ opening: ReturnOpening, batch: Attention.Batch, turn: Turn, client: TurnRunner,
                           lifecycle: ReplyCompletionLedger) async throws -> ReturnedRound {
        let session = batch.route, deliveryID = batch.deliveryID, digest = batch.digest
        let happenings = opening.happenings, work = opening.work
        if opening.evidenceOnly {
            guard let state = try await Attention.batch(deliveryID, on: session, dataRoot: self.dataRoot),
                  state.batch == batch, state.reader == turn.run else { throw ExperienceStore.LawError.unknown(deliveryID) }
            if let end = state.end { throw ReturnEnding(kind: .completed, evidence: end.evidence, readInTurn: true) }
        }
        guard try await self.stands(happenings, on: session) else { throw ReturnEnding.superseded(batch) }
        let read = try self.classifyReturns(happenings, on: session).read
        if !happenings.isEmpty, try (read.count == happenings.count || self.inlineChecks(happenings, excluding: read, on: session)) {
            throw ReturnEnding(kind: .completed, evidence: Self.readIn(session))
        }
        if !read.isEmpty { throw ReturnEnding.superseded(batch) }
        guard let admission = await self.cognition?.readyModel(for: turn.modelSurface ?? opening.request.surface) else {
            throw WaitingForModel()
        }
        var revision = work?.item.updatedAt
        if let work {
            let now = try await self.workAtHand(on: session)?.item
            guard now?.updatedAt == revision, now?.round == work.item.round else { throw ReturnEnding.superseded(batch) }
        }
        var target = try await self.returnDestination(contact: opening.contact, answer: work?.item.takesRounds == true ? nil : work?.answer,
                                                      reply: opening.reply, session: session)
        if work?.occurrence == true, target.turnSessionId != nil { target.completedReportOnly = true }
        if let item = work?.item, !item.status.isTerminal {
            let steer = PeerDataTaint.carried(turn: turn)
            guard let narrowed = try await MyQueue.narrow(item.handle, peers: steer.sources, elevated: steer.elevated, access: opening.fileAccess,
                                                          store: DeskStore(dataRoot: self.dataRoot)) else { throw ReturnEnding.superseded(batch) }
            revision = narrowed.updatedAt
        }
        try await self.claimReturn(batch, route: target)
        await HeldSends.delivered(HeldSends.answers(inNews: happenings), via: "news", dataRoot: self.dataRoot)
        var turn = turn.with(\.admission, admission)
        turn.envelope = turn.envelope?.withDeliveryRoute(target.chatToolReplyRoute)
        do {
            let response = try await opening.request.chat(on: client, holding: turn)
            if response.terminalState == .interrupted, ChatCancelFlag.isRestarting { throw CancellationError() }
            let ended = try await settle { [id = turn.id, target] () async throws -> (route: AgentBridgeCompletionRoute, round: DeskRound?) in
                let settled = await self.endRound(response, of: work, as: opening.way, turn: id, wait: opening.wait, target: target, session: session)
                try await lifecycle.cacheResponse(response, deliveryId: deliveryID, requestDigest: digest, route: settled.route == target ? nil : settled.route)
                return settled
            }
            return (response, turn, ended.route, revision, ended.round)
        } catch {
            if !(error is CancellationError) && !Task.isCancelled {
                try await settle {
                    try await lifecycle.markOutcomeUnknown(deliveryId: deliveryID, requestDigest: digest,
                        detail: "Return interrupted: " + error.localizedDescription)
                }
            }
            throw error
        }
    }

    private func endRound(_ response: ChatResponse, of work: WorkAtHand?, as kind: WorkRound.Kind, turn: String, wait: DeskStep.CausalWait?,
                          target: AgentBridgeCompletionRoute, session: String) async
        -> (route: AgentBridgeCompletionRoute, round: DeskRound?) {
        guard let work, response.terminalState != .stopped else { return (target, nil) }
        guard work.item.takesRounds || response.isSilentCompletion || work.item.round?.quietTurn != nil else { return (target, nil) }
        let halt = [.failed, .interrupted].contains(response.terminalState) ? response.statusDetail : nil
        let round = await WorkRound.read(session, turn: turn, as: kind, stopped: false, halt: halt,
                                         silent: response.isSilentCompletion, dataRoot: dataRoot)
        guard work.item.takesRounds, round.quietTurn == nil else { return (target, round) }
        do { return (try await roundDestination(work, round: round, wait: wait, session: session) ?? target, round) } catch {
            nativeLog("MindStream: what a round of %@ said stays in the work's conversation: %@", work.item.handle, error.localizedDescription)
            return (target, round)
        }
    }

    private func claimReturn(_ batch: Attention.Batch, route: AgentBridgeCompletionRoute?) async throws {
        switch try await lifecycle.claim(deliveryId: batch.deliveryID, requestDigest: batch.digest, sessionId: batch.route,
            responseRunId: CausalTransitionEvidence.opaqueIdentity(batch.deliveryID), route: route, principal: "self", source: Attention.stream) {
        case .start: return
        case .conflict: throw ReturnEnding.lost(batch)
        case .settled, .cached, .inProgress, .outcomeUnknown:
            guard let status = try await lifecycle.attentionReturnState(batch) else { throw ReplyCompletionLedger.LifecycleError.claimMissing }
            throw recordedEnding(status, of: batch)
        }
    }

    private func roundDestination(_ work: WorkAtHand, round: DeskRound, wait: DeskStep.CausalWait?, session: String) async throws
        -> AgentBridgeCompletionRoute? {
        guard let answer = work.answer else { return nil }
        let item = try await DeskStore(dataRoot: dataRoot).liveState().items.first { $0.handle == work.item.handle }
        let over = item?.status.isTerminal ?? true, asks = item?.requiresOwnerInput == true
        let holds = item.map { item in
            item.isStopped || item.waitsOnParty || item.step?.causalWait.map { $0 != wait || !$0.trigger.arrivesOnce } == true
        } == true
        guard over || asks || round.outcome == .nothing && !holds else { return nil }
        return try await returnDestination(contact: nil, answer: answer, reply: nil, session: session)
    }

    private static func audience(contact: AgentPeerContact?, work: WorkAtHand?) -> String {
        let answered = work?.answer != nil
        if let contact {
            return "What you answer now is said to \(contact.name), another agent; what is for the user goes to them with app chat.post. "
                + "What was asked for or promised here gets its answer; with nothing worth telling, end without words."
        }
        if work?.item.takesRounds == true {
            return "This round stays with the work. "
                + (answered ? "When done or needing the user, answer them where they asked. Lead with the result and attach your choice with reply.attach {ref}. If they have it, end without words."
                    : "app chat.post {message} tells the user.")
        }
        if answered {
            if work?.occurrence == true {
                return "Watch round. Answer the user only for the result, change or updates they asked for, or action they must take. Otherwise end silently."
            }
            return "Your answer goes where the user asked. Give the result or what you need from them. If they have it, end without words."
        }
        if work != nil {
            return "This is the work's own conversation, and what you say here stays in it; app chat.post {message} tells the user. "
                + "With nothing left to do or say, end without words."
        }
        return "What you answer now is said in this conversation. What was asked for or promised here gets its answer; "
            + "with nothing worth telling, end without words."
    }

    private func prepareReturn(_ happenings: [Experience], session: String, kind: ChatThreadKind, step: DeskStep?)
        throws -> ([Happening], PeerDataTaint, ICloudChatFileAccessPolicy.Ceiling, AgentPeerContact?) {
        let returned = try happenings.map { experience in
            guard let happening = experience.happening else {
                throw Attention.RecordError.missingHappening(experience.id)
            }
            return happening
        }
        let peers = returned.flatMap { ($0.peers ?? []) + ($0.elevated ?? []) }
        let taint = PeerDataTaint(dataRoot: dataRoot, restoring: peers + (step?.peers ?? []) + (step?.elevated ?? []))
        var fileAccess = step?.fileAccessCeiling ?? .init()
        for ceiling in returned.compactMap(\.taskAccess) { fileAccess = fileAccess.intersecting(ceiling) }
        for happening in returned where happening.subject.hasPrefix("job:") {
            let job = try AgentJobStore(dataRoot: dataRoot).job(String(happening.subject.dropFirst(4)))
            guard WorkConversation.gave(job, in: session) else {
                throw Misplaced(why: "The job was not given by the conversation this came back to.")
            }
            for peer in (job.peers ?? []) + (job.elevated ?? []) { taint.mark(dataRoot: dataRoot, peer: peer) }
            fileAccess = fileAccess.intersecting(job.fileAccess ?? .init())
        }
        let contact: AgentPeerContact?
        if kind == .agent {
            let matches = try AgentPeerStore(dataRoot: dataRoot).list().filter { session.hasPrefix(ContactThread.prefix(owner: $0.id)) }
            guard matches.count == 1, let peer = matches.first else {
                throw Misplaced(why: "The contact of the conversation this came back to is no longer saved, or is saved more than once.")
            }
            contact = peer
        } else { contact = nil }
        return (returned, taint, fileAccess, contact)
    }

    private func returnDestination(contact: AgentPeerContact?, answer: (session: String, route: TurnEnvelope)?, reply: ChatToolSessionContext.ReplyRoute?,
                                   session: String) async throws -> AgentBridgeCompletionRoute {
        if let contact {
            return AgentBridgeCompletionRoute(surface: AgentConversationStore.heldReplySurface, sessionId: session,
                destinationId: contact.id, threadId: "mcp-" + contact.id)
        }
        let saved: ChatToolSessionContext.ReplyRoute
        if let answer {
            guard HumanConversationReader.routeAvailable(answer.route) else {
                throw Misplaced(why: "The place this was asked for from can no longer be reached.")
            }
            saved = answer.route.replyRoute
        } else if WorkConversation.handle(session) != nil {
            return AgentBridgeCompletionRoute(surface: "chat", sessionId: session)
        } else if let reply {
            saved = reply
        } else {
            guard let destination = try await HumanConversationReader.readForSessionDelivery(sessionID: session, dataRoot: dataRoot) else {
                throw Misplaced(why: "The conversation this came back to has no place left to answer in.")
            }
            saved = destination
        }
        return AgentBridgeCompletionRoute(surface: saved.surface, sessionId: answer?.session ?? session,
            destinationId: saved.destinationId, threadId: saved.threadId, sourceKey: saved.sourceKey,
            replyTo: saved.replyTo, correlationId: saved.correlationId, turnSessionId: answer == nil ? nil : session,
            requesterUserId: saved.requesterUserId)
    }

    private func deliverReturn(_ response: ChatResponse, turn: Turn, target: AgentBridgeCompletionRoute, contact: AgentPeerContact?,
                               session: String, deliveryID: String, digest: String, client: TurnRunner) async throws -> Experience.Ref {
        let lifecycle = lifecycle
        if let contact {
            try await AgentContactHeldAnswer.complete(dataRoot: dataRoot, peer: contact, session: session,
                deliveryID: deliveryID, requestDigest: digest, response: response, client: client, turn: turn, lifecycle: lifecycle)
            return .init(source: "conversation", id: session)
        }
        let answer = ChatResponse.answerOnly(response.output, workingCommentaryCharacters: response.workingCommentaryCharacters)
        let result = await AgentBridgeCompletionRouter.deliverAnswer(turn: turn, deliveryId: deliveryID, requestDigest: digest,
            text: answer, attachments: response.attachments ?? [], route: target, client: client,
            sender: completionSender, lifecycle: lifecycle,
            notifyRequestedResult: !answer.isEmpty || response.attachments?.isEmpty == false)
        guard result.status == "completed" else {
            nativeLog("MindStream: the return's reply to %@ is not confirmed (%@); the completion ledger holds it", session, result.reason ?? result.status)
            return .init(source: "codex-completion-lifecycle", id: deliveryID)
        }
        return .init(source: "conversation", id: session)
    }
}
