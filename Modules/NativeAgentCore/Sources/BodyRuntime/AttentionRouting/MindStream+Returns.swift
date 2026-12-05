import ProviderRouting
import SenseCore
import MindCore
import CryptoKit
import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MindStream+Returns.swift` | Conversational returns, retained completion delivery and owed evidence. |

extension MindStream {
    public func returnTo(_ session: String, _ happenings: [Experience]) async {
        // Closed, what was returning stays owed on its route for the next mind.
        guard !closed else { return }
        await held { await self.returnHeld(session, happenings) }
    }

    private func returnHeld(_ session: String, _: [Experience]) async {
        if returning[session] != nil { returning[session] = true; return }
        returning[session] = false
        defer { returning[session] = nil }
        var attempted: Set<String> = []
        repeat {
            returning[session] = false
            var read = await readReturns(session)
            while let available = read, !Task.isCancelled {
                let batch: Attention.Batch
                do {
                    if let open = available.batches.first(where: { $0.end == nil && !attempted.contains($0.batch.deliveryID) }) {
                        batch = open.batch
                    } else {
                        // Every accepted batch owns its members until terminal settlement; new offers cannot join it.
                        let held = Set(available.batches.filter { $0.end?.status != .stopped }.flatMap { $0.batch.members })
                        let candidates = available.owed.filter {
                            !held.contains($0.id) && !attempted.contains($0.id) && !carried.contains($0.id)
                        }
                        let returns = try await currentReturns(await currentQueueMoments(candidates))
                        guard !Task.isCancelled else { return }
                        let door = returns.lazy.compactMap(Self.replyDoor).first
                        let current = returns.filter { Self.replyDoor($0).map { $0 == door } ?? true }
                        guard !current.isEmpty else { break }
                        let proposed = Attention.Batch(route: session, deliveryID: "return:" + UUID().uuidString,
                            members: current.map(\.id), digest: try Self.returnDigest(current))
                        batch = try await Attention.accept(proposed, dataRoot: dataRoot)
                    }
                } catch {
                    oweReturn(available.owed, session: session, error: error)
                    attempted.formUnion(available.owed.map(\.id))
                    break
                }
                let ids = batch.members
                carried.formUnion(ids)
                attempted.formUnion(ids)
                attempted.insert(batch.deliveryID)
                let proceed = await returnBatch(batch)
                read = await settle {
                    await self.releaseReturn(ids, route: session)
                }
                guard proceed, !Task.isCancelled else { return }
            }
        } while returning[session] == true && !Task.isCancelled
    }

    private static func replyDoor(_ experience: Experience) -> String? {
        guard let reply = experience.happening?.reply else { return nil }
        let route = TurnEnvelope.fromPersistedMetadata(try? JSONValue.parse(Data(reply.utf8)))?.replyRoute
        return (route?.surface ?? "") + ":" + (route?.destinationId ?? "")
    }

    private func oweRead(_ route: String, error: any Error) {
        RepairOwed.owe(dataRoot, id: "attention.owed:" + route, kind: .message,
            operation: "attention.owed:" + route, owner: route,
            words: "What is still owed to \(route) could not be read: " + error.localizedDescription,
            lever: "Repair the experience record; unresolved happenings remain owed until the route is offered again.")
    }

    func owedOnRoute(_ route: String) async throws -> [Experience] {
        do {
            let owed = try await Attention.owed(dataRoot: dataRoot).filter {
                route == Attention.stream ? [nil, Attention.stream].contains($0.happening?.route) : $0.happening?.route == route
            }
            await RepairOwed.settle(dataRoot, operation: "attention.owed:" + route,
                evidence: .init(source: "attention", id: route)).value
            return owed
        } catch {
            oweRead(route, error: error)
            throw error
        }
    }

    func release(_ ids: [String], route: String) async -> [Experience]? {
        carried.subtract(ids)
        return try? await owedOnRoute(route)
    }

    private struct ReturnRead: Sendable {
        let owed: [Experience]
        let batches: [(batch: Attention.Batch, end: Attention.BatchEnd?)]
    }

    private func readReturns(_ session: String) async -> ReturnRead? {
        guard let owed = try? await owedOnRoute(session) else { return nil }
        do {
            let batches = try await Attention.batches(on: session, dataRoot: dataRoot)
            return ReturnRead(owed: owed, batches: batches)
        } catch {
            oweRead(session, error: error)
            return nil
        }
    }

    private func releaseReturn(_ ids: [String], route: String) async -> ReturnRead? {
        carried.subtract(ids)
        return await readReturns(route)
    }

    private func currentReturns(_ fresh: [Experience]) async throws -> [Experience] {
        var current: [Experience] = [], superseded: [Experience] = []
        let jobs = try AgentJobStore(dataRoot: dataRoot).jobs()
        for experience in fresh {
            guard let happening = experience.happening, happening.subject.hasPrefix("job:") else { current.append(experience); continue }
            let id = String(happening.subject.dropFirst(4)), job = jobs.first { $0.id == id }
            if let job, happening.once == "job:" + job.id + ":" + job.state.rawValue { current.append(experience) } else { superseded.append(experience) }
        }
        await Attention.letGo(superseded, reason: .expired, dataRoot: dataRoot)
        return current
    }

    private func oweReturn(_ members: [Experience], session: String, error: any Error) {
        for experience in members {
            RepairOwed.owe(dataRoot, id: "return:" + experience.id, kind: .message, operation: "attention.return:" + experience.id,
                owner: session,
                words: "What came back for \(session) could not be returned there: \(error.localizedDescription). It stays owed to that conversation.",
                lever: "Repair the named conversation or its delivery route; the return is attended again when attention next opens.")
        }
    }

    private func returnBatch(_ batch: Attention.Batch) async -> Bool {
        let result: Result<Returned, Error>
        do {
            let members = try await Attention.members(of: batch, dataRoot: dataRoot)
            let conversations = try SessionConversation(dataRoot: dataRoot, includingArchived: true)
            result = .success(try await returnToConversation(members, batch: batch, kind: conversations.kind(batch.route)))
        } catch { result = .failure(error) }
        let status: Attention.BatchEnd.Status
        let evidence: Experience.Ref
        let proceed: Bool
        switch result {
        case .success(let returned):
            status = Task.isCancelled ? .stopped : returned.status
            evidence = returned.evidence
            proceed = !Task.isCancelled
        case .failure(let error):
            guard error is CancellationError || Task.isCancelled else { oweBatch(batch, error: error); return true }
            status = .stopped
            evidence = .init(source: "codex-completion-lifecycle", id: batch.deliveryID)
            proceed = false
        }
        if case .failure(let error) = await finishReturn(batch, status: status, evidence: evidence) { oweBatch(batch, error: error) }
        return proceed
    }

    private func oweBatch(_ batch: Attention.Batch, error: any Error) {
        RepairOwed.owe(dataRoot, id: batch.deliveryID, kind: .message, operation: "attention.return:" + batch.deliveryID,
            owner: batch.route, words: "Return batch \(batch.deliveryID) remains unresolved: " + error.localizedDescription,
            lever: "Repair this batch's named evidence or conversation; preserve its recorded members and digest.")
    }

    private func finishReturn(_ batch: Attention.Batch, status: Attention.BatchEnd.Status, evidence: Experience.Ref) async -> Result<Void, Error> {
        let lifecycle = lifecycle
        return await settle {
            do {
                let settledStatus = status == .stopped ? try await lifecycle.stopReturn(batch) : status
                try await Attention.finish(batch, status: settledStatus, by: evidence, dataRoot: self.dataRoot)
                await RepairOwed.settle(self.dataRoot, operation: "attention.return:" + batch.deliveryID, evidence: evidence).value
                for id in batch.members {
                    await RepairOwed.settle(self.dataRoot, operation: "attention.return:" + id, evidence: evidence).value
                }
                return .success(())
            } catch {
                return .failure(error)
            }
        }
    }

    func currentQueueMoments(_ happenings: [Experience]) async -> [Experience] {
        func handle(_ experience: Experience) -> String? {
            guard let happening = experience.happening, happening.kind == .moment, happening.subject.hasPrefix("queue:") else { return nil }
            return String(happening.subject.dropFirst("queue:".count))
        }
        let moments = happenings.compactMap { experience in handle(experience).map { (experience: experience, handle: $0) } }
        guard !moments.isEmpty else { return happenings }
        func unavailable(_ experience: Experience, handle: String, _ cause: String) {
            RepairOwed.owe(dataRoot, id: "queue-moment:" + experience.id, kind: .message,
                operation: "attention.queue:" + experience.id, owner: handle,
                words: "The queued moment is waiting on its Desk evidence: " + cause + ". It remains owed and was not presented as due.",
                lever: "Repair the named Desk record; its change re-offers still-owed moments to their conversations for a fresh Desk read.")
        }
        let store = SwiftNativeDeskStore(dataRoot: dataRoot)
        let items: [DeskItem]
        do { items = try await store.liveState().items }
        catch is CancellationError { return happenings.filter { handle($0) == nil } }
        catch {
            for moment in moments { unavailable(moment.experience, handle: moment.handle, error.localizedDescription) }
            return happenings.filter { handle($0) == nil }
        }
        var current: [Experience] = []
        let now = Date()
        let plan = happenings.contains { MyQueue.isCausalMoment($0.happening) }
            ? DeskSequencing.compute(DeskState(items: items, generatedTs: ""), now: now) : nil
        for experience in happenings {
            guard let key = handle(experience) else { current.append(experience); continue }
            if let item = items.first(where: { $0.handle == key }) {
                await RepairOwed.settle(dataRoot, operation: "attention.queue:" + experience.id,
                    evidence: .init(source: "desk", id: key)).value
                if item.status == .done {
                    await Attention.settle([experience], by: .init(source: "desk", id: key), dataRoot: dataRoot)
                } else if item.status == .canceled {
                    await Attention.letGo([experience], reason: .cancelled, dataRoot: dataRoot)
                } else if MyQueue.isCausalMoment(experience.happening) {
                    if let entry = MyQueue.causalEntry(item), let wait = entry.step.causalWait,
                       experience.happening?.once.hasPrefix(MyQueue.causalPrefix(key, wait)) == true,
                       plan?.byHandle[key]?.isReady == true, !MyQueue.isOver(entry, at: now) {
                        current.append(experience)
                    } else {
                        await Attention.letGo([experience], reason: .abandoned, dataRoot: dataRoot)
                    }
                } else if item.step?.causalWait != nil {
                    await Attention.letGo([experience], reason: .abandoned, dataRoot: dataRoot)
                } else { current.append(experience) }
            } else {
                do {
                    guard let archived = try await store.archivedRecords().first(where: { $0.handle == key }) else {
                        unavailable(experience, handle: key, "no live or archived record for " + key)
                        continue
                    }
                    await RepairOwed.settle(dataRoot, operation: "attention.queue:" + experience.id,
                        evidence: .init(source: "desk", id: key)).value
                    if archived.finalStatus == .done {
                        await Attention.settle([experience], by: .init(source: "desk", id: key), dataRoot: dataRoot)
                    } else {
                        await Attention.letGo([experience], reason: archived.finalStatus == .canceled ? .cancelled : .expired, dataRoot: dataRoot)
                    }
                } catch is CancellationError { continue }
                catch { unavailable(experience, handle: key, error.localizedDescription) }
            }
        }
        return current
    }

    /// A delivery the completion ledger already holds (delivered, cached for its own redelivery, running, or unknown and owed as repair) is that
    /// ledger's: the return settles there and is never run again.
    private struct HeldByLedger: Error {}

    private struct Returned: Sendable {
        let evidence: Experience.Ref
        let status: Attention.BatchEnd.Status
    }

    private static func returnText(_ happenings: [Experience]) throws -> String {
        try happenings.map { experience in
            guard let happening = experience.happening else { throw Attention.RecordError.missingHappening(experience.id) }
            return happening.words + (happening.shows.map { "\n```\n" + $0 + "\n```" } ?? "")
        }.joined(separator: "\n")
    }

    private static func returnDigest(_ happenings: [Experience]) throws -> String {
        SHA256.hash(data: Data(try returnText(happenings).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func returnToConversation(_ happenings: [Experience], batch: Attention.Batch, kind: ChatThreadKind?) async throws -> Returned {
        let session = batch.route, deliveryID = batch.deliveryID, digest = batch.digest
        let ledger = Experience.Ref(source: "codex-completion-lifecycle", id: deliveryID)
        // A saved claim is owned by the lifecycle even without an answer; never steer or run it a second time.
        if let status = try await lifecycle.attentionReturnState(batch) {
            return Returned(evidence: ledger, status: status)
        }
        guard let kind, NativeAgentChatSessionID.normalizedPathComponent(session) == session else {
            throw StandingBotsError.invalidValue("The return's recorded conversation is unavailable. Restore its session record before returning it.")
        }
        guard try Self.returnDigest(happenings) == digest else {
            throw StandingBotsError.invalidValue("The recorded batch's happening text changed; its members and digest were preserved and no model ran.")
        }
        let (returned, taint, fileAccess, contact) = try prepareReturn(happenings, session: session, kind: kind)
        let promised = returned.first { $0.reply != nil }
        let text = try Self.returnText(happenings)
        let runID = CausalTransitionEvidence.opaqueIdentity(deliveryID)
        let binding = CodexCompletionTranscriptBinding(deliveryId: deliveryID, requestDigest: digest, model: "", reasoningEffort: nil)
        var origin = ChatMessageOrigin(surface: Attention.stream, agent: "self", authored: .agent)
        origin.peerSources = taint.checkpointSources
        let request = TurnRequest(message: text, sessionID: session, fileAccess: fileAccess.mode ?? "auto", surface: "chat", suppressUserAppend: true,
            envelope: TurnEnvelope(surface: "chat", agent: "self", declaredRemote: false),
            verifiedSessionID: session, origin: origin,
            pinnedRunID: runID, codexCompletion: binding, threadKind: kind)
        var turn = request.turn(dataRoot: dataRoot).with(\.fileAccessCeiling, fileAccess)
        turn.peerSteering = taint
        let lifecycle = lifecycle
        func claim(_ route: AgentBridgeCompletionRoute?) async throws {
            switch try await lifecycle.claim(deliveryId: deliveryID, requestDigest: digest, sessionId: session,
                responseRunId: runID, route: route, principal: "self", source: Attention.stream) {
            case .start: return
            case .conflict: throw StandingBotsError.invalidValue("This return's recorded attempt carried other words; it was not run or delivered again.")
            case .settled(let delivery):
                if delivery?.status == "stopped" { throw CancellationError() }
                throw HeldByLedger()
            case .cached, .inProgress, .outcomeUnknown: throw HeldByLedger()
            }
        }
        let client = try engine.resolve().chatClient(profile: .bridge)
        try Task.checkCancellation()
        let admitted: TurnAdmission.Admitted<(ChatResponse, Turn, AgentBridgeCompletionRoute)>
        do {
            admitted = try await TurnAdmission.admittedRun(turn: turn, arrival: request.arrival(.hidden),
                dataRoot: dataRoot, waitForCapacity: true) { turn in
                // An open turn answers through its own door. Resolve a reply route only when this return runs on its own.
                let target = try await self.returnDestination(contact: contact, promised: promised, session: session)
                try await claim(target)
                // The return's turn takes this news as its input now: a held send's answer in it is delivered.
                await HeldSends.delivered(HeldSends.answers(inNews: happenings), via: "news", dataRoot: self.dataRoot)
                var turn = turn
                turn.envelope = turn.envelope?.withDeliveryRoute(target.chatToolReplyRoute)
                do {
                    let response = try await request.chat(on: client, holding: turn)
                    if response.terminalState == .interrupted { throw CancellationError() }
                    let stopped = Task.isCancelled || response.terminalState == .stopped
                    let saved: Result<Void, Error> = await settle {
                        do {
                            try await lifecycle.cacheResponse(response, deliveryId: deliveryID, requestDigest: digest, stopped: stopped)
                            return .success(())
                        } catch { return .failure(error) }
                    }
                    try saved.get()
                    return (response, turn, target)
                } catch {
                    if !(error is CancellationError) && !Task.isCancelled {
                        let failed: Result<Void, Error> = await settle {
                            do {
                                try await lifecycle.markOutcomeUnknown(deliveryId: deliveryID, requestDigest: digest,
                                    detail: "Return interrupted; never rerun automatically: " + error.localizedDescription)
                                return .success(())
                            } catch { return .failure(error) }
                        }
                        try failed.get()
                    }
                    throw error
                }
            }
        } catch is HeldByLedger { return Returned(evidence: ledger, status: .completed) }
        try Task.checkCancellation()
        switch admitted {
        case .steered(let reading):
            do { try await claim(nil) } catch is HeldByLedger { return Returned(evidence: ledger, status: .completed) }
            await HeldSends.delivered(HeldSends.answers(inNews: happenings), via: "news", dataRoot: dataRoot)
            let saved: Result<Void, Error> = await settle {
                do {
                    try await lifecycle.recordDelivery(.init(status: "steered", surface: "chat",
                        delivery: "read_in_turn:" + reading.turnID, artifactCount: 0, attempts: 0,
                        reason: "The agent's turn in progress read it; that turn's reply answers it."), deliveryId: deliveryID, requestDigest: digest)
                    return .success(())
                } catch { return .failure(error) }
            }
            try saved.get()
        case .ran(let (response, heldTurn, target)):
            guard response.terminalState != .stopped else { throw CancellationError() }
            let evidence = try await settleReturn(response, turn: heldTurn, target: target, contact: contact,
                session: session, deliveryID: deliveryID, digest: digest, ledger: ledger, client: client)
            return Returned(evidence: evidence, status: .completed)
        }
        return Returned(evidence: .init(source: "conversation", id: session), status: .completed)
    }

    private func prepareReturn(_ happenings: [Experience], session: String, kind: ChatThreadKind)
        throws -> ([Happening], PeerDataTaint, ICloudChatFileAccessPolicy.Ceiling, AgentPeerContact?) {
        let returned = try happenings.map { experience in
            guard let happening = experience.happening else {
                throw StandingBotsError.invalidValue("Return \(experience.id) has no happening payload; repair its recorded evidence.")
            }
            return happening
        }
        let peers = returned.flatMap { ($0.peers ?? []) + ($0.elevated ?? []) }
        let taint = PeerDataTaint(dataRoot: dataRoot, restoring: peers)
        var fileAccess = ICloudChatFileAccessPolicy.Ceiling()
        // A line's commissioning turn owns its steering and file ceiling; moving its news cannot discard either.
        for happening in returned where happening.subject.hasPrefix("job:") {
            let job = try AgentJobStore(dataRoot: dataRoot).job(String(happening.subject.dropFirst(4)))
            guard job.commission.session == session else {
                throw StandingBotsError.invalidValue("The job's return no longer matches its commissioning conversation.")
            }
            for peer in (job.peers ?? []) + (job.elevated ?? []) { taint.mark(dataRoot: dataRoot, peer: peer) }
            fileAccess = fileAccess.intersecting(job.fileAccess ?? .init())
        }
        let contact: AgentPeerContact?
        if kind == .agent {
            let matches = try AgentPeerStore(dataRoot: dataRoot).list().filter { session.hasPrefix(ContactThread.prefix(owner: $0.id)) }
            guard matches.count == 1, let peer = matches.first else {
                throw StandingBotsError.invalidValue("The return's contact is missing or ambiguous; restore its saved identity before returning its news.")
            }
            contact = peer
        } else { contact = nil }
        return (returned, taint, fileAccess, contact)
    }

    private func returnDestination(contact: AgentPeerContact?, promised: Happening?, session: String) async throws -> AgentBridgeCompletionRoute {
        if let contact {
            return AgentBridgeCompletionRoute(surface: AgentConversationStore.heldReplySurface, sessionId: session,
                destinationId: contact.id, threadId: "mcp-" + contact.id)
        }
        let saved: ChatToolSessionContext.ReplyRoute
        if let reply = promised?.reply {
            let metadata = try JSONValue.parse(Data(reply.utf8))
            guard let envelope = TurnEnvelope.fromPersistedMetadata(metadata), HumanConversationReader.routeAvailable(envelope) else {
                throw StandingBotsError.invalidValue("The promise's recorded reply route is unavailable. Restore that route before replying.")
            }
            saved = envelope.replyRoute
        } else {
            guard let destination = try await HumanConversationReader.readForSessionDelivery(sessionID: session, dataRoot: dataRoot) else {
                throw StandingBotsError.invalidValue("The conversation has no available reply route. Restore its recorded door before returning its news.")
            }
            saved = destination
        }
        return AgentBridgeCompletionRoute(surface: saved.surface, sessionId: session,
            destinationId: saved.destinationId, threadId: saved.threadId, sourceKey: saved.sourceKey,
            replyTo: saved.replyTo, correlationId: saved.correlationId, requesterUserId: saved.requesterUserId)
    }

    private func settleReturn(_ response: ChatResponse, turn: Turn, target: AgentBridgeCompletionRoute, contact: AgentPeerContact?,
                              session: String, deliveryID: String, digest: String, ledger: Experience.Ref,
                              client: SwiftNativeChatOrchestrationClient) async throws -> Experience.Ref {
        let lifecycle = lifecycle
        if let contact {
            try await AgentContactHeldAnswer.complete(dataRoot: dataRoot, peer: contact, session: session,
                deliveryID: deliveryID, requestDigest: digest, response: response, client: client, turn: turn, lifecycle: lifecycle)
            return .init(source: "conversation", id: session)
        }
        let answer = ChatResponse.answerOnly(response.output, workingCommentaryCharacters: response.workingCommentaryCharacters)
        let result = await AgentBridgeCompletionRouter.deliverAnswer(turn: turn, deliveryId: deliveryID, requestDigest: digest,
            text: answer, attachments: response.attachments ?? [], route: target, client: client,
            sender: completionSender, lifecycle: lifecycle)
        // An answer the door did not confirm is cached in the completion ledger, whose reconciliation delivers it: the return is the ledger's.
        guard result.status == "completed" else {
            nativeLog("MindStream: the return's reply to %@ is not confirmed (%@); the completion ledger holds it", session, result.reason ?? result.status)
            return ledger
        }
        return .init(source: "conversation", id: session)
    }
}
