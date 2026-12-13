import Foundation
import NativeAgentShared
import MacNerves
import MindCore
import SenseCore
import NativeAgentCore
import DeskCore
import PersistenceCore
import ProviderRouting
// Blueprint: | `NativeCognitionRuntime+QueueMoments.swift` | Admit, post and schedule queue occurrences |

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
        let root = dataRoot, at = now(), failures = queueFailures
        let store = DeskStore(dataRoot: root)
        for entry in items.compactMap(MyQueue.entry) where !entry.step.statusIsUnreadable && MyQueue.isOver(entry, at: at) {
            guard !isAdmissionClosed, !Task.isCancelled else { return }
            do {
                try await MyQueue.finish(entry, dropped: false, why: "its time ran out (until \(entry.step.until ?? ""))", store: store)
            } catch is MyQueue.Superseded {
            } catch is CancellationError {
                return
            } catch {
                owe("expiry", entry.item.handle, "Its time ran out, but it could not be closed: " + error.localizedDescription, underlying: error)
            }
        }
        let owed = await owedMoments()
        let free = await MyQueueReady.freeState(dataRoot: root, at: now())
        var context = read
        context.now = now()
        let due = MyQueueReady.due(items: items, context: context, freeState: free, owed: owed)
        for moment in due.moments {
            let admission = MomentAdmission(moment: moment, revision: revision)
            guard currentMomentRead(admission) else { return }
            if await admits(admission), !(await take(admission, at: now())) { queueUnlanded += 1 }
        }
        guard !pursuitRefreshInFlight, !pursuitRefreshQueued,
              pursuitReadRevision == revision, DeskStore.currentRevision == revision else { return }
        await keepTimes(items, at: at, freeAt: due.waitingForFree && free.deadline > context.now ? free.deadline : nil)
        if queueFailures == failures { mended(["expiry", "clock"]) }
    }

    struct MomentAdmission {
        let moment: MyQueueReady.Moment
        let revision: UInt64
    }

    private func currentMomentRead(_ admission: MomentAdmission) -> Bool {
        !isAdmissionClosed && !Task.isCancelled && !pursuitRefreshInFlight && !pursuitRefreshQueued
            && pursuitReadRevision == admission.revision && DeskStore.currentRevision == admission.revision
    }

    func admits(_ admission: MomentAdmission) async -> Bool {
        guard currentMomentRead(admission) else { return false }
        let owed = await owedMoments()
        let free = await MyQueueReady.freeState(dataRoot: dataRoot, at: now())
        guard currentMomentRead(admission), var context = pursuitCarriedContext else { return false }
        context.now = now()
        let due = MyQueueReady.due(items: pursuitCandidates, context: context, freeState: free, owed: owed).moments.contains {
            $0.item.handle == admission.moment.item.handle && $0.occurrence == admission.moment.occurrence
        }
        if !due { await startPursuitRefresh() }
        return due
    }

    private func owedMoments() async -> Set<String>? {
        do {
            return MyQueueReady.owedMoments(try await Attention.owed(dataRoot: dataRoot))
        } catch {
            owe("clock", MyQueueReady.owner + ":owed",
                "Queue occurrences that depend on what is still owed are waiting for a read: " + error.localizedDescription)
            return nil
        }
    }

    private func take(_ admission: MomentAdmission, at: Date) async -> Bool {
        let moment = admission.moment
        let once = MyQueueReady.once(moment.item, moment.occurrence)
        let landed: Bool
        if let entry = MyQueue.entry(moment.item), entry.step.action != nil {
            await runHabit(entry, once: once, at: at, admission: admission)
            return true
        } else if let entry = MyQueue.entry(moment.item), let words = MyQueue.spoken(entry) {
            landed = await deliverSay(entry, words: words, once: once, at: at, admission: admission)
        } else {
            landed = await post(moment.item, once: once, at: at, admission: admission)
        }
        if landed { return true }
        return !(await admits(admission))
    }

    @discardableResult
    func post(_ item: DeskItem, once: String, at: Date, receipt: JSONValue? = nil,
              speechSpent: Bool = false, admission: MomentAdmission) async -> Bool {
        if receipt == nil { guard await admits(admission) else { return false } }
        let root = dataRoot, step = item.step
        let line = MyQueueReady.line(item, at: at, dataRoot: root, speechSpent: speechSpent)
        let usersConversation = step?.session.map { SessionConversation.kind($0, dataRoot: root)?.isPersonConversation == true } ?? false
        let owed = step?.owedToPerson == true && usersConversation && !MyQueueReady.held(item, at: at)
        var shows = line.rest + (owed ? " What you answer here is sent to the user as the message itself." : "")
        var reply: String?
        do {
            if owed, let route = step?.replyRoute { reply = try route.serialize(pretty: false) }
            if let receipt {
                shows += "\nalready_looked at \(MyQueue.shown(at)) (your habit already ran; start from this receipt, do not blindly repeat the call): "
                let text = try receipt.serialize(pretty: false), cut = " … (cut here; make the call again for the rest)"
                let room = Happening.showsLimit - shows.count
                shows += text.count <= room ? text : String(text.prefix(max(0, room - cut.count))) + cut
            }
        } catch {
            owe("moment", once, "Its moment could not be written: " + error.localizedDescription)
            return false
        }
        var happening = Happening(.moment, subject: "queue:" + item.handle, door: "queue:" + item.handle, who: "self", words: line.head,
            once: once, route: owed ? step?.session : nil, reply: reply, peers: step?.peers, elevated: step?.elevated, shows: shows)
        do {
            let handed = try await ExperienceStore.at(root).experience(happening.id) != nil
            if receipt != nil, handed {
                if await releaseConsumed(item, once: once) { _ = await settleQueueRepair(operation: "moment", owner: once, id: once) }
                return true
            }
            if receipt == nil, !handed, let suggestion = await CarriedHabits.shared.suggestion(for: item, dataRoot: root, at: at) {
                happening.shows = String((shows + " " + suggestion).prefix(Happening.showsLimit))
            }
        } catch {
            owe("moment", once, "Its occurrence record could not be read: " + error.localizedDescription)
            return false
        }
        if receipt == nil { guard await admits(admission) else { return false } }
        let accepted = happening
        return await settle {
            do {
                try await Attention.postMoment(accepted, dataRoot: root)
            } catch {
                await self.owe("moment", once, "Its moment did not reach attention: " + error.localizedDescription)
                return false
            }
            if await self.releaseConsumed(item, once: once) {
                _ = await self.settleQueueRepair(operation: "moment", owner: once, id: once)
            }
            return true
        }
    }

    private func releaseConsumed(_ item: DeskItem, once: String) async -> Bool {
        do {
            try await MyQueue.consumeRelease(item, once: once, store: DeskStore(dataRoot: dataRoot))
            return true
        } catch {
            owe("moment", once, "Its moment was posted, but the release it carried could not be marked handled: " + error.localizedDescription,
                underlying: error)
            return false
        }
    }

    static func carriedOnce(_ once: String) -> String {
        guard let range = once.range(of: ":after:") else { return once }
        return String(once[..<range.lowerBound])
    }

    private func keepTimes(_ items: [DeskItem], at: Date, freeAt: Date?) async {
        let clock = OneClock.at(dataRoot)
        let zone = TimeZone.current
        var wanted: [String: OneClock.Time] = [:]
        var owedUnread = false
        for item in items {
            if let entry = MyQueue.causalEntry(item), !MyQueue.isOver(entry, at: at),
               let time = MyQueue.timeDeclaration(for: entry) {
                wanted[time.id] = time
            }
            if let next = MyQueueReady.next(item, after: at, zone: zone) { wanted[next.id] = next }
        }
        if let freeAt { wanted[MyQueueReady.freeTime] = OneClock.Time(id: MyQueueReady.freeTime, next: freeAt) }
        let owedTime = MyQueueReady.owner + ":owed"
        do {
            let parked = Set(items.filter { $0.step?.causalWait != nil }.map { "queue:" + $0.handle })
            _ = try SchedulerJobNormalizer.checkedEpoch(at.timeIntervalSince1970)
            let held = try await Set(Attention.openBatches(on: Attention.stream, dataRoot: dataRoot).flatMap(\.batch.members))
            let offers = try await Attention.owed(dataRoot: dataRoot).filter {
                guard let happening = $0.happening, !held.contains($0.id) else { return false }
                return happening.kind == .moment && happening.subject.hasPrefix("queue:")
                    && !MyQueue.isCausalMoment(happening) && !parked.contains(happening.subject)
            }.compactMap { row -> Date? in
                guard let born = NativeTimestampFormat.parseISO8601FractionalFirst(row.at) else {
                    owe("clock", row.id, "The owed moment's birth timestamp could not be read.")
                    owedUnread = true
                    return nil
                }
                var offset = [60.0, 120, 240, 480, 960].first { born + $0 > at } ?? 1920
                if born + offset <= at {
                    let periods = ((at.timeIntervalSince(born) - 1920) / 1800).rounded(.down)
                    offset = 1920 + (periods + 1) * 1800
                    if born + offset <= at { offset += 1800 }
                    else if born + (offset - 1800) > at { offset -= 1800 }
                }
                let next = born + offset
                guard (try? SchedulerJobNormalizer.checkedEpoch(born.timeIntervalSince1970)) != nil,
                      (try? SchedulerJobNormalizer.checkedEpoch(next.timeIntervalSince1970)) != nil else {
                    owe("clock", row.id, "The owed moment's birth or next offer is outside the supported calendar range.")
                    owedUnread = true
                    return nil
                }
                return next
            }
            if let next = offers.min() { wanted[owedTime] = OneClock.Time(id: owedTime, next: next) }
        } catch {
            owedUnread = true
            owe("clock", owedTime, "What is still owed, or which thought holds it, could not be read; its existing re-offer is kept: "
                + error.localizedDescription)
        }
        do {
            for time in try await clock.times(owner: MyQueueReady.owner) where wanted[time.id] == nil && !(owedUnread && time.id == owedTime) {
                do { try await clock.withdraw(time.id) }
                catch { owe("clock", time.id, "Its time could not be withdrawn from the clock: " + error.localizedDescription) }
            }
        } catch { owe("clock", MyQueueReady.owner, "MY QUEUE's times could not be read from the clock: " + error.localizedDescription) }
        for time in wanted.values {
            do { try await clock.declare(time) }
            catch { owe("clock", time.id, "Its time could not be kept on the clock, so it would not come: " + error.localizedDescription) }
        }
    }
}
