import Foundation
import NativeAgentCore
import DeskCore
import MindCore
import PersistenceCore
import SenseCore
import NativeAgentShared
// Blueprint: | `MyQueueReady.swift` | Project checked queue due times, readiness and moment lines |

public enum MyQueueReady {
    /// Read only the named conditions, never scan the agent's experience history.
    package static func conditions(items: [DeskItem], dataRoot: URL) async throws -> [String: Experience] {
        let ids = Set(items.flatMap(\.blockedOn).filter { $0.hasPrefix("exp:") }.map { String($0.dropFirst(4)) })
        var conditions: [String: Experience] = [:]
        for id in ids { conditions[id] = try await ExperienceStore.at(dataRoot).experience(id) }
        return conditions
    }

    @discardableResult
    package static func release(items: [DeskItem], dataRoot: URL) async throws -> Bool {
        let waiting = items.filter { !$0.status.isTerminal && $0.blockedOn.contains { $0.hasPrefix("exp:") } }
        guard !waiting.isEmpty else { return false }
        let conditions = try await conditions(items: waiting, dataRoot: dataRoot)
        let store = SwiftNativeDeskStore(dataRoot: dataRoot)
        var released = false
        for item in waiting {
            let settled = item.blockedOn.compactMap { blocker -> Experience? in
                guard blocker.hasPrefix("exp:"), let experience = conditions[String(blocker.dropFirst(4))],
                      !experience.isOpen else { return nil }
                return experience
            }
            guard !settled.isEmpty else { continue }
            let ids = Set(settled.map { "exp:" + $0.id })
            let words = settled.map { experience -> String in
                let phase = experience.outcome?.status
                    ?? Set(experience.owes.values.map { $0.reason?.rawValue ?? $0.phase.rawValue }).sorted().joined(separator: ", ")
                return "Released: \(conditionName(experience)) \(experience.id) settled (\(phase))."
            }.joined(separator: " ")
            try await store.releaseBlockers(item.handle, removing: ids, note: words, author: "system")
            released = true
        }
        return released
    }

    package static func conditionName(_ experience: Experience) -> String {
        if experience.owes["repair"] != nil { return "repair" }
        return experience.kind == .decision ? "card" : experience.kind.rawValue
    }

    /// Due in the recorded conversation's next matching turn, including one that answers without tools. The agent's own next turn is its next
    /// thought. The changing moment shows these steps without activating their peer steering.
    package static func forTurn(items: [DeskItem], session: String, door: String, personTurn: Bool, at: Date) -> [MyQueue.Entry] {
        let plan = DeskSequencing.compute(DeskState(items: items, generatedTs: ""), now: at)
        let thought = session == Happening.stream && !personTurn
        return items.compactMap(MyQueue.entry).filter { entry in
            guard entry.step.status != "stopped",
                  entry.owedToPerson == personTurn, thought || entry.step.session == session, plan.byHandle[entry.item.handle]?.isReady == true,
                  let filed = DeskClock.parseISO(entry.step.filedAt ?? entry.item.openedAt), at > filed,
                  let when = MyQueue.when(entry) else { return false }
            switch when {
            case .nextTurn: return true
            case .userWrites(let wanted): return personTurn && (wanted.map { $0.rawValue == door } ?? true)
            default: return false
            }
        }
    }


    package static let owner = "moment"
    package static let freeTime = owner + ":free"
    package static func time(_ handle: String) -> String { owner + ":" + handle }
    package static func causalTime(_ handle: String) -> String { owner + ":causal:" + handle }

    /// A moment's key. The same occurrence of a step always gets the same key, so it is posted once; a new occurrence gets a new key.
    package static func once(_ item: DeskItem, _ occurrence: Date) -> String {
        "queue:" + item.handle + ":" + String(occurrence.timeIntervalSince1970)
            + (item.step?.habitRevision.map { ":" + $0 } ?? "")
    }

    package struct Moment: Sendable {
        package let item: DeskItem
        package let occurrence: Date
    }

    package static func carried(_ item: DeskItem) -> Bool {
        MyQueue.carries(item)
    }

    package static func due(items: [DeskItem], context: MyQueue.Context, free: Bool) -> (moments: [Moment], waitingForFree: Bool) {
        let plan = DeskSequencing.compute(DeskState(items: items, generatedTs: ""), now: context.now)
        var moments: [Moment] = [], waiting = false
        for item in items where carried(item) && plan.byHandle[item.handle]?.isReady == true {
            let occurrence: Date?
            if let entry = MyQueue.entry(item) {
                guard entry.step.status != "stopped", !MyQueue.isOver(entry, at: context.now), let when = MyQueue.when(entry),
                      let filed = DeskClock.parseISO(entry.step.filedAt ?? item.openedAt) else { continue }
                switch when {
                case .nextTurn, .userWrites: continue
                case .ownTurn, .quiet:
                    guard free else { waiting = true; continue }
                    occurrence = freeOccurrence(item, filed: filed)
                case .at(let date): occurrence = context.now >= date ? date : nil
                case .every: occurrence = context.occurrence(entry.step, context.now)
                case .afterCard(let card):
                    occurrence = MyQueue.cardIsReleased(entry, card: card, completedCards: context.completedCards) ? filed : nil
                case .userHere, .userAway:
                    guard let presence = context.presence(), presence.since > filed, presence.here == (when == .userHere) else { continue }
                    occurrence = presence.since
                // The earliest unhandled release runs first; its Ran note raises the floor only to it, so a second signal still runs.
                case .news, .signal: occurrence = MyQueue.releaseNotes(for: entry).compactMap { DeskClock.parseISO($0.ts) }.min()
                }
            } else {
                guard let opened = DeskClock.parseISO(item.openedAt) else { continue }
                guard free else { waiting = true; continue }
                occurrence = freeOccurrence(item, filed: opened)
            }
            if let occurrence { moments.append(Moment(item: item, occurrence: occurrence)) }
        }
        return (moments, waiting)
    }

