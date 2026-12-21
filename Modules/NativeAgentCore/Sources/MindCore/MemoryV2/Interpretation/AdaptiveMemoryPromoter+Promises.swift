import DeskCore
import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AdaptiveMemoryPromoter+Promises.swift` | `AdaptiveMemoryPromoter`: which turns are moments and of what share, turn-owned completed acts, promise matching, evidence-backed closure and the way of being the agent undertakes held in its self |

extension AdaptiveMemoryPromoter {
    static func completedActs(_ turn: CognitiveMomentTurn, dataRoot: URL) async throws -> [MemoryManagerAct] {
        guard let id = turn.turnId, !id.isEmpty else {
            throw ToolFailureError("The recorded turn has no id for its act evidence; repair its input.", effects: .none)
        }
        let read = try await TurnTracePersistLane(dataRootOverride: dataRoot).events(
            .init(subjects: [id], kinds: ["tool.dispatch"]))
        var acts: [MemoryManagerAct] = []
        var seen: Set<String> = []
        var unreadable = read.unreadable
        for event in read.events {
            guard let payload = event.payload.objectValue, payload["phase"] == .string("end"),
                  payload["status"] == .string("ok"), let receipt = payload["receipt"]?.objectValue,
                  receipt["resultClass"] == .string("succeeded"), receipt["preview"] == .bool(false) else { continue }
            guard let actID = receipt["id"]?.nonblankString, let action = receipt["action"]?.nonblankString,
                  var account = event.actAccount?.objectValue, account["id"] == .string(actID),
                  account["action"] == .string(action), account["outcome"] != nil else {
                unreadable += 1
                continue
            }
            guard seen.insert(actID).inserted else { continue }
            account["within"] = payload["parentId"]
            acts.append(MemoryManagerAct(id: actID, record: .object(account)))
        }
        if acts.isEmpty, unreadable > 0 {
            throw ToolFailureError("""
                \(unreadable) act account(s) of this turn could not be read, so whether it completed an act is unknown; \
                the settlement stays owed until they read.
                """, effects: .none)
        }
        if unreadable > 0 {
            TurnTraceBus.fire(TurnTraceEvent(turnId: id, kind: "memory.promise.evidence", sessionId: turn.sessionId,
                surface: turn.surface, payload: .object(["unreadable": .int(Int64(unreadable)),
                    "reason": .string("Unreadable act accounts cannot settle promises; readable siblings remain evidence.")]), turn: nil))
        }
        return MemoryManagerAct.joined(acts)
    }

    enum MomentShare: Sendable { case whole, settlement }

    func share(whole: Bool, settles: () async -> Bool) async -> MomentShare? {
        guard !whole else { return .whole }
        return await settles() ? .settlement : nil
    }

    func actedWhileOpen(_ turn: CognitiveMomentTurn, dataRoot: URL) async -> Bool? {
        do {
            if let id = turn.turnId { try await (TurnTraceContext.bus ?? .shared).flush(turnId: id) }
            guard !(try await Self.completedActs(turn, dataRoot: dataRoot)).isEmpty else { return false }
            return try await DeskStore(dataRoot: dataRoot).liveState().items.contains { MyQueue.entry($0) != nil }
        } catch {
            TurnTraceBus.fire(TurnTraceEvent(turnId: turn.turnId ?? turn.sessionId, kind: "memory.promise.evidence",
                sessionId: turn.sessionId, surface: turn.surface,
                payload: .object(["unavailable": .string(error.localizedDescription)]), turn: nil))
            return nil
        }
    }

    static func settlementWords(_ turn: CognitiveMomentTurn) -> String {
        personSpoke(turn) ? turn.asked : ""
    }

    static func personSpoke(_ turn: CognitiveMomentTurn) -> Bool {
        personSpoke(principal: turn.originPrincipal, standingAgent: turn.standingAgentName,
            envelope: TurnEnvelope.fromPersistedMetadata(turn.envelope), surface: turn.surface)
    }

    func replyDelivered(_ turn: CognitiveMomentTurn) async -> Bool {
        guard turn.repliedAt != nil, !turn.assistant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              turn.standingAgentName == nil, turn.originPrincipal == "person" || turn.originPrincipal == "self",
              let envelope = TurnEnvelope.fromPersistedMetadata(turn.envelope),
              AgentBridgeCompletionRoute.Kind(surface: envelope.replyRoute.surface) == .local,
              let kind = await conversationKind(turn.sessionId) else { return false }
        return kind == .direct || kind == .channel || Self.personSpoke(turn)
    }

    struct PromiseFailure: Error, Sendable {
        let cause: OwedCause?
        let words: String
    }

    private static let promiseFilingCancelled = PromiseFailure(
        cause: nil, words: "Promise filing was cancelled; the judgment is retained for the next drain.")

    func applyPromiseParts(_ interpretation: AfterTurnInterpretation, _ run: MemoryInterpretationRun) async {
        let parts = [AfterTurnPart.promises, .settled].filter {
            interpretation.accepted($0) && run.unsettled($0) && ($0 != .promises || !run.promiseMatchingHeld)
        }
        guard !parts.isEmpty else { return }
        let (door, id) = (run.momentDoor, run.momentID)
        guard let moment = await door.moment(id) else {
            run.applicationFailed = true
            return
        }
        var plans: [(work: PromiseWork, result: Result<PromiseFilingPlan?, PromiseFailure>)] = []
        for part in parts where !Task.isCancelled {
            let work = PromiseWork(part: part, momentID: id, dataRoot: door.dataRoot, heldTurn: run.turn, door: door, moment: moment)
            let result = await preparePromiseFiling(interpretation, turn: moment.input?.turn, work: work)
            plans.append((work, result))
        }
        for (work, prepared) in plans.reversed() where !Task.isCancelled {
            let landed = await landPromisePart(prepared, work: work)
            var held: Result<Void, PromiseFailure> = .success(())
            if work.part == .promises { held = await holdManners(interpretation.manners ?? [], work: work) }
            switch (landed, held) {
            case (.success, .success):
                RepairOwed.settle(work.dataRoot, operation: work.repairOperation,
                    evidence: .init(source: "cognition/cognition.sqlite", id: id))
                await acknowledge(work.part, run)
            case (.failure(let failure), _), (_, .failure(let failure)):
                if failure.cause != .judgment { run.applicationFailed = true }
            }
        }
    }

    private func holdManners(_ clauses: [String], work: PromiseWork) async -> Result<Void, PromiseFailure> {
        guard !clauses.isEmpty, let turn = work.moment.input?.turn, Self.personSpoke(turn),
              turn.userSpeakerAttested == true
                || TurnEnvelope.fromPersistedMetadata(turn.envelope)?.senderIsNotOwner == false else { return .success(()) }
        let said = clauses.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.contains("\n") && MemoryManagerPromise.quoted($0, in: turn.assistant) }
        guard !said.isEmpty else { return .success(()) }
        do {
            if let id = turn.turnId { try await (TurnTraceContext.bus ?? .shared).flush(turnId: id) }
            let acts = try await Self.completedActs(turn, dataRoot: work.dataRoot)
            guard !Self.wroteSelf(acts) else { return .success(()) }
            let mind = try await MemoryStore.selfStorage(dataRoot: work.dataRoot)
            guard try await !mind.selfArrived(origin: SelfInMind.undertakenPrefix + work.momentID) else { return .success(()) }
            let present = try await mind.selfInMind(persona: SelfInMind.canonical).filter { $0.document != "USER" }.map(\.text)
            let arriving = said.filter { clause in !present.contains { $0.contains(clause) } }
            guard !arriving.isEmpty else { return .success(()) }
            let change = try await mind.changeSelf(document: "GROWTH", by: .agent, origin: SelfInMind.undertakenPrefix + work.momentID,
                                                   reason: "manner_undertaken") { current in
                arriving.reduce(current) { (body: String?, clause: String) -> String? in
                    guard let body else { return clause + "\n" }
                    if body.contains(clause) { return body }
                    return body.hasSuffix("\n") ? body + "\n\(clause)\n" : body + "\n\n\(clause)\n"
                }
            }
            if change.changed {
                tracePromise("held_in_self", work: work, turn: turn, envelope: TurnEnvelope.fromPersistedMetadata(turn.envelope),
                    reason: "\(change.arrived.count) way(s) of being the agent undertook arrived in GROWTH")
            }
            return .success(())
        } catch {
            if Self.isCancellation(error) { return .failure(Self.promiseFilingCancelled) }
            return .failure(await promiseFailure("The way of being the agent undertook was not held: \(error.localizedDescription)",
                work: work, owner: "MemoryStorage", cause: .memory, wait: false))
        }
    }

    private static func wroteSelf(_ acts: [MemoryManagerAct]) -> Bool {
        var accounts = acts.map(\.record)
        while let account = accounts.popLast()?.objectValue {
            if let action = account["action"]?.stringValue?.lowercased(),
               ["persona.append", "persona.write", "persona.rest"].contains(ToolNameAliases.appAction(action) ?? action) { return true }
            accounts.append(contentsOf: account["steps"]?.arrayValue ?? [])
        }
        return false
    }

    private func landPromisePart(_ prepared: Result<PromiseFilingPlan?, PromiseFailure>, work: PromiseWork) async -> Result<Void, PromiseFailure> {
        switch prepared {
        case .failure(let failure): return .failure(failure)
        case .success(nil): return .success(())
        case .success(let plan?):
            switch await settlePromiseCaptures(plan, work: work) {
            case .failure(let failure): return .failure(failure)
            case .success(let (filings, failure)):
                return await filePromiseCaptures(filings, after: failure, plan: plan, work: work)
            }
        }
    }

    private final class PromiseWork {
        let part: AfterTurnPart
        let momentID: String
        let dataRoot: URL
        let heldTurn: Turn
        let door: LivedMomentDoor
        let moment: CognitiveLivedMoment
        var changedTarget = false
        var matchingBasis: OwedBasis?
        var deskBasis: OwedBasis?
        var repairOperation: String { (part == .promises ? "memory.promise:" : "memory.settlement:") + momentID }

        init(part: AfterTurnPart, momentID: String, dataRoot: URL, heldTurn: Turn, door: LivedMomentDoor, moment: CognitiveLivedMoment) {
            self.part = part
            self.momentID = momentID
            self.dataRoot = dataRoot
            self.heldTurn = heldTurn
            self.door = door
            self.moment = moment
        }
    }

    private struct PromiseFilingPlan {
        let turn: CognitiveMomentTurn
        let envelope: TurnEnvelope?
        let personWords: String
        let reply: String
        let sources: [String]
        let store: DeskStore
        let open: [DeskItem]
        let terminal: [DeskItem]
        let archived: [ArchiveRecord]
        let landed: Set<String>
        let identities: [String]
        let captures: [MemoryManagerPromiseCapture]
    }

    private func promiseFailure(_ words: String, work: PromiseWork, owner: String = "LivedMomentDoor", cause: OwedCause? = nil,
                                wait: Bool = true, direction: RepairDirection = .retry) async -> PromiseFailure {
        let (momentID, dataRoot, door, moment) = (work.momentID, work.dataRoot, work.door, work.moment)
        guard !Task.isCancelled else { return PromiseFailure(cause: nil, words: words) }
        if wait, work.part == .promises, let cause {
            let basis: OwedBasis?
            switch cause {
            case .provider: basis = work.matchingBasis
            case .desk: basis = work.deskBasis
            case .record: basis = await readBasis(moment, cause: .record, door: door)
            default: basis = nil
            }
            await waitForChange(momentID, since: basis, cause: cause, words: words)
        }
        RepairOwed.owe(dataRoot, id: work.repairOperation.replacingOccurrences(of: "memory.", with: "memory-", options: .anchored), kind: .act,
            operation: work.repairOperation, owner: owner,
            words: "\(direction.words(for: momentID)) The \(work.part.rawValue) part for moment \(momentID) remains owed: \(words)",
            status: "owed")
        return PromiseFailure(cause: cause, words: words)
    }

    private func tracePromise(_ status: String, work: PromiseWork, turn: CognitiveMomentTurn, envelope: TurnEnvelope?,
                              id: String? = nil, reason: String? = nil, basis: String? = nil) {
        let (momentID, heldTurn) = (work.momentID, work.heldTurn)
        var payload: [String: JSONValue] = ["moment": .string(momentID), "status": .string(status)]
        if status == "matching" {
            payload["basis"] = .object([
                "route": (work.matchingBasis?.route).map(JSONValue.string) ?? .null,
                "answered": (work.matchingBasis?.answered).map(JSONValue.string) ?? .null,
            ])
        }
        if let id { payload["id"] = .string(id) }
        if let reason { payload["reason"] = .string(reason) }
        if let basis { payload["basis"] = .string(basis) }
        TurnTraceBus.fire(TurnTraceEvent(turnId: turn.turnId ?? momentID, kind: "memory.promise",
            sessionId: turn.sessionId, surface: turn.surface,
            destinationId: envelope?.replyRoute.destinationId, threadId: envelope?.replyRoute.threadId,
            payload: .object(payload), turn: heldTurn))
    }

    private func preparePromiseFiling(_ interpretation: AfterTurnInterpretation, turn: CognitiveMomentTurn?, work: PromiseWork) async
        -> Result<PromiseFilingPlan?, PromiseFailure> {
        let (momentID, dataRoot, heldTurn, door, moment) = (work.momentID, work.dataRoot, work.heldTurn, work.door, work.moment)
        let matching = work.part == .promises
        let promises = matching ? interpretation.promises ?? [] : []
        let settlements = matching ? [] : interpretation.settled ?? []
        guard !promises.isEmpty || !settlements.isEmpty else { return .success(nil) }
        var saved: RecoveryCheckpoint
        do {
            saved = matching ? try checkpoint(moment) : RecoveryCheckpoint()
        } catch {
            oweRecoveryRepair(momentID, cause: error.localizedDescription, door: door)
            return .failure(PromiseFailure(cause: nil, words: error.localizedDescription))
        }
        guard let turn else {
            return .failure(await promiseFailure("No recorded turn supplies their authority.", work: work, cause: .record, direction: .journal))
        }
        guard (saved.captures == nil) == (saved.identities == nil) else {
            return .failure(await promiseFailure("The retained matching judgment and its candidate identities are incomplete.",
                work: work, wait: false, direction: .journal))
        }
        let envelope = TurnEnvelope.fromPersistedMetadata(turn.envelope)
        let personWords = interpretation.quoteText(Self.settlementWords(turn))
        let reply = interpretation.quoteText(turn.assistant)
        do {
            for promise in promises { try promise.validate(reply: reply) }
        } catch {
            return .failure(await promiseFailure(error.localizedDescription, work: work, owner: "MemoryManagerPromise", cause: .record,
                direction: .journal))
        }
        guard let sources = turn.carriedSources else {
            return .failure(await promiseFailure("No recorded carriedSources provenance supplies their authority.",
                work: work, cause: .record, direction: .journal))
        }
        let store = DeskStore(dataRoot: dataRoot)
        let open: [DeskItem]
        let terminal: [DeskItem]
        let archived: [ArchiveRecord]
        let landed: Set<String>
        if saved.captures == nil, !promises.isEmpty { work.deskBasis = await readBasis(moment, cause: .desk, door: door) }
        do {
            let state = try await store.liveState()
            archived = try await store.archivedRecords()
            open = state.items.filter(MyQueue.carries)
            terminal = state.items.filter { $0.status.isTerminal }
            let refs = state.items.flatMap(\.refs) + archived.flatMap(\.refs)
            landed = Set(refs.flatMap { ref -> [String] in
                if case .step(let step) = ref.kind { return step.promiseCaptures }; return []
            })
        } catch {
            if Self.isCancellation(error) {
                return .failure(PromiseFailure(cause: nil, words: "The Desk read was cancelled; the work remains due."))
            }
            tracePromise("failed", work: work, turn: turn, envelope: envelope, reason: error.localizedDescription)
            return .failure(await promiseFailure(error.localizedDescription, work: work, owner: "MyQueue", cause: .desk,
                                wait: saved.captures == nil && !promises.isEmpty))
        }
        let candidateIDs = promises.indices.map { MyQueue.promiseCaptureID(moment: momentID, candidate: $0) }
        if let retry = saved.retryPromiseIDs, retry.isEmpty || !retry.isSubset(of: candidateIDs) {
            return .failure(await promiseFailure("The retained promise retry names no valid set of candidates.", work: work, wait: false))
        }
        let endings = interpretation.settled ?? []
        let settledIDs = Set(endings.map(\.id))
        let delivered = Set(endings.compactMap { settlement -> String? in
            if case .reply(let words) = settlement.evidence { return words }
            return nil
        })
        let pending = promises.indices.filter {
            let id = candidateIDs[$0]
            return !landed.contains(id) && saved.retryPromiseIDs?.contains(id) != false
                && (promises[$0].prove == true || !delivered.contains(promises[$0].source))
        }
        guard saved.captures != nil || !pending.isEmpty || !settlements.isEmpty else {
            tracePromise("already_captured", work: work, turn: turn, envelope: envelope)
            return .success(nil)
        }
        func plan(_ identities: [String], _ captures: [MemoryManagerPromiseCapture]) -> PromiseFilingPlan {
            PromiseFilingPlan(turn: turn, envelope: envelope, personWords: personWords, reply: reply,
                sources: sources, store: store, open: open,
                terminal: terminal, archived: archived, landed: landed, identities: identities, captures: captures)
        }
        let identities: [String]
        let captures: [MemoryManagerPromiseCapture]
        if !matching {
            captures = settlements.map { .settled($0) }
            identities = []
        } else if let kept = saved.captures, let ids = saved.identities {
            captures = kept.compactMap { capture in
                if case .settled = capture { return nil }
                guard case .keep(let promise, let target?, let candidates) = capture else { return capture }
                if settledIDs.contains(target) || terminal.contains(where: { $0.handle == target })
                    || archived.contains(where: { $0.handle == target }) { return .ignore }
                if case .existing(_, let revision)? = promise.binding,
                   !open.contains(where: { $0.handle == target && $0.updatedAt == revision }),
                   candidates.contains(where: { ids.indices.contains($0) && !landed.contains(ids[$0]) }) {
                    work.changedTarget = true
                    return .rejected(target: target, candidates: candidates, reason: "The reviewed Desk revision changed before filing.")
                }
                return capture
            }
            identities = ids
        } else {
            var filedTargets = Set(open.compactMap { item in
                item.step?.promiseCaptures.contains(where: candidateIDs.contains) == true ? item.handle : nil
            })
            var direct: [MemoryManagerPromiseCapture] = []
            var unresolved: [Int] = []
            let population = MemoryManagerPromise.population(open)
            for index in pending {
                let promise = promises[index]
                switch promise.binding {
                case .existing(let id, let revision)?:
                    if settledIDs.contains(id) || terminal.contains(where: { $0.handle == id }) || archived.contains(where: { $0.handle == id }) {
                        direct.append(.ignore)
                    } else if open.contains(where: { $0.handle == id && $0.updatedAt == revision }) {
                        direct.append(.keep(promise, target: id, candidates: [index]))
                        filedTargets.insert(id)
                    } else {
                        unresolved.append(index)
                    }
                case .new(let seen)? where seen == population:
                    direct.append(.keep(promise, target: nil, candidates: [index]))
                default:
                    unresolved.append(index)
                }
            }
            if unresolved.isEmpty {
                identities = candidateIDs
                captures = direct
            } else {
                if !direct.isEmpty || !filedTargets.isEmpty {
                    let result = await landPromisePart(.success(plan(candidateIDs, direct)), work: work)
                    if case .failure(let failure) = result { return .failure(failure) }
                }
                identities = unresolved.map { candidateIDs[$0] }
                let matched: [MemoryManagerPromiseCapture]
                guard let memoryManager else { return .failure(await promiseFailure("The promise judgment is unavailable.", work: work)) }
                let admitted: Result<(admission: ModelAdmission, key: String), any Error>
                do { admitted = .success(try await judgmentRoute()) } catch { admitted = .failure(error) }
                work.matchingBasis = await readBasis(moment, cause: .provider, door: door, route: try? admitted.get().key)
                let answeredRoute: String
                do {
                    let route = try admitted.get()
                    tracePromise("matching", work: work, turn: turn, envelope: envelope)
                    let closed = Self.closedByMoment(endings, turn: turn, moment: momentID, terminal: terminal, archived: archived)
                    let proposed = try await memoryManager.capturePromises(unresolved.map { promises[$0] },
                        open: open, closed: closed, complaint: saved.matchingRejection, admitted: route.admission,
                        call: LLMCall(turn: heldTurn, surface: turn.surface, purpose: "memory_promise"))
                    answeredRoute = route.key
                    matched = proposed.map { capture in
                        let target: String?
                        switch capture {
                        case .keep(_, let id, _), .rejected(let id, _, _): target = id
                        case .ignore, .settled: return capture
                        }
                        if let target, settledIDs.contains(target) {
                            tracePromise("settled_by_interpretation", work: work, turn: turn, envelope: envelope, id: target)
                            return .ignore
                        }
                        if let target, filedTargets.contains(target), case .keep(_, _, let candidates) = capture {
                            return .rejected(target: target, candidates: candidates, reason: "The target already holds a capture from this moment.")
                        }
                        return capture
                    }
                } catch {
                    if let rejected = error as? AfterTurnMemoryFailure, rejected.reason.isJudgmentRejection {
                        let detail = rejected.validationDetail ?? rejected.recovery
                        saved.matchingRejection = String(TurnSecretRedactor.redactText(detail).prefix(480))
                        saved.wait = nil
                        let checkpoint = saved
                        do {
                            try await settle { try await self.keepCheckpoint(momentID, checkpoint, door: door) }
                        } catch {
                            return .failure(await promiseFailure(error.localizedDescription, work: work, wait: false))
                        }
                        tracePromise("owed", work: work, turn: turn, envelope: envelope, reason: saved.matchingRejection)
                        return .failure(await promiseFailure(detail, work: work, owner: "MemoryManagerPromise", cause: .judgment, wait: false))
                    }
                    if Self.isCancellation(error) { return .failure(Self.promiseFilingCancelled) }
                    tracePromise("failed", work: work, turn: turn, envelope: envelope, reason: error.localizedDescription)
                    return .failure(await promiseFailure(error.localizedDescription, work: work, owner: "MemoryManagerPromise", cause: .provider))
                }
                if !matched.contains(where: { capture in
                    if case .rejected = capture { return true }
                    return false
                }) {
                    await answered(momentID, route: answeredRoute, door: door)
                }
                captures = matched
            }
            saved.captures = captures
            saved.identities = identities
            saved.wait = nil
            saved.matchingRejection = nil
        }
        if matching {
            let produced = saved
            do {
                try await settle { try await self.keepCheckpoint(momentID, produced, door: door) }
            } catch {
                if Self.isCancellation(error) { return .failure(PromiseFailure(cause: nil, words: error.localizedDescription)) }
                return .failure(await promiseFailure(error.localizedDescription, work: work, wait: false))
            }
        }
        guard !Task.isCancelled else {
            return .failure(Self.promiseFilingCancelled)
        }
        return .success(plan(identities, captures))
    }

    private static func closedByMoment(_ endings: [MemoryManagerSettlement], turn: CognitiveMomentTurn, moment: String,
                                       terminal: [DeskItem], archived: [ArchiveRecord]) -> [JSONValue] {
        endings.compactMap { ending in
            let dropped = ending.outcome == .letGo
            let why = ending.deskReason(moment: moment, turn: turn.turnId)
            if let row = terminal.first(where: { $0.handle == ending.id && $0.status == (dropped ? .canceled : .done) && $0.summary == why }) {
                return .object(["id": .string(row.handle), "words": .string(TurnSecretRedactor.redactText(row.step?.words.trimmedNonEmpty ?? row.title))])
            }
            if let row = archived.first(where: { $0.handle == ending.id && $0.finalStatus == (dropped ? .canceled : .done) && $0.summary == why }) {
                let words = row.refs.reversed().lazy.compactMap { ref -> String? in
                    if case .step(let step) = ref.kind { return step.words.trimmedNonEmpty }
                    return nil
                }.first ?? row.title
                return .object(["id": .string(row.handle), "words": .string(TurnSecretRedactor.redactText(words))])
            }
            return nil
        }
    }

    private func settlePromiseCaptures(_ plan: PromiseFilingPlan, work: PromiseWork) async
        -> Result<([MyQueue.PromiseFiling], PromiseFailure?), PromiseFailure> {
        let (momentID, dataRoot) = (work.momentID, work.dataRoot)
        let (turn, envelope, personWords, sources, store) = (plan.turn, plan.envelope, plan.personWords, plan.sources, plan.store)
        let (open, terminal, archived, landed, identities, captures) = (plan.open, plan.terminal, plan.archived, plan.landed, plan.identities, plan.captures)
        var filings: [MyQueue.PromiseFiling] = []
        var failure: PromiseFailure?
        var actEvidence: Result<[MemoryManagerAct], Error>?
        for capture in captures {
            guard !Task.isCancelled else { return .failure(Self.promiseFilingCancelled) }
            switch capture {
            case .ignore: tracePromise("ignored", work: work, turn: turn, envelope: envelope)
            case .rejected: break
            case .settled(let settlement):
                let id = settlement.id, updatedAt = settlement.updatedAt
                switch settlement.evidence {
                case .personWords(let source):
                    guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                          personWords.contains(source) else {
                        return .failure(await promiseFailure("A retained settlement has no exact quote from this turn's person_words.",
                            work: work, cause: .record, direction: .journal))
                    }
                case .act: break
                case .reply(let source):
                    guard settlement.outcome == .done,
                          MemoryManagerPromise.quoted(source, in: plan.reply) else {
                        return .failure(await promiseFailure("A retained settlement has no exact quote from this turn's reply.",
                            work: work, cause: .record, direction: .journal))
                    }
                }
                let dropped = settlement.outcome == .letGo
                let status: DeskStatus = dropped ? .canceled : .done
                let finalStatus: ArchiveFinalStatus = dropped ? .canceled : .done
                let why = settlement.deskReason(moment: momentID, turn: turn.turnId)
                do {
                    if let item = terminal.first(where: { $0.handle == id && $0.status == status && $0.summary == why }) {
                        try MyQueue.releaseFinishedRun(findingKey: item.findingKey, dropped: dropped, store: store)
                        tracePromise("already_settled", work: work, turn: turn, envelope: envelope, id: "desk." + item.alias, reason: why)
                    } else if let item = archived.first(where: { $0.handle == id && $0.finalStatus == finalStatus && $0.summary == why }) {
                        try MyQueue.releaseFinishedRun(findingKey: item.findingKey, dropped: dropped, store: store)
                        tracePromise("already_settled", work: work, turn: turn, envelope: envelope, id: id, reason: why)
                    } else {
                        if case .act(let actID, let source) = settlement.evidence {
                            do {
                                let reading: Result<[MemoryManagerAct], Error>
                                if let kept = actEvidence { reading = kept }
                                else {
                                    do { reading = .success(try await Self.completedActs(turn, dataRoot: dataRoot)) }
                                    catch { reading = .failure(error) }
                                    actEvidence = reading
                                }
                                let acts = try reading.get()
                                guard settlement.outcome == .done,
                                      MemoryManagerAct.quoted(source, by: actID, in: acts, reply: plan.reply) else {
                                    throw ToolFailureError("The retained completed act evidence is unavailable; work stays open.", effects: .none)
                                }
                            } catch {
                                if Self.isCancellation(error) { return .failure(Self.promiseFilingCancelled) }
                                failure = PromiseFailure(cause: .record, words: error.localizedDescription)
                                tracePromise("failed", work: work, turn: turn, envelope: envelope, id: id, reason: error.localizedDescription)
                                _ = await promiseFailure(error.localizedDescription, work: work, owner: "TurnTrace", cause: .record, wait: false)
                                continue
                            }
                        }
                        guard let item = open.first(where: { $0.handle == id }), item.updatedAt == updatedAt,
                              let entry = MyQueue.entry(item) else { throw MyQueue.Superseded() }
                        try Task.checkCancellation()
                        let conflict = try await store.runHold(id)
                        try Task.checkCancellation()
                        if let conflict {
                            throw ToolFailureError(try conflict.refusal(entry.name).serialize(pretty: false), effects: .none)
                        }
                        try await MyQueue.finish(entry, dropped: dropped, why: why, store: store, sources: sources)
                        tracePromise("settled", work: work, turn: turn, envelope: envelope, id: entry.name, reason: why, basis: settlement.evidence.basis)
                    }
                } catch let error as MyQueue.Superseded {
                    tracePromise("void", work: work, turn: turn, envelope: envelope, id: id, reason: error.localizedDescription)
                    continue
                } catch {
                    if Self.isCancellation(error) { return .failure(Self.promiseFilingCancelled) }
                    failure = PromiseFailure(cause: .desk, words: error.localizedDescription)
                    tracePromise("failed", work: work, turn: turn, envelope: envelope, id: id, reason: error.localizedDescription)
                    _ = await promiseFailure(error.localizedDescription, work: work, owner: "MyQueue", cause: .desk, wait: false)
                }
            case .keep(let promise, let target, let candidates):
                let captureIDs = candidates.compactMap { identities.indices.contains($0) ? identities[$0] : nil }
                guard captureIDs.count == candidates.count else {
                    return .failure(await promiseFailure("The promise judgment named an unknown candidate.", work: work, wait: false, direction: .journal))
                }
                if captureIDs.allSatisfy(landed.contains) { continue }
                let item = open.first { $0.handle == target }
                let revision: String?
                if case .existing(let id, let checked)? = promise.binding {
                    guard id == target else {
                        return .failure(await promiseFailure("The saved promise target changed.", work: work, wait: false, direction: .journal))
                    }
                    revision = checked
                } else { revision = item?.updatedAt }
                let condition = promise.when == "keep" ? item.flatMap(MemoryManagerPromise.keptCondition) : promise.when
                guard let condition, let when = MyQueue.When(condition) else {
                    return .failure(await promiseFailure("The promise has no valid time: \(promise.when).", work: work, wait: false, direction: .journal))
                }
                let hers = promise.prove == true && turn.originPrincipal == "person"
                filings.append(.init(target: target, expectedUpdatedAt: revision,
                    step: DeskStep(words: promise.words, when: when.stored, card: when.card, source: promise.source, peers: sources,
                        elevated: turn.elevatedSources ?? [], session: turn.sessionId,
                        origin: hers ? "self" : turn.originPrincipal,
                        replyRoute: hers ? nil : turn.envelope, promiseCaptures: captureIDs, fileAccessCeiling: turn.fileAccessCeiling,
                        turn: turn.turnId, sourceSession: turn.sessionId)))
            }
        }
        return .success((filings, failure))
    }

    private func filePromiseCaptures(_ filings: [MyQueue.PromiseFiling], after priorFailure: PromiseFailure?,
                                    plan: PromiseFilingPlan, work: PromiseWork) async -> Result<Void, PromiseFailure> {
        guard !Task.isCancelled else { return .failure(Self.promiseFilingCancelled) }
        let (momentID, dataRoot) = (work.momentID, work.dataRoot)
        let (turn, envelope, store) = (plan.turn, plan.envelope, plan.store)
        var failure = priorFailure
        do {
            let results: [Result<MyQueue.PromiseLanding, Error>]
            if filings.isEmpty { results = [] }
            else { results = try await MyQueue.capture(filings, store: store) }
            for result in results {
                switch result {
                case .success(let landing): tracePromise(landing.change.rawValue, work: work, turn: turn, envelope: envelope, id: landing.id)
                case .failure(let error):
                    failure = PromiseFailure(cause: .desk, words: error.localizedDescription)
                    tracePromise("failed", work: work, turn: turn, envelope: envelope, reason: error.localizedDescription)
                    _ = await promiseFailure(error.localizedDescription, work: work, owner: "MyQueue", cause: .desk, wait: false)
                }
            }
            let captures = Set(plan.identities)
            let hasCardCaptures = filings.prefix(results.count).contains { $0.step.card != nil } || plan.open.contains {
                guard let step = $0.step, step.card != nil else { return false }
                return !captures.isDisjoint(with: step.promiseCaptures)
            }
            if hasCardCaptures {
                guard let reconcilePromiseCard else {
                    throw ToolFailureError("The promise's card settlement owner is unavailable.", effects: .unknown)
                }
                let gaps = try await settle {
                    let entries = MyQueue.entries(try await store.liveState())
                    var gaps: [(id: String, words: String)] = []
                    for entry in entries where entry.step.card != nil && !captures.isDisjoint(with: entry.step.promiseCaptures) {
                        do { try await reconcilePromiseCard(entry, store) }
                        catch { gaps.append((entry.name, error.localizedDescription)) }
                    }
                    return gaps
                }
                for gap in gaps {
                    failure = PromiseFailure(cause: .desk, words: gap.words)
                    tracePromise("failed", work: work, turn: turn, envelope: envelope, id: gap.id, reason: gap.words)
                    _ = await promiseFailure(gap.words, work: work, owner: "MyQueue", cause: .desk, wait: false)
                }
            }
            guard !Task.isCancelled, results.count == filings.count else { return .failure(Self.promiseFilingCancelled) }
        } catch {
            if Self.isCancellation(error) {
                return .failure(Self.promiseFilingCancelled)
            }
            tracePromise("failed", work: work, turn: turn, envelope: envelope, reason: error.localizedDescription)
            return .failure(await promiseFailure(error.localizedDescription, work: work, owner: "MyQueue", cause: .desk, wait: false))
        }
        if let failure { return .failure(failure) }
        var retryIDs: Set<String> = []
        var rejections: [String] = []
        for capture in plan.captures {
            guard case .rejected(_, let candidates, let reason) = capture else { continue }
            guard !candidates.isEmpty, candidates.allSatisfy(plan.identities.indices.contains) else {
                return .failure(await promiseFailure("A rejected group has no valid candidate identities.", work: work, wait: false))
            }
            retryIDs.formUnion(candidates.map { plan.identities[$0] })
            rejections.append(reason)
            tracePromise("failed", work: work, turn: turn, envelope: envelope, reason: reason)
        }
        if !rejections.isEmpty {
            let words = rejections.joined(separator: " ")
            let failure = await promiseFailure(words, work: work, owner: "MemoryManagerPromise",
                cause: work.changedTarget ? .desk : .provider, wait: false)
            let door = work.door
            if work.changedTarget {
                let retry = RecoveryCheckpoint(retryPromiseIDs: retryIDs)
                do { try await settle { try await self.keepCheckpoint(momentID, retry, door: door) } }
                catch { oweRecoveryRepair(momentID, cause: error.localizedDescription, door: door) }
                return .failure(failure)
            }
            let basis: OwedBasis?
            if let matchingBasis = work.matchingBasis { basis = matchingBasis }
            else { basis = await readBasis(work.moment, cause: .provider, door: door) }
            guard let basis else { return .failure(failure) }
            let retry = RecoveryCheckpoint(wait: OwedDependence(cause: .provider, words: words, basis: basis), retryPromiseIDs: retryIDs)
            do {
                try await settle { try await self.keepCheckpoint(momentID, retry, door: door) }
            } catch { oweRecoveryRepair(momentID, cause: error.localizedDescription, door: door) }
            return .failure(failure)
        }
        return .success(())
    }

}
