import Foundation
import NativeAgentShared
import MacNerves
import MindCore
import SenseCore
import NativeAgentCore
import DeskCore
import PersistenceCore
import ProviderRouting
// Blueprint: | `NativeCognitionRuntime+QueueMoments.swift` | Admit and schedule exact occurrences, and carry full assignments without reposting |

extension NativeCognitionRuntime {

    func considerMoments() async {
        defer { carriedSayTask = nil }
        await finishOwedCarriedSettlements()
        var taken: Date?
        while !isAdmissionClosed, !Task.isCancelled, let context = pursuitCarriedContext, context.now != taken {
            taken = context.now
            await moments(context)
            await finishOwedCarriedSettlements()
        }
    }

    private func moments(_ read: MyQueue.Context) async {
        guard !isAdmissionClosed, !pursuitRefreshInFlight, !pursuitRefreshQueued, let revision = pursuitReadRevision,
              revision == DeskStore.currentRevision else { return }
        let items = pursuitCandidates
        let root = dataRoot, at = now()
        let store = DeskStore(dataRoot: root)
        for entry in items.compactMap(MyQueue.entry) where !entry.step.statusIsUnreadable && MyQueue.isOver(entry, at: at) {
            guard !isAdmissionClosed, !Task.isCancelled else { return }
            do {
                try await MyQueue.finish(entry, dropped: entry.item.takesRounds, why: "Expired (until \(entry.step.until ?? ""))", store: store)
            } catch is MyQueue.Superseded {
            } catch is CancellationError {
                return
            } catch {
                queueFailed("expiry", entry.item.handle, "Its time ran out, but it could not be closed: " + error.localizedDescription)
            }
        }
        await openWork(items)
        let owed = await owedMoments()
        guard var pass = pursuitQueue, pursuitReadRevision == revision else { return }
        let saved = pass.times
        var context = read
        context.now = pass.date
        let index = pass.index
        let due = MyQueueReady.due(items: items, index: index, context: context, owed: owed).moments
        for moment in due {
            if MyQueueReady.accepted(moment, in: pass.times) { continue }
            let admission = MomentAdmission(moment: moment, revision: revision, index: index, owed: owed)
            guard currentMomentRead(admission) else { break }
            guard await admits(admission) else { continue }
            if moment.pursuitReturn == nil, !moment.isRevisit,
               HeardPromises.hold(moment.item, in: root, release: { [weak self] in await self?.startPursuitRefresh() }) { continue }
            let own = moment.item.isOwnWork && moment.pursuitReturn == nil && !MyQueueReady.isReminder(moment.item)
            if own {
                guard let owed, !owed.contains("queue:" + moment.item.handle) else { continue }
            }
            if own, MyQueueReady.carriesDirectly(moment.item) {
                do {
                    try await MyQueueReady.offer(moment.item, occurrence: moment.occurrence, dataRoot: root)
                    pass.took(moment)
                } catch { queueFailed("moment", moment.item.handle, error.localizedDescription) }
            } else if await take(admission, at: now()) { pass.took(moment) }
        }
        guard !isAdmissionClosed, !Task.isCancelled else { return }
        pass.settleMissedTimes()
        if pass.times != saved { await saveQueue(pass, from: saved, revision: revision) }
    }

    private func openWork(_ items: [DeskItem]) async {
        let running = ChatTurnSteering.openRuns()
        for entry in items.compactMap(MyQueue.entry) where entry.step.action == nil && entry.step.say == nil {
            guard !isAdmissionClosed, !Task.isCancelled else { return }
            guard let run = entry.step.run, !running.contains(run) else { continue }
            do {
                if !WorkConversation.isOpen(entry.item.handle, dataRoot: dataRoot) { try await WorkConversation.open(entry.item, dataRoot: dataRoot) }
                let laid = entry.item.handle + ":" + run
                if entry.item.takesRounds, !laidWork.contains(laid) {
                    try await NativeAgentEngine.forRoot(dataRoot).layWorkRow(entry.item)
                    laidWork.insert(laid)
                }
            } catch is CancellationError {
                return
            } catch {
                queueFailed("conversation", entry.item.handle, "Its conversation, or its row where it was asked, could not be made: " + error.localizedDescription)
            }
        }
    }

    struct MomentAdmission {
        let moment: MyQueueReady.Moment
        let revision: UInt64
        let index: MyQueueReady.Index
        let owed: Set<String>?
        var reminderContext: MyQueue.Context?
        var held: Experience?
        var hour: Experience?
    }

