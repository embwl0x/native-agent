import ProviderRouting
import SenseCore
import MindCore
import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MindStream+Returns.swift` | Offer what is owed to a conversation in batches that share one destination, let go of what no longer stands and give every batch its one ending |

extension Happening {
    static func replyAddress(_ fields: [String: String]?, surface: String) -> String? {
        let address = fields ?? ["surface": surface]
        guard fields != nil || surface == "chat" else { return nil }
        return try? JSONValue.object(address.mapValues(JSONValue.string)).serialize(pretty: false)
    }
}

extension MindStream {
    public func returnTo(_ session: String, _ happenings: [Experience]) async {
        guard !closed else { return }
        await held { await self.returnHeld(session, happenings) }
    }

    struct ReturnPass {
        var again = false
        var offers: [ScopedWaiter]?
    }

    static func workEvidence(_ experience: Experience) -> Bool {
        guard let news = experience.happening, news.kind == .returned else { return false }
        return news.subject.hasPrefix(BodyCommands.subject) || news.subject.hasPrefix("job:")
    }

    private func offerWork(_ incoming: [Experience]? = nil, on session: String) async {
        guard returning[session]?.offers != nil, incoming?.contains(where: Self.workEvidence) != false else { return }
        let done = ScopedWaiter()
        returning[session]?.offers?.append(done)
        defer { done.resume() }
        guard let running = await ChatTurnSteering.shared.openTurnID(in: session),
              let available = await readReturns(session) else { return }
        let held = Set(available.batches.filter { $0.end?.status != .stopped }.flatMap { $0.batch.members })
        let ids = incoming.map { Set($0.map(\.id)) }
        for row in available.owed where !held.contains(row.id) && ids?.contains(row.id) != false && Self.workEvidence(row) {
            do {
                guard !Task.isCancelled, await ChatTurnSteering.shared.isTurnOpen(sessionId: session, turnID: running) else { return }
                let members = [row]
                let state = try classifyReturns(members, on: session)
                guard state.obsolete.isEmpty, state.missing.isEmpty, state.read.isEmpty else { continue }
                let batch = try await reserve(members, on: session)
                guard try await claim(batch) else { continue }
                let waiter = ScopedWaiter()
                if try await attemptReturn(batch, joining: (running, waiter)) == nil {
                    returning[session]?.offers?.append(waiter)
                }
            } catch {
                nativeLog("MindStream: %@ stays on its return route: %@", row.id, error.localizedDescription)
            }
        }
    }

    private func reserve(_ members: [Experience], on session: String) async throws -> Attention.Batch {
        let opening = try await ReturnedWords.opening(on: session, members: members, root: dataRoot)
        let batch = Attention.Batch(route: session, deliveryID: "return:" + UUID().uuidString,
            members: members.map(\.id), digest: try Self.returnDigest(members), context: try JSONEncoder().encode(opening))
        return try await Attention.accept(batch, dataRoot: dataRoot)
    }

    private func returnHeld(_ session: String, _ incoming: [Experience]) async {
        if returning[session] != nil {
            returning[session]?.again = true
            await offerWork(incoming, on: session)
            return
        }
        returning[session] = ReturnPass()
        defer { returning[session] = nil }
        let isWork = WorkConversation.handle(session) != nil
        if isWork { guard await takeSeat() else { return } }
        defer { if isWork { leaveSeat() } }
        var attempted: Set<String> = [], lost: Set<String> = [], waiting: Set<String> = []
        repeat {
            returning[session]?.again = false
            attempted.subtract(waiting)
            waiting.removeAll()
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
                        let freshReturns = try await currentReturns(candidates, on: session)
                        var current = await currentQueueMoments(freshReturns, on: session)
                        guard !Task.isCancelled else { return }
                        let older = current.filter(Self.receiptOnly).sorted { $0.at < $1.at }.dropLast(Self.receiptsCarried)
                        if !older.isEmpty {
                            try await Attention.accept(Array(older), by: .init(source: "conversation", id: session), dataRoot: dataRoot)
                            let noted = Set(older.map(\.id))
                            current.removeAll { noted.contains($0.id) }
                        }
                        let looks = try await lookMoments(current, on: session), fresh = Set(looks.map(\.id))
                        if !Self.isHour(current), let running = await ChatTurnSteering.shared.openTurnID(in: session) {
                            let own = current.filter { $0.happening?.cause == running && !Self.receiptOnly($0) && !fresh.contains($0.id) }
                            let work = current.filter(Self.workEvidence)
                            if !work.isEmpty {
                                let started = work.filter { $0.happening?.cause == running }
                                current = started.isEmpty ? work : started
                            } else if !own.isEmpty { current = own }
                            else if !looks.isEmpty { current = looks }
                        } else if !looks.isEmpty { current = looks }
                        guard let first = current.first(where: { !Self.receiptOnly($0) }) else { break }
                        current.removeAll { !Self.receiptOnly($0) && !Self.isHour([$0]) && $0.happening?.reply != first.happening?.reply }
                        batch = try await reserve(current, on: session)
                    }
                } catch {
                    nativeLog("MindStream: what is owed to %@ waits for its next offering: %@", session, error.localizedDescription)
                    attempted.formUnion(available.owed.map(\.id))
                    break
                }
                attempted.formUnion(batch.members)
                attempted.insert(batch.deliveryID)
                returning[session]?.offers = []
                if returning[session]?.again == true { await offerWork(on: session) }
                let ending = await returnBatch(batch)
                while let offer = returning[session]?.offers?.popLast() { await offer.park() }
                returning[session]?.offers = nil
                if ending == .superseded || ending == .lost && lost.isDisjoint(with: batch.members) {
                    attempted.subtract(batch.members)
                }
                if ending == .lost {
                    if !lost.isDisjoint(with: batch.members) { await leftNoRecord(session) }
                    lost.formUnion(batch.members)
                }
                if ending == .waiting { waiting.insert(batch.deliveryID) }
                read = await settle {
                    await self.readReturns(session)
                }
                guard ending != .stopped, !Task.isCancelled, !ChatCancelFlag.isRestarting else { return }
            }
        } while returning[session]?.again == true && !Task.isCancelled
    }

    private func lookMoments(_ happenings: [Experience], on session: String) async throws -> [Experience] {
        if Self.isHour(happenings) { return [] }
        guard let handle = WorkConversation.handle(session), happenings.contains(where: { $0.happening?.kind == .moment }),
              let item = try await DeskStore(dataRoot: dataRoot).liveState().items.first(where: { $0.handle == handle }), item.opensLook else { return [] }
        return happenings.filter { $0.happening.map { WorkRound.opensLook($0, of: item) } == true }
    }

    private func leftNoRecord(_ session: String) async {
        guard let handle = WorkConversation.handle(session) else { return }
        await settle {
            do {
                _ = try await MyQueue.handled(handle, moments: [], by: nil, admitted: nil,
                    round: DeskRound(.nothing, behind: "My last two rounds left no record of how they ended"), store: DeskStore(dataRoot: self.dataRoot))
            } catch {
                nativeLog("MindStream: %@ could not be told its rounds were lost: %@", handle, error.localizedDescription)
            }
        }
    }

    private static let receiptsCarried = 20

    static func receiptOnly(_ experience: Experience) -> Bool {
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

    func owedOnRoute(_ route: String) async throws -> [Experience] {
        try await Attention.owed(dataRoot: dataRoot).filter {
            route == Attention.stream ? [nil, Attention.stream].contains($0.happening?.route) : $0.happening?.route == route
        }
    }

    struct ReturnRead: Sendable {
        let owed: [Experience]
        let batches: [(batch: Attention.Batch, end: Attention.BatchEnd?)]
    }

    private func readReturns(_ session: String) async -> ReturnRead? {
        do {
            return ReturnRead(owed: try await owedOnRoute(session), batches: try await Attention.batches(on: session, dataRoot: dataRoot))
        } catch {
            nativeLog("MindStream: what is still owed to %@ could not be read: %@", session, error.localizedDescription)
            return nil
        }
    }

    func classifyReturns(_ happenings: [Experience], on route: String) throws -> (obsolete: [Experience], read: [Experience], missing: Set<String>) {
        let silent = happenings.filter { experience in
            guard let once = experience.happening?.once, once.hasPrefix(HeldSends.silenceOnce) else { return false }
            let id = String(once.dropFirst(HeldSends.silenceOnce.count))
            return !HeldSends(dataRoot: dataRoot).read(id).awaited
        }
        let returns = happenings.filter { $0.happening?.subject.hasPrefix("job:") == true }
        guard !returns.isEmpty else { return (silent, [], []) }
        let jobs = try AgentJobStore(dataRoot: dataRoot).jobs()
        var obsolete = silent, read: [Experience] = [], missing = Set<String>()
        for experience in returns {
            guard let happening = experience.happening else { continue }
            let id = happening.subject.dropFirst(4)
            guard let job = jobs.first(where: { $0.id == id }) else {
                missing.insert(experience.id)
                continue
            }
            guard happening.once == job.returnOnce else {
                obsolete.append(experience)
                continue
            }
            let received = job.receivedIn.map { WorkConversation.gave(job, in: $0) } == true
            let accepted = job.state.isTerminal && job.request == nil && Self.workEvidence(experience)
                && WorkConversation.gave(job, in: route) && job.judgments?.contains {
                    $0.choice == .accepted && $0.ending == happening.once && $0.session == route
                } == true
            if received || accepted { read.append(experience) }
        }
        return (obsolete, read, missing)
    }

    private func lateReturns(_ happenings: [Experience], on route: String) async throws -> [Experience] {
        guard let handle = WorkConversation.handle(route) else { return [] }
        let results = happenings.filter { experience in
            guard let happening = experience.happening, happening.kind == .returned, happening.ownWork != false else { return false }
            return ["job:", "command:", "conversation:", "desk:"].contains { happening.subject.hasPrefix($0) }
        }
        guard !results.isEmpty else { return [] }
        let store = DeskStore(dataRoot: dataRoot)
        let ended: String
        if let item = try await store.liveState().items.first(where: { $0.handle == handle }) {
            if item.status.isTerminal { ended = item.closedAt ?? item.updatedAt }
            else if item.step?.status == .stopped { ended = item.updatedAt }
            else if item.takesRounds, let round = item.round, round.outcome == .stopped { ended = round.at }
            else { return [] }
        } else if let archived = try await store.archivedRecord(handle) {
            ended = archived.closedAt
        } else { return [] }
        guard let end = DeskClock.parseISO(ended) else { return [] }
        let jobs = try AgentJobStore(dataRoot: dataRoot).jobs()
        return results.filter { experience in
            guard let happening = experience.happening else { return false }
            let asked = happening.subject.hasPrefix("job:")
                ? jobs.first { "job:" + $0.id == happening.subject }?.startedAt
                : happening.cause.flatMap { HeldSends(dataRoot: dataRoot).read($0).sent?.at }
            return asked.map { $0 <= end } ?? true
        }
    }

    func stands(_ happenings: [Experience], on route: String) async throws -> Bool {
        let state = try classifyReturns(happenings, on: route)
        guard state.obsolete.isEmpty, state.missing.isEmpty, try await lateReturns(happenings, on: route).isEmpty else { return false }
        return await currentQueueMoments(happenings, on: route, inBatch: true).count == happenings.count
    }

    func currentReturns(_ fresh: [Experience], on route: String) async throws -> [Experience] {
        let (obsolete, received, missing) = try classifyReturns(fresh, on: route)
        var happenings = fresh.filter { !missing.contains($0.id) }
        if !obsolete.isEmpty {
            await Attention.letGo(obsolete, reason: .expired, dataRoot: dataRoot)
            let gone = Set(obsolete.map(\.id))
            happenings.removeAll { gone.contains($0.id) }
        }
        let late = try await lateReturns(happenings, on: route)
        if !late.isEmpty, let handle = WorkConversation.handle(route) {
            try await Attention.accept(late, by: .init(source: "desk", id: handle), dataRoot: dataRoot)
            let kept = Set(late.map(\.id))
            happenings.removeAll { kept.contains($0.id) }
        }
        let unsettled = Set(happenings.map(\.id))
        let read = received.filter { unsettled.contains($0.id) }
        guard !read.isEmpty else { return happenings }
        try await Attention.accept(read, by: Self.readIn(route), dataRoot: dataRoot)
        let settled = Set(read.map(\.id))
        return happenings.filter { !settled.contains($0.id) }
    }

    static func readIn(_ route: String) -> Experience.Ref { .init(source: "conversation", id: route) }

    func inlineChecks(_ members: [Experience], excluding read: [Experience], on session: String) throws -> Bool {
        guard members.contains(where: { $0.happening?.door.hasPrefix("bot-run:") == true }) else { return false }
        let seen = Set(read.map(\.id))
        let remaining = members.filter { !seen.contains($0.id) }
        guard remaining.allSatisfy({ $0.happening?.door.hasPrefix("bot-run:") == true }) else { return false }
        let rows = try AgentConversationStore(dataRoot: dataRoot).records(reconcilingApprovals: false)
        return remaining.allSatisfy { member in
            guard let news = member.happening, news.kind == .returned, news.route == session else { return false }
            return rows.contains { row in
                row.scopeSessionID == session && row.agent == news.door && news.subject == "conversation:" + row.id
                    && news.once == "reply:" + row.operationID && row.shownInline == row.operationID + ":ready" && row.completedCheck != nil
            }
        }
    }

    struct WaitingForModel: Error {}

    struct ReturnEnding: Error {
        enum Kind: Sendable { case completed, stopped, superseded, lost, unfinished, waiting }
        let kind: Kind
        let evidence: Experience.Ref
        var turn: String?
        var admitted: String?
        var round: DeskRound?
        var readInTurn = false

        static let lostSource = "attention.lost"
        static let ledgerSource = "codex-completion-lifecycle"

        static func superseded(_ batch: Attention.Batch) -> Self {
            .init(kind: .superseded, evidence: .init(source: Attention.superseded, id: batch.deliveryID))
        }

        static func lost(_ batch: Attention.Batch) -> Self {
            .init(kind: .lost, evidence: .init(source: lostSource, id: batch.deliveryID))
        }
    }

    private func claim(_ batch: Attention.Batch) async throws -> Bool {
        try await Attention.claim(batch, reader: CausalTransitionEvidence.opaqueIdentity(batch.deliveryID), dataRoot: dataRoot)
    }

    private func returnBatch(_ batch: Attention.Batch) async -> ReturnEnding.Kind {
        let reader = CausalTransitionEvidence.opaqueIdentity(batch.deliveryID)
        do {
            guard try await claim(batch) else { return .completed }
        } catch {
            nativeLog("MindStream: return batch %@ could not be claimed: %@", batch.deliveryID, error.localizedDescription)
            guard error is ExperienceStore.LawError else { return .unfinished }
            return await finishReturn(batch, reader: nil, ending: .superseded(batch)) ? .superseded : .unfinished
        }
        let ending: ReturnEnding
        do {
            guard let result = try await attemptReturn(batch) else { return .completed }
            ending = result
        } catch is WaitingForModel { return .waiting }
        catch let reached as ReturnEnding {
            ending = reached
        } catch let misplaced as Misplaced {
            do {
                try await tell(Attention.members(of: batch, dataRoot: dataRoot), misplaced)
                ending = .init(kind: .completed, evidence: Self.readIn(Attention.stream))
            } catch { ending = await returnEnding(of: batch, after: error) }
        } catch { ending = await returnEnding(of: batch, after: error) }
        guard ending.kind != .unfinished, await finishReturn(batch, reader: reader, ending: ending) else { return .unfinished }
        return ending.kind
    }

    func recordedEnding(_ status: Attention.BatchEnd.Status, of batch: Attention.Batch) -> ReturnEnding {
        let ledger = Experience.Ref(source: ReturnEnding.ledgerSource, id: batch.deliveryID)
        if status == .completed { return .init(kind: .completed, evidence: ledger) }
        return stoppedByUser(batch) ? .init(kind: .stopped, evidence: ledger) : .lost(batch)
    }

    func stoppedByUser(_ batch: Attention.Batch) -> Bool {
        ChatCancelFlag.hasStopIntent(dataRoot: dataRoot, sessionId: batch.route, runId: CausalTransitionEvidence.opaqueIdentity(batch.deliveryID))
    }

    private func returnEnding(of batch: Attention.Batch, after error: any Error) async -> ReturnEnding {
        let ledger = Experience.Ref(source: ReturnEnding.ledgerSource, id: batch.deliveryID)
        if stoppedByUser(batch) { return .init(kind: .stopped, evidence: ledger) }
        nativeLog("MindStream: return batch %@ did not reach its answer: %@", batch.deliveryID, error.localizedDescription)
        let unfinished = ReturnEnding(kind: .unfinished, evidence: ledger)
        guard !closed, !Task.isCancelled, !ChatCancelFlag.isRestarting else { return unfinished }
        do {
            guard let status = try await lifecycle.attentionReturnState(batch) else { return unfinished }
            return recordedEnding(status, of: batch)
        } catch is ReplyCompletionLedger.LifecycleError {
            return .lost(batch)
        } catch { return unfinished }
    }

    private func finishReturn(_ batch: Attention.Batch, reader: String?, ending: ReturnEnding) async -> Bool {
        let lifecycle = lifecycle, cognition = cognition, root = dataRoot
        return await settle {
            do {
                var status = ending.kind == .completed ? Attention.BatchEnd.Status.completed : .stopped
                if ending.kind == .stopped {
                    do { status = try await lifecycle.stopReturn(batch) }
                    catch is ReplyCompletionLedger.LifecycleError { status = .stopped }
                }
                var revised = false
                if ending.kind == .completed || ending.kind == .stopped {
                    let members = try await Attention.members(of: batch, dataRoot: root)
                    let moments = members.compactMap(\.happening).filter { $0.kind == .moment && $0.subject.hasPrefix("queue:") }
                    if let handle = WorkConversation.handle(batch.route) ?? moments.first.map({ String($0.subject.dropFirst("queue:".count)) }) {
                        let ran = ending.turn != nil || ending.evidence.source == ReturnEnding.ledgerSource
                        let item = try await DeskStore(dataRoot: root).liveState().items.first { $0.handle == handle }
                        if !Self.independentlyRequested(members, in: item) {
                            var turn = ending.turn
                            var silent = false
                            if turn == nil, ran, !ending.readInTurn {
                                let run = CausalTransitionEvidence.opaqueIdentity(batch.deliveryID)
                                let answer = try await ExperienceStore.at(root).experience(Experience.answer(run: run))
                                turn = answer?.cause.first
                                silent = answer?.evidence.contains(where: { $0.source == "silence" && $0.id == turn }) == true
                            }
                            let round: DeskRound? = if let known = ending.round { known }
                                else if WorkConversation.handle(batch.route) != nil, ran, !ending.readInTurn, item?.isPursuit != true || turn != nil {
                                    await WorkRound.read(batch.route, turn: turn, as: WorkRound.kind(members.compactMap(\.happening), of: item),
                                                         stopped: ending.kind == .stopped, silent: silent, dataRoot: root)
                                } else { nil }
                            revised = try await MyQueue.handled(handle, moments: members, by: turn, admitted: ending.admitted,
                                                                round: round, store: DeskStore(dataRoot: root))
                            if status == .completed, item?.isPursuit == true, !ending.readInTurn, let turn {
                                try await cognition?.settleProjects(closedBy: turn, in: batch.route)
                            }
                        }
                    }
                    if status == .stopped { await Attention.letGo(members, reason: .cancelled, dataRoot: root) }
                }
                try await Attention.finish(batch, reader: reader, status: status, by: ending.evidence, dataRoot: root)
                if revised { await cognition?.startPursuitRefresh() }
                return true
            } catch {
                nativeLog("MindStream: return batch %@ stays open; its ending could not be saved: %@", batch.deliveryID, error.localizedDescription)
                return false
            }
        }
    }
}