    /// Work for when free comes again when it changes: refiled, a note from anyone but the agent, or a defer that ended.
    private static func freeOccurrence(_ item: DeskItem, filed: Date) -> Date {
        let notes = item.notes.filter { $0.author != "agent" }.compactMap { DeskClock.parseISO($0.ts) }
        return (notes + [item.deferUntil.flatMap(DeskSequencing.parseDeferStamp)].compactMap { $0 }).reduce(filed, max)
    }

    package static func next(_ item: DeskItem, after now: Date, zone: TimeZone) -> OneClock.Time? {
        guard carried(item) else { return nil }
        var earliest: OneClock.Time?
        func consider(_ date: Date?, rhythm: JSONValue? = nil, localDay: String? = nil) {
            guard let date, date > now, earliest.map({ date < $0.next }) ?? true else { return }
            earliest = OneClock.Time(id: time(item.handle), rhythm: rhythm, next: date, zone: zone, localDay: localDay,
                                     payload: .object(["handle": .string(item.handle)]))
        }
        let entry = MyQueue.entry(item)
        let when = entry.flatMap(MyQueue.when)
        if let entry {
            guard entry.step.status != "stopped" else { return nil }
            consider(MyQueue.until(entry).endsAt)
            if case .at(let date)? = when { consider(date) }
        }
        if let raw = item.deferUntil {
            if let instant = DeskClock.parseISO(raw) { consider(instant) }
            else { consider(NativeTimestampFormat.parseCalendarDay(raw, timeZone: zone), localDay: raw) }
        }
        if let entry, case .every? = when {
            consider(IntentionClock.next(entry.step, after: now, zone: zone), rhythm: entry.step.rhythm)
        }
        return earliest
    }

    package static func line(_ item: DeskItem, at: Date, dataRoot: URL) -> (head: String, rest: String) {
        let step = item.step
        let peers = (step?.peers ?? []).filter { !CapabilityLifecycle.ownerTrusts(dataRoot, $0) }
        let provenance = peers.isEmpty ? "" : " Peer steering retained: " + peers.joined(separator: ", ")
            + ". The answer covers this turn and its carried steps, without permanently trusting the peer."
        let released = MyQueue.entry(item).map { MyQueue.releaseNotes(for: $0).map { $0.text + " " }.joined() } ?? ""
        let words = step?.words ?? item.summary ?? item.title
        let name = "desk." + item.alias
        let doIt = "Do it now if it is safe, reversible and within what you are allowed. "
        let wait = step?.causalWait == nil
            ? " If it can't move yet, desk.wait {handle:\"\(name)\", on:<what it needs>} holds it until that settles."
            : " To change what brings it back, use queue.update {id:\"\(name)\", wait_for:<cause>}."
        let head: String
        var rest: String
        if let step, step.rhythm != nil {
            head = "You meant to, now (" + MyQueue.shown(IntentionClock.occurrence(step, at: at) ?? at) + "): \(words) (\(name))."
            rest = IntentionClock.next(step, after: at).map { "It comes back " + MyQueue.shown($0) + "." } ?? "This is its last time."
        } else if step != nil {
            head = "You meant to (\(name)): \(words)."
            rest = doIt + "\(name) is open on your Desk." + wait
        } else {
            // A carried row with no step is outside the after-turn settlement: say only that it stays with the agent.
            head = "Yours to carry, \(name): \(item.title) — \(words)."
            rest = doIt + "It stays yours until it is done." + wait
        }
        switch step.map({ MyQueue.Until($0.until) }) ?? .once {
        case .words(let until): rest += " It is done when: \(until)."
        case .time(let ends): rest += " It ends by itself " + MyQueue.shown(ends) + "."
        case .once, .standing: break
        }
        if let say = step?.say {
            rest += item.notes.contains { $0.author == "agent" && $0.text.hasPrefix("Said ") && $0.text.hasSuffix(": \"\(say)\"") }
                ? " These words were said to the user for you at its moment; do not say them again: \"\(say)\""
                : " Say this as it is, nothing added: \"\(say)\""
        }
        return (head, released + rest + provenance)
    }
}