    private func currentMomentRead(_ admission: MomentAdmission) -> Bool {
        !isAdmissionClosed && !Task.isCancelled && (admission.reminderContext != nil || !pursuitRefreshInFlight && !pursuitRefreshQueued)
            && pursuitReadRevision == admission.revision && DeskStore.currentRevision == admission.revision
    }

    func admits(_ admission: MomentAdmission) async -> Bool {
        let item = admission.moment.item
        if admission.held != nil {
            guard !isAdmissionClosed, !Task.isCancelled, let entry = MyQueue.entry(item), !MyQueue.isOver(entry, at: now()),
                  await UnattendedWork.allowed(dataRoot: dataRoot) else { return false }
            if let hour = admission.hour {
                do { guard try await MindStream.hourStillOffered(hour, dataRoot: dataRoot) else { return false } }
                catch { queueFailed("hour", item.handle, error.localizedDescription); return false }
            }
            let level = OwnWork.current
            return level != .off && (level == .whenever || admission.hour != nil) && DeskStore.currentRevision == admission.revision
        }
        if item.isOwnWork, OwnWork.current != .whenever, admission.moment.pursuitReturn == nil,
           item.nextMove == .agent, !MyQueueReady.carriesDirectly(item) { return false }
        guard currentMomentRead(admission), var context = admission.reminderContext ?? pursuitCarriedContext else { return false }
        context.now = now()
        let due = MyQueueReady.due(items: [admission.moment.item], index: admission.index, context: context, owed: admission.owed)
            .moments.contains {
                $0.occurrence == admission.moment.occurrence && $0.pursuitReturn?.once == admission.moment.pursuitReturn?.once
            }
        if due, admission.moment.pursuitReturn == nil, !admission.moment.isRevisit, item.step?.following != nil {
            return await sourceTimeReady(item)
        }
        if !due { await startPursuitRefresh() }
        return due
    }

    private func owedMoments() async -> Set<String>? {
        do {
            let rows = try await Attention.owed(dataRoot: dataRoot)
            if ChatTurnSteering.liveSessions(dataRoot: dataRoot).isEmpty {
                let held = rows.filter { $0.happening.flatMap(MyQueueReady.heldOccurrence) != nil }
                if !held.isEmpty, OwnWork.current != .off, OwnWork.current == .whenever || MindStream.isHour(rows) { await open(held) }
            }
            return MyQueueReady.owedMoments(rows)
        } catch {
            queueFailed("clock", MyQueueReady.owner + ":owed",
                "Queue occurrences that depend on what is still owed are waiting for a read: " + error.localizedDescription)
            return nil
        }
    }

    func takeHeld(_ saved: Experience, hour: Experience?, item: DeskItem, index: MyQueueReady.Index, revision: UInt64) async {
        guard let event = saved.happening, let once = MyQueueReady.heldOccurrence(event),
              let occurrence = MyQueueCarried.occurrenceDate(once), MyQueueReady.once(item, occurrence) == once,
              MyQueueReady.carriesDirectly(item), let entry = MyQueue.entry(item) else {
            await Attention.letGo([saved] + [hour].compactMap { $0 }, reason: .abandoned, dataRoot: dataRoot)
            return
        }
        let moment = MyQueueReady.Moment(item: item, occurrence: occurrence, isRevisit: false)
        let admission = MomentAdmission(moment: moment, revision: revision, index: index, owed: nil, held: saved, hour: hour)
        guard await admits(admission) else { return }
        let root = dataRoot
        let delivery = MyQueue.spoken(entry).map { MyQueueReady.delivery(entry, words: $0, occurrence: once) } ?? once
        do {
            if try await MyQueueCarried.run(once: delivery, dataRoot: root)?.done != true {
                _ = await take(admission, at: now())
            }
        } catch { queueFailed("delivery", item.handle, error.localizedDescription); return }
        await settle {
            do {
                let review = try await ExperienceStore.at(root).experience(Happening.id(once: once))
                if review == nil {
                    guard try await MyQueueCarried.run(once: delivery, dataRoot: root)?.done == true else { return }
                }
                var spent = [saved]
                if let hour, review?.isOpen != true { spent.append(hour) }
                try await Attention.accept(spent, by: .init(source: "desk", id: item.handle), dataRoot: root)
            } catch { await self.queueFailed("settlement", item.handle, error.localizedDescription) }
        }
    }

