import ProviderRouting
import SenseCore
import MindCore
import CryptoKit
import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MindStream+Returns.swift` | Return conversations under their access ceiling, settle whole inline answers and preserve causal moments, waits and endings |

extension MindStream {
    public func returnTo(_ session: String, _ happenings: [Experience]) async {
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
                        let held = Set(available.batches.filter { $0.end?.status != .stopped }.flatMap { $0.batch.members })
                        let candidates = available.owed.filter {
                            !held.contains($0.id) && !attempted.contains($0.id)
                        }
                        let currentMoments = await currentQueueMoments(candidates)
                        let returns = try await currentReturns(currentMoments.happenings, on: session)
                        guard !Task.isCancelled else { return }
                        let door = returns.lazy.compactMap(Self.replyDoor).first
                        var current = returns.filter { Self.replyDoor($0).map { $0 == door } ?? true }
                        let older = current.filter(Self.receiptOnly).sorted { $0.at < $1.at }.dropLast(Self.receiptsCarried)
                        if !older.isEmpty {
                            try await Attention.accept(Array(older), by: .init(source: "conversation", id: session), dataRoot: dataRoot)
                            let noted = Set(older.map(\.id))
                            current.removeAll { noted.contains($0.id) }
                        }
                        guard current.contains(where: { !Self.receiptOnly($0) }) else { break }
                        let proposed = Attention.Batch(route: session, deliveryID: "return:" + UUID().uuidString,
                            members: current.map(\.id), digest: try Self.returnDigest(current))
                        batch = try await Attention.accept(proposed, dataRoot: dataRoot)
                    }
                } catch {
                    oweReturn(available.owed, session: session, error: error)
                    attempted.formUnion(available.owed.map(\.id))
                    break
                }
                attempted.formUnion(batch.members)
                attempted.insert(batch.deliveryID)
                let (proceed, obsolete) = await returnBatch(batch, available: available)
                if obsolete { attempted.subtract(batch.members) }
                read = await settle {
                    await self.readReturns(session)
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

    private static let receiptsCarried = 20

    private static func receiptOnly(_ experience: Experience) -> Bool {
        experience.happening.map(AgentConversationStore.isDeliveryReceipt) ?? false
    }

    func receiptsNeedingThought(_ happenings: [Experience]) async -> [Experience] {
        guard happenings.allSatisfy({ Self.receiptOnly($0) && $0.happening?.route == Attention.stream }) else { return happenings }
        let open: [DeskItem]
        do {
            open = try await DeskStore(dataRoot: dataRoot).liveState().items.filter { !$0.status.isTerminal }
        } catch {
            nativeLog("MindStream: delivery waits could not be checked; receipts stay in the thought: %@", error.localizedDescription)
            return happenings
        }
        let dependencies = Set(open.flatMap(\.blockedOn))
        func namesExchange(_ exchange: String) -> Bool {
            open.contains { item in
                [item.waitingOn, item.blockedReason].compactMap { $0 }.contains { wait in
                    wait.split { !$0.isLetter && !$0.isNumber && $0 != "-" && $0 != "_" }.contains(Substring(exchange))
                }
            }
        }
        var needed: [Experience] = []
        for receipt in happenings {
            guard let happening = receipt.happening, happening.subject.hasPrefix("conversation:") else {
                needed.append(receipt)
                continue
            }
            let exchange = String(happening.once.dropFirst(AgentConversationStore.deliveredOnce.count))
            let row = String(happening.subject.dropFirst("conversation:".count))
            if exchange.isEmpty || row.isEmpty || dependencies.contains("exp:" + exchange)
                || dependencies.contains("exp:" + receipt.id) || namesExchange(exchange) {
                needed.append(receipt)
                continue
            }
            await settle {
                do {
                    try await Attention.accept([receipt], by: .init(source: "agents/conversations", id: row), dataRoot: self.dataRoot)
                } catch {
                    nativeLog("MindStream: delivery receipt %@ remains owed: %@", receipt.id, error.localizedDescription)
                }
            }
        }
        return needed
    }

    func oweRead(_ route: String, error: any Error) {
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

    struct ReturnRead: Sendable {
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

    private func classifyReturns(_ happenings: [Experience], on route: String) throws -> (obsolete: [Experience], read: [Experience]) {
        let silent = happenings.filter { experience in
            guard let once = experience.happening?.once, once.hasPrefix(HeldSends.silenceOnce) else { return false }
            let id = String(once.dropFirst(HeldSends.silenceOnce.count))
            return !HeldSends(dataRoot: dataRoot).read(id).owed
        }
        let returns = happenings.filter { $0.happening?.subject.hasPrefix("job:") == true }
        guard !returns.isEmpty else { return (silent, []) }
        let jobs = try AgentJobStore(dataRoot: dataRoot).jobs()
        var obsolete = silent, read: [Experience] = []
        for experience in returns {
            guard let happening = experience.happening else { continue }
            let id = happening.subject.dropFirst(4)
            guard let job = jobs.first(where: { $0.id == id && happening.once == $0.returnOnce }) else {
                obsolete.append(experience)
                continue
            }
            if job.receivedIn == route { read.append(experience) }
        }
        return (obsolete, read)
    }

    func currentReturns(_ fresh: [Experience], on route: String) async throws -> [Experience] {
        let (obsolete, read) = try classifyReturns(fresh, on: route)
        var happenings = fresh
        if !obsolete.isEmpty {
            await Attention.letGo(obsolete, reason: .expired, dataRoot: dataRoot)
            let gone = Set(obsolete.map(\.id))
            happenings.removeAll { gone.contains($0.id) }
        }
        guard !read.isEmpty else { return happenings }
        do {
            try await Attention.accept(read, by: Self.readIn(route), dataRoot: dataRoot)
        } catch {
            nativeLog("MindStream: whether a line's return was already read whole could not be settled; it is delivered as usual: %@",
                error.localizedDescription)
            return happenings
        }
        await Self.settleReturnRepairs(read.map(\.id), by: Self.readIn(route), dataRoot: dataRoot)
        nativeLog("MindStream: %ld line return(s) already read whole by agent.read settled without a turn", read.count)
        let settled = Set(read.map(\.id))
        return happenings.filter { !settled.contains($0.id) }
    }

    private static func settleReturnRepairs(_ ids: [String], by evidence: Experience.Ref, dataRoot: URL) async {
        for id in ids { await RepairOwed.settle(dataRoot, operation: "attention.return:" + id, evidence: evidence).value }
    }

    private static func readIn(_ route: String) -> Experience.Ref { .init(source: "conversation", id: route) }

    private func oweReturn(_ members: [Experience], session: String, error: any Error) {
        for experience in members {
            RepairOwed.owe(dataRoot, id: "return:" + experience.id, kind: .message, operation: "attention.return:" + experience.id,
                owner: session,
                words: "What came back for \(session) could not be returned there: \(error.localizedDescription). It stays owed to that conversation.",
                lever: "Repair the named conversation or its delivery route; the return is attended again when attention next opens.")
        }
    }

    private func returnBatch(_ batch: Attention.Batch, available: ReturnRead) async -> (proceed: Bool, obsolete: Bool) {
        let reader = CausalTransitionEvidence.opaqueIdentity(batch.deliveryID)
        do {
            guard try await Attention.claim(batch, reader: reader, dataRoot: dataRoot) else {
                throw ExperienceStore.LawError.otherAttempt(batch.deliveryID, reader)
            }
        } catch { oweBatch(batch, error: error); return (true, false) }
        let result: Result<Returned, Error>
        do {
            let members = try await Attention.members(of: batch, dataRoot: dataRoot)
            let conversations = try SessionConversation(dataRoot: dataRoot, includingArchived: true)
            result = .success(try await returnToConversation(members, batch: batch, kind: conversations.kind(batch.route), available: available))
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
            guard error is CancellationError || Task.isCancelled else { oweBatch(batch, error: error); return (true, false) }
            status = .stopped
            evidence = .init(source: "codex-completion-lifecycle", id: batch.deliveryID)
            proceed = false
        }
        if case .failure(let error) = await finishReturn(batch, reader: reader, status: status, evidence: evidence) {
            oweBatch(batch, error: error)
        } else if case .success(let returned) = result, returned.read, status == .completed {
            nativeLog("MindStream: %ld return(s) already read whole settled without another turn", batch.members.count)
        }
        let obsolete = (try? result.get())?.obsolete == true
        return (proceed, obsolete)
    }

    private func inlineChecks(_ members: [Experience], excluding read: [Experience], on session: String) throws -> Bool {
        guard members.contains(where: { $0.happening?.door.hasPrefix("bot-run:") == true }) else { return false }
        let seen = Set(read.map(\.id))
        let remaining = members.filter { !seen.contains($0.id) }
        guard remaining.allSatisfy({ $0.happening?.door.hasPrefix("bot-run:") == true }) else { return false }
        let rows = try AgentConversationStore(dataRoot: dataRoot).records(reconcilingApprovals: false)
        return remaining.allSatisfy { member in
            guard let news = member.happening, news.kind == .returned, news.route == session, news.reply == nil else { return false }
            return rows.contains { row in
                row.scopeSessionID == session && row.agent == news.door && news.subject == "conversation:" + row.id
                    && news.once == "reply:" + row.operationID && row.shownInline == row.operationID + ":ready" && row.completedCheck != nil
            }
        }
    }

    private func oweBatch(_ batch: Attention.Batch, error: any Error) {
        RepairOwed.owe(dataRoot, id: batch.deliveryID, kind: .message, operation: "attention.return:" + batch.deliveryID,
            owner: batch.route, words: "Return batch \(batch.deliveryID) remains unresolved: " + error.localizedDescription,
            lever: "Repair this batch's named evidence or conversation; preserve its recorded members and digest.")
    }

    private func finishReturn(_ batch: Attention.Batch, reader: String, status: Attention.BatchEnd.Status,
                              evidence: Experience.Ref) async -> Result<Void, Error> {
        let lifecycle = lifecycle
        return await settle {
            do {
                let settledStatus = status == .stopped ? try await lifecycle.stopReturn(batch) : status
                try await Attention.finish(batch, reader: reader, status: settledStatus, by: evidence, dataRoot: self.dataRoot)
                await RepairOwed.settle(self.dataRoot, operation: "attention.return:" + batch.deliveryID, evidence: evidence).value
                await Self.settleReturnRepairs(batch.members, by: evidence, dataRoot: self.dataRoot)
                return .success(())
            } catch {
                return .failure(error)
            }
        }
    }

    func currentQueueMoments(_ happenings: [Experience]) async -> (happenings: [Experience], triggers: [String: String]) {
        func handle(_ experience: Experience) -> String? {
            guard let happening = experience.happening, happening.kind == .moment, happening.subject.hasPrefix("queue:") else { return nil }
            return String(happening.subject.dropFirst("queue:".count))
        }
        let moments = happenings.compactMap { experience in handle(experience).map { (experience: experience, handle: $0) } }
        guard !moments.isEmpty else { return (happenings, [:]) }
        func unavailable(_ experience: Experience, handle: String, _ cause: String, deskJournal: Bool = false) {
            RepairOwed.owe(dataRoot, id: "queue-moment:" + experience.id, kind: .message,
                operation: "attention.queue:" + experience.id, owner: handle,
                words: "The queued moment is waiting on its Desk evidence: " + cause + ". It remains owed and was not presented as due.",
                lever: deskJournal ? DeskError.repairAction : nil,
                nextCall: deskJournal ? DeskRepairAction.nextCall : nil)
        }
        let store = DeskStore(dataRoot: dataRoot)
        let items: [DeskItem]
        do { items = try await store.liveState().items }
        catch is CancellationError { return (happenings.filter { handle($0) == nil }, [:]) }
        catch {
            for moment in moments {
                unavailable(moment.experience, handle: moment.handle, error.localizedDescription,
                            deskJournal: (error as? DeskError)?.needsJournalRepair == true)
            }
            return (happenings.filter { handle($0) == nil }, [:])
        }
        func refiled(_ item: DeskItem, after moment: Experience) -> Bool {
            guard let filed = item.step?.filedAt.flatMap(DeskClock.parseISO), let born = DeskClock.parseISO(moment.at) else { return false }
            return filed > born
        }
        var current: [Experience] = []
        var triggers: [String: String] = [:]
        let now = Date()
        lazy var plan = DeskSequencing.compute(items: items, now: now)
        for experience in happenings {
            guard let key = handle(experience) else { current.append(experience); continue }
            if let item = items.first(where: { $0.handle == key }) {
                if item.status == .done {
                    do { try await Attention.accept([experience], by: .init(source: "desk", id: key), dataRoot: dataRoot) }
                    catch { unavailable(experience, handle: key, error.localizedDescription); continue }
                } else if item.status == .canceled {
                    await Attention.letGo([experience], reason: .cancelled, dataRoot: dataRoot)
                } else if item.step?.statusIsUnreadable == true {
                    continue
                } else if MyQueue.isCausalMoment(experience.happening) {
                    if let happening = experience.happening, let step = MyQueue.causalStep(item, in: items, for: happening, at: now) {
                        guard plan.byHandle[key]?.isReady == true else { continue }
                        if MyQueue.isPursuitReturn(happening) {
                            let free = await MyQueueReady.freeState(dataRoot: dataRoot, at: now)
                            guard free.idle, now >= free.deadline else { continue }
                        } else if let trigger = step.causalWait?.trigger.words, happening.shows?.contains(trigger) == true {
                            triggers[experience.id] = trigger
                        }
                        current.append(experience)
                    } else {
                        await Attention.letGo([experience], reason: .abandoned, dataRoot: dataRoot)
                    }
                } else if item.waitsOnParty || item.step?.causalWait != nil || refiled(item, after: experience) {
                    await Attention.letGo([experience], reason: .abandoned, dataRoot: dataRoot)
                } else { current.append(experience) }
                await RepairOwed.settle(dataRoot, operation: "attention.queue:" + experience.id,
                    evidence: .init(source: "desk", id: key)).value
            } else {
                do {
                    guard let archived = try await store.archivedRecords().first(where: { $0.handle == key }) else {
                        unavailable(experience, handle: key, "no live or archived record for " + key)
                        continue
                    }
                    if archived.finalStatus == .done {
                        try await Attention.accept([experience], by: .init(source: "desk", id: key), dataRoot: dataRoot)
                    } else {
                        await Attention.letGo([experience], reason: archived.finalStatus == .canceled ? .cancelled : .expired, dataRoot: dataRoot)
                    }
                    await RepairOwed.settle(dataRoot, operation: "attention.queue:" + experience.id,
                        evidence: .init(source: "desk", id: key)).value
                } catch is CancellationError { continue }
                catch { unavailable(experience, handle: key, error.localizedDescription) }
            }
        }
        return (current, triggers)
    }

    private struct HeldByLedger: Error { let status: Attention.BatchEnd.Status }

    private struct Returned: Error {
        let evidence: Experience.Ref
        let status: Attention.BatchEnd.Status
        var read = false
        var obsolete = false
    }

    private static func returnText(_ happenings: [Experience]) throws -> String {
        try happenings.map { experience in
            guard let happening = experience.happening else { throw Attention.RecordError.missingHappening(experience.id) }
            return happening.admittedWords + (happening.shows.map { "\n```\n" + $0 + "\n```" } ?? "")
        }.joined(separator: "\n")
    }

    private static func returnDigest(_ happenings: [Experience]) throws -> String {
        SHA256.hash(data: Data(try returnText(happenings).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func returnToConversation(_ happenings: [Experience], batch: Attention.Batch, kind: ChatThreadKind?,
                                      available: ReturnRead) async throws -> Returned {
        let session = batch.route, deliveryID = batch.deliveryID, digest = batch.digest
        let ledger = Experience.Ref(source: "codex-completion-lifecycle", id: deliveryID)
        if let status = try await lifecycle.attentionReturnState(batch) {
            return Returned(evidence: ledger, status: status)
        }
        let superseded = try classifyReturns(happenings, on: session).obsolete
        if !superseded.isEmpty {
            await Attention.letGo(superseded, reason: .expired, dataRoot: dataRoot)
            return Returned(evidence: ledger, status: .stopped, obsolete: true)
        }
        guard let kind, NativeAgentChatSessionID.normalizedPathComponent(session) == session else {
            throw StandingBotsError.invalidValue("The return's recorded conversation is unavailable. Restore its session record before returning it.")
        }
        guard try Self.returnDigest(happenings) == digest else {
            throw StandingBotsError.invalidValue("The recorded batch's happening text changed; its members and digest were preserved and no model ran.")
        }
        let (returned, taint, fileAccess, contact) = try prepareReturn(happenings, session: session, kind: kind)
        let promised = returned.first { $0.reply != nil }
        let words = try Self.returnText(happenings)
        let audience = "\n[What you answer now is said in this conversation.]"
        let progress = kind.isPersonConversation ? try await returnProgress(batch, returned: returned, available: available) : ""
        let text = words + progress + audience
        let runID = CausalTransitionEvidence.opaqueIdentity(deliveryID)
        let binding = CodexCompletionTranscriptBinding(deliveryId: deliveryID, requestDigest: digest, model: "", reasoningEffort: nil)
        var origin = ChatMessageOrigin(surface: Attention.stream, agent: "self", authored: .agent)
        origin.peerSources = taint.checkpointSources
        let request = TurnRequest(message: text, sessionID: session, fileAccess: fileAccess.mode ?? "auto", surface: "chat", suppressUserAppend: true,
            envelope: TurnEnvelope(surface: "chat", agent: "self", declaredRemote: false),
            verifiedSessionID: session, origin: origin,
            pinnedRunID: runID, codexCompletion: binding, queryUserMessage: progress.isEmpty ? nil : .some(words + audience), threadKind: kind)
        var turn = request.turn(dataRoot: dataRoot).with(\.fileAccessCeiling, fileAccess)
        turn.peerSteering = taint
        let lifecycle = lifecycle
        func claim(_ route: AgentBridgeCompletionRoute?) async throws {
            switch try await lifecycle.claim(deliveryId: deliveryID, requestDigest: digest, sessionId: session,
                responseRunId: runID, route: route, principal: "self", source: Attention.stream) {
            case .start: return
            case .conflict: throw StandingBotsError.invalidValue("This return's recorded attempt carried other words; it was not run or delivered again.")
            case .settled(let delivery) where delivery?.status == "stopped": throw CancellationError()
            case .settled, .cached, .inProgress, .outcomeUnknown:
                guard let status = try await lifecycle.attentionReturnState(batch) else { throw ReplyCompletionLedger.LifecycleError.claimMissing }
                throw HeldByLedger(status: status)
            }
        }
        let client = try engine.resolve().chatClient(profile: .bridge)
        try Task.checkCancellation()
        let admitted: TurnAdmission.Admitted<(ChatResponse, Turn, AgentBridgeCompletionRoute)>
        do {
            admitted = try await TurnAdmission.admittedRun(turn: turn, arrival: request.arrival(.hidden),
                dataRoot: dataRoot, waitForCapacity: true) { turn in
                let (late, read) = try self.classifyReturns(happenings, on: session)
                if !late.isEmpty {
                    await Attention.letGo(late, reason: .expired, dataRoot: self.dataRoot)
                    throw Returned(evidence: ledger, status: .stopped, obsolete: true)
                }
                if !happenings.isEmpty, try (read.count == happenings.count || self.inlineChecks(happenings, excluding: read, on: session)) {
                    throw Returned(evidence: Self.readIn(session), status: .completed, read: true)
                }
                let target = try await self.returnDestination(contact: contact, promised: promised, session: session)
                try await claim(target)
                await HeldSends.delivered(HeldSends.answers(inNews: happenings), via: "news", dataRoot: self.dataRoot)
                var turn = turn
                turn.envelope = turn.envelope?.withDeliveryRoute(target.chatToolReplyRoute)
                do {
                    let response = try await request.chat(on: client, holding: turn)
                    if response.terminalState == .interrupted { throw CancellationError() }
                    let stopped = Task.isCancelled || response.terminalState == .stopped
                    try await settle {
                        try await lifecycle.cacheResponse(response, deliveryId: deliveryID, requestDigest: digest, stopped: stopped)
                    }
                    return (response, turn, target)
                } catch {
                    if !(error is CancellationError) && !Task.isCancelled {
                        try await settle {
                            try await lifecycle.markOutcomeUnknown(deliveryId: deliveryID, requestDigest: digest,
                                detail: "Return interrupted; never rerun automatically: " + error.localizedDescription)
                        }
                    }
                    throw error
                }
            }
        } catch let held as HeldByLedger { return Returned(evidence: ledger, status: held.status) }
        catch let read as Returned { return read }
        try Task.checkCancellation()
        switch admitted {
        case .steered(let reading):
            do { try await claim(nil) } catch let held as HeldByLedger { return Returned(evidence: ledger, status: held.status) }
            await HeldSends.delivered(HeldSends.answers(inNews: happenings), via: "news", dataRoot: dataRoot)
            try await settle {
                try await lifecycle.recordDelivery(.init(status: "steered", surface: "chat",
                    delivery: "read_in_turn:" + reading.turnID, artifactCount: 0, attempts: 0,
                    reason: "The agent's turn in progress read it; that turn's reply answers it."), deliveryId: deliveryID, requestDigest: digest)
            }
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
        for ceiling in returned.compactMap(\.taskAccess) { fileAccess = fileAccess.intersecting(ceiling) }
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
                              client: TurnRunner) async throws -> Experience.Ref {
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
        guard result.status == "completed" else {
            nativeLog("MindStream: the return's reply to %@ is not confirmed (%@); the completion ledger holds it", session, result.reason ?? result.status)
            return ledger
        }
        return .init(source: "conversation", id: session)
    }
}
