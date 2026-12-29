import Foundation
import NativeAgentCore
import NativeAgentShared
import DeskCore
import SenseCore
import PersistenceCore
// Blueprint: | `NativeCognitionRuntime+QueueTimes.swift` | Project one Desk revision onto the clock and match timed causes, moments and carried receipts to the declaration that owes them |

extension NativeCognitionRuntime {
    struct QueuePass {
        let index: MyQueueReady.Index
        let date: Date
        var times: [String: OneClock.Time]
        var evidence: [String: [(String, Date)]] = [:]
        var latest: [String: (due: Date, deferred: Date?)] = [:]

        mutating func took(_ moment: MyQueueReady.Moment) {
            guard moment.pursuitReturn == nil else { return }
            let id = MyQueueReady.time(moment.item.handle)
            guard let time = times[id], time.declarationStamp == MyQueueReady.stamp(moment.item) else { return }
            for instant in time.owed ?? [] {
                if instant == moment.occurrence { times[id]?.accept(instant); continue }
                guard instant < moment.occurrence else { continue }
                if let entry = MyQueue.entry(moment.item), MyQueue.when(entry) == .at(instant) { times[id]?.accept(instant) }
                if moment.item.deferUntil.flatMap(DeskSequencing.parseDeferStamp) == instant { times[id]?.accept(instant) }
            }
        }

        mutating func settleMissedTimes() {
            for (id, rhythm) in latest where times[id]?.accepted(rhythm.due) == true {
                for missed in times[id]?.owed ?? [] where missed < rhythm.due || missed == rhythm.deferred && missed <= date {
                    times[id]?.accept(missed)
                }
            }
        }

        mutating func project(_ item: DeskItem, context: MyQueue.Context?) {
            let now = date
            let id = MyQueueReady.time(item.handle)
            let causal = MyQueueReady.time("causal:" + item.handle)
            guard item.step?.statusIsUnreadable != true else { return }
            guard MyQueue.carries(item) else {
                retire(id)
                retire(causal)
                return
            }
            guard !item.isStopped, item.step?.canRun != false else {
                times[id]?.projectQueue(next: nil, due: nil)
                times[causal]?.projectQueue(next: nil, due: nil)
                return
            }
            if let entry = MyQueue.causalEntry(item), let wait = entry.step.causalWait,
               let declaration = MyQueue.timeDeclaration(for: entry) {
                if times[causal]?.declarationStamp != declaration.declarationStamp || times[causal]?.disposable == true {
                    times[causal] = declaration
                }
                if times[causal]?.owed?.contains(declaration.next) == true {
                    let once = MyQueue.causalPrefix(item.handle, wait) + SHA256Hex.of(utf8: wait.since)
                    lookFor(once, id: causal, due: declaration.next)
                }
            } else if !item.waitsOnParty { retire(causal) }

            let entry = MyQueue.entry(item)
            if let entry, MyQueue.isOver(entry, at: now) { return }
            let future = MyQueueReady.next(item, after: now, zone: .current)
            let due: Date?
            switch item.nextMove.when {
            case .at(let date)? where date <= now: due = date
            case .every?: due = entry.flatMap { IntentionClock.occurrence($0.step, at: now) }
            default: due = nil
            }
            guard times[id] != nil || future != nil || due != nil else { return }
            let stamp = MyQueueReady.stamp(item)
            if let old = times[id], let previous = old.declarationStamp, previous != stamp { times[id] = nil }
            if times[id] == nil {
                times[id] = future ?? due.map { MyQueueReady.declaration(item, at: $0) }
            }
            guard var time = times[id] else { return }
            guard time.cancelled != true else { return }
            if time.declarationStamp == nil { time.payload = MyQueueReady.declaration(item, at: time.next).payload }
            if let due, case .every? = item.nextMove.when {
                latest[id] = (due, item.deferUntil.flatMap(DeskSequencing.parseDeferStamp))
            }
            time.bindQueueRhythm(item.step?.rhythm)
            time.projectQueue(next: future, due: due)
            times[id] = time.disposable ? nil : time
            guard let owed = time.owed else { return }
            let notes = Set(item.notes.compactMap(\.carriedOccurrence))
            let checked = item.step?.question == nil ? nil : MyQueueReady.lastCheck(item)
            for instant in owed {
                let once = MyQueueReady.once(item, instant)
                let delivery = entry.flatMap { entry in
                    MyQueue.spoken(entry).map { MyQueueReady.delivery(entry, words: $0, occurrence: once) }
                } ?? once
                if let entry, MyQueue.when(entry) == .at(instant),
                   let last = context?.lastMoment("queue:" + item.handle), last >= max(instant, entry.step.filedAt.flatMap(DeskClock.parseISO) ?? instant),
                   !MyQueueReady.carriesDirectly(item) {
                    times[id]?.accept(instant)
                } else if notes.contains(delivery) || checked.map({ $0 >= instant }) == true {
                    times[id]?.accept(instant)
                } else {
                    lookFor(once, id: id, due: instant)
                    if item.isOwnWork { lookFor("held:" + once, id: id, due: instant) }
                }
            }
        }

        mutating func retire(_ id: String) {
            guard var time = times[id] else { return }
            time.retireQueue()
            times[id] = time.disposable ? nil : time
        }

        private mutating func lookFor(_ once: String, id: String, due: Date) {
            evidence[Happening.id(once: once), default: []].append((id, due))
        }
    }

    func queuePass(_ index: MyQueueReady.Index, at date: Date, context: MyQueue.Context?, revision: UInt64) async -> QueuePass? {
        let saved: [String: OneClock.Time]
        do { saved = try await OneClock.at(dataRoot).queueTimes() }
        catch { queueFailed("clock", MyQueueReady.owner, error.localizedDescription); return nil }
        var pass = QueuePass(index: index, date: date, times: saved)
        for item in index.items.values { pass.project(item, context: context) }
        let missing = saved.values.filter { time in
            guard time.disposable && time.settledOnly == nil || time.isPending || time.owed != nil else { return false }
            return time.id.split(separator: ":").last.map { index.items[String($0)] == nil } == true
        }
        if !missing.isEmpty {
            let archive = await DeskStore(dataRoot: dataRoot).archiveReading()
            if let issue = archive.issue { queueFailed("archive", MyQueueReady.owner, issue) }
            let ended = Set(archive.records.map(\.handle))
            for time in missing {
                if let handle = time.id.split(separator: ":").last, ended.contains(String(handle)) { pass.retire(time.id) }
            }
        }
        do {
            let found = try await ExperienceStore.at(dataRoot).recorded(Array(pass.evidence.keys))
            for key in found {
                for (id, due) in pass.evidence[key] ?? [] { pass.times[id]?.accept(due) }
            }
        } catch { queueFailed("evidence", MyQueueReady.owner, error.localizedDescription) }
        pass.evidence.removeAll()
        for (id, prior) in saved {
            if pass.times[id] == nil { pass.times[id] = prior.settledOnly }
            else { pass.times[id]?.keepSettlements(from: prior) }
        }
        pass.settleMissedTimes()
        guard await saveQueue(pass, from: saved, revision: revision) else { return nil }
        return pass
    }

    @discardableResult
    func saveQueue(_ pass: QueuePass, from saved: [String: OneClock.Time], revision: UInt64) async -> Bool {
        do {
            if try await OneClock.at(dataRoot).reconcileQueue(pass.times, from: saved, revision: revision) { return true }
            if !pursuitRefreshQueued { await startPursuitRefresh() }
        } catch { queueFailed("clock", MyQueueReady.owner, error.localizedDescription) }
        return false
    }
}