    private func take(_ admission: MomentAdmission, at: Date) async -> Bool {
        let moment = admission.moment
        if let decision = moment.pursuitReturn {
            return await offerPursuitReturn(decision, admission: admission)
        }
        let once = MyQueueReady.once(moment.item, moment.occurrence)
        if let entry = MyQueue.entry(moment.item), entry.step.action != nil {
            return await runHabit(entry, once: once, at: at, admission: admission)
        } else if let entry = MyQueue.entry(moment.item), let words = MyQueue.spoken(entry) {
            return await deliverSay(entry, words: words, once: once, at: at, admission: admission)
        } else {
            return await post(moment.item, once: once, at: at, admission: admission)
        }
    }

    @discardableResult
    func post(_ item: DeskItem, once: String, at: Date, receipt: (reply: ToolResult, unknownEffects: Bool)? = nil,
              speechSpent: Bool = false, admission: MomentAdmission) async -> Bool {
        if receipt == nil { guard await admits(admission) else { return false } }
        let root = dataRoot, step = item.step
        let prior: Experience?
        do {
            prior = try await ExperienceStore.at(root).experience(Happening.id(once: once))
        } catch {
            queueFailed("moment", once, "Its occurrence record could not be read: " + error.localizedDescription)
            return false
        }
        if let prior, let posted = prior.happening, posted.kind == .moment, posted.once == once,
           posted.subject == "queue:" + item.handle, posted.door == posted.subject,
           receipt != nil || prior.owes[posted.destination]?.phase.isSettled == true {
            await releaseConsumed(item, once: once)
            return true
        }
        let line = MyQueueReady.line(item, at: at, dataRoot: root, speechSpent: speechSpent)
        var shows = line.rest
        do {
            if let (attempt, unknownEffects) = receipt {
                let asks = try PersistedToolReceipt.judgmentRequest(attempt.payload).map {
                    " It wants me for this: " + String(try ($0.stringValue ?? $0.serialize(pretty: false)).prefix(600))
                } ?? ""
                let header = "already_looked at \(MyQueue.shown(at)).\(asks) Review this habit attempt. Never repeat it to recover output."
                let text = try attempt.payload.serialize(pretty: false)
                if shows.count + header.count + text.count + 2 <= Happening.showsLimit {
                    shows += "\n" + header + "\n" + text
                } else {
                    let status = (attempt.status ?? attempt.outcome.rawValue).prefix(64)
                    let effects = attempt.effects?.rawValue ?? "unreported"
                    shows = "\(header) Receipt clipped. Status \(status), effects \(effects)."
                    if unknownEffects || attempt.status == "outcome_unknown" { shows += " Uncertain effects need reconciliation." }
                    if let fields = attempt.payload.objectValue, fields["dispatch_receipt_source"] == .string("detail"),
                       let id = fields["dispatch_receipt_id"]?.stringValue, UUID(uuidString: id) != nil {
                        shows += " Check retained evidence with trace.receipts {receipt_id:\"\(id)\",fields:[\"receipt\",\"result_recovery\",\"result\"]}."
                    } else {
                        shows += " No dispatch receipt is linked. Check the affected state."
                    }
                    shows += "\n" + line.rest + "\n"
                    shows += String(text.prefix(max(0, Happening.showsLimit - shows.count - 1))) + "…"
                }
            }
        } catch {
            queueFailed("moment", once, "Its moment could not be written: " + error.localizedDescription)
            return false
        }
        let accepted = Happening(.moment, subject: "queue:" + item.handle, door: "queue:" + item.handle, who: "self", words: line.head,
            once: once, route: WorkConversation.id(item.handle), peers: step?.peers, elevated: step?.elevated, shows: shows,
            cause: step?.turn, taskRange: line.taskRange, taskAccess: step?.fileAccessCeiling)
        if receipt == nil { guard await admits(admission) else { return false } }
        return await settle {
            do {
                try await Attention.postMoment(accepted, dataRoot: root)
            } catch {
                await self.queueFailed("moment", once, "Its moment did not reach attention: " + error.localizedDescription)
                return false
            }
            await self.releaseConsumed(item, once: once)
            return true
        }
    }

    private func releaseConsumed(_ item: DeskItem, once: String) async {
        do {
            try await MyQueue.consumeRelease(item, once: once, store: DeskStore(dataRoot: dataRoot))
        } catch {
            queueFailed("moment", once, "Its moment was posted, but the release it carried could not be marked handled: " + error.localizedDescription)
        }
    }

    static func carriedOnce(_ once: String) -> String {
        guard let range = once.range(of: ":after:") else { return once }
        return String(once[..<range.lowerBound])
    }
}
