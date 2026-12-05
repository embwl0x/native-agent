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

    /// MY QUEUE's moments from the Desk as last read. One pass at a time; a read published while a pass runs is taken by the same pass before it ends.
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
              revision == SwiftNativeDeskStore.currentRevision else { return }
        let items = pursuitCandidates
        let root = dataRoot, at = now(), failures = queueFailures
        var context = read
        context.now = at
        let store = SwiftNativeDeskStore(dataRoot: root)
        for entry in items.compactMap(MyQueue.entry) where MyQueue.isOver(entry, at: at) {
            guard !isAdmissionClosed, !Task.isCancelled else { return }
            do {
                try await MyQueue.finish(entry, dropped: false, why: "its time ran out (until \(entry.step.until ?? ""))", store: store)
            } catch is MyQueue.Superseded {
            } catch is CancellationError {
                return
            } catch {
                owe("expiry", entry.item.handle, "Its time ran out, but it could not be closed: " + error.localizedDescription)
            }
        }
        let freeAt = await ChatTurnSteering.shared.turnActivityOrSeed(for: root, at: at).addingTimeInterval(MyQueue.freeAfter)
        let free = at >= freeAt && ChatTurnSteering.liveSessions(dataRoot: root).isEmpty
        let due = MyQueueReady.due(items: items, context: context, free: free)
        for moment in due.moments {
            let admission = MomentAdmission(moment: moment, revision: revision)
            // An earlier moment may have suspended while the Desk changed. The fresh read takes the remainder.
            guard currentMomentRead(admission) else { return }
            if await admits(admission) { await take(admission, at: now()) }
        }
        guard !pursuitRefreshInFlight, !pursuitRefreshQueued,
              pursuitReadRevision == revision, SwiftNativeDeskStore.currentRevision == revision else { return }
        // Select deadlines from the readiness boundary. OneClock fires a deadline that crossed during this pass
        // on declaration, requesting a fresh Desk read. After freeAt, a live turn's closing is the next free edge.
        await keepTimes(items, at: at, freeAt: due.waitingForFree && freeAt > at ? freeAt : nil)
        if queueFailures == failures { mended(["expiry", "clock"]) }
    }

    struct MomentAdmission {
        let moment: MyQueueReady.Moment
        let revision: UInt64
    }

    private func currentMomentRead(_ admission: MomentAdmission) -> Bool {
        !isAdmissionClosed && !Task.isCancelled && !pursuitRefreshInFlight && !pursuitRefreshQueued
            && pursuitReadRevision == admission.revision && SwiftNativeDeskStore.currentRevision == admission.revision
    }

    /// Reuse the readiness owner at the current time, including until, grace, blockers and presence; never authorize from a frozen due batch.
    func admits(_ admission: MomentAdmission) async -> Bool {
        guard currentMomentRead(admission) else { return false }
        let freeAt = await ChatTurnSteering.shared.turnActivityOrSeed(for: dataRoot, at: now()).addingTimeInterval(MyQueue.freeAfter)
        guard currentMomentRead(admission), var context = pursuitCarriedContext else { return false }
        context.now = now()
        let free = context.now >= freeAt && ChatTurnSteering.liveSessions(dataRoot: dataRoot).isEmpty
        let due = MyQueueReady.due(items: pursuitCandidates, context: context, free: free).moments.contains {
            $0.item.handle == admission.moment.item.handle && $0.occurrence == admission.moment.occurrence
        }
        // Time alone may have crossed until/grace or a new free-time boundary; take a fresh pass to close or re-arm it.
        if !due { await startPursuitRefresh() }
        return due
    }

    private func take(_ admission: MomentAdmission, at: Date) async {
        let moment = admission.moment
        let once = MyQueueReady.once(moment.item, moment.occurrence)
        guard let entry = MyQueue.entry(moment.item) else { await post(moment.item, once: once, at: at, admission: admission); return }
        if entry.step.action != nil {
            await runHabit(entry, once: once, at: at, admission: admission)
        } else if let words = MyQueue.spoken(entry) {
            // Quiet hours hold user-facing notifications, never the agent's work; delivery routing owns the knock.
            await deliverSay(entry, words: words, once: once, at: at, admission: admission)
        } else {
            await post(moment.item, once: once, at: at, admission: admission)
        }
    }

    /// A moment owed to the agent: it opens a thought in the agent's mind stream, or, for a promise made to the user, in the conversation it was
    /// made in, replying by its recorded route. A habit's receipt rides beside the line: handing back a run settles it, without admitting new work.
    @discardableResult
    func post(_ item: DeskItem, once: String, at: Date, receipt: JSONValue? = nil, admission: MomentAdmission) async -> Bool {
        if receipt == nil { guard await admits(admission) else { return false } }
        let root = dataRoot, step = item.step
        let line = MyQueueReady.line(item, at: at, dataRoot: root)
        let owed = step?.owedToPerson == true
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
        if receipt == nil {
            do {
                if try await ExperienceStore.at(root).experience(happening.id) == nil,
                   let suggestion = await CarriedHabits.shared.suggestion(for: item, dataRoot: root, at: at) {
                    happening.shows = String((shows + " " + suggestion).prefix(Happening.showsLimit))
                }
            } catch {
                owe("moment", once, "Its occurrence record could not be read: " + error.localizedDescription)
                return false
            }
        }
        if receipt == nil { guard await admits(admission) else { return false } }
        // Finish this occurrence's handoff before the carried pass can replace its run with a later occurrence.
        let accepted = happening
        return await settle {
            do {
                try await Attention.postMoment(accepted, dataRoot: root)
            } catch {
                nativeLog("MY QUEUE moment %@ handoff unavailable: %@", once, error.localizedDescription)
                return false
            }
            _ = await self.settleQueueRepair(operation: "moment", owner: once, id: once)
            return true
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
        for item in items {
            if let entry = MyQueue.causalEntry(item), let wait = entry.step.causalWait,
               case .at(let date) = wait.trigger, !MyQueue.isOver(entry, at: at) {
                let id = MyQueueReady.causalTime(item.handle)
                wanted[id] = OneClock.Time(id: id, next: date,
                    payload: .object(["causalHandle": .string(item.handle), "since": .string(wait.since)]))
            }
            if let next = MyQueueReady.next(item, after: at, zone: zone) { wanted[next.id] = next }
        }
        if let freeAt { wanted[MyQueueReady.freeTime] = OneClock.Time(id: MyQueueReady.freeTime, next: freeAt) }
        let owedTime = MyQueueReady.owner + ":owed"
        do {
            let parked = Set(items.filter { $0.step?.causalWait != nil }.map { "queue:" + $0.handle })
            _ = try SchedulerJobNormalizer.checkedEpoch(at.timeIntervalSince1970)
            let offers = try await Attention.owed(dataRoot: dataRoot).filter {
                guard let happening = $0.happening else { return false }
                return happening.kind == .moment && happening.subject.hasPrefix("queue:")
                    && !MyQueue.isCausalMoment(happening) && !parked.contains(happening.subject)
            }.compactMap { row -> Date? in
                guard let born = NativeTimestampFormat.parseISO8601FractionalFirst(row.at) else {
                    owe("clock", row.id, "The owed moment's birth timestamp could not be read.")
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
                    return nil
                }
                return next
            }
            if let next = offers.min() { wanted[owedTime] = OneClock.Time(id: owedTime, next: next) }
        } catch { owe("clock", owedTime, "What is still owed could not be read, so it is not offered again on the clock: " + error.localizedDescription) }
        do {
            for time in try await clock.times(owner: MyQueueReady.owner) where wanted[time.id] == nil {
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
