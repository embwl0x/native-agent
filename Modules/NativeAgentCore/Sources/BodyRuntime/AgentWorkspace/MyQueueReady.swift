import Foundation
import NativeAgentCore
import DeskCore
import MindCore
import PersistenceCore
import SenseCore
import NativeAgentShared
// Blueprint: | `MyQueueReady.swift` | Project checked queue due times, readiness, speech delivery identity, compact queue rows and moment lines |

public enum MyQueueReady {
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
        let store = DeskStore(dataRoot: dataRoot)
        var released = false
        for item in waiting {
            var settled: [String: String] = [:]
            for blocker in item.blockedOn where blocker.hasPrefix("exp:") {
                guard let experience = conditions[String(blocker.dropFirst(4))], !experience.isOpen else { continue }
                let phase = experience.outcome?.status
                    ?? Set(experience.owes.values.map { $0.reason?.rawValue ?? $0.phase.rawValue }).sorted().joined(separator: ", ")
                settled[blocker] = "\(conditionName(experience)) \(experience.id) settled (\(phase))"
            }
            guard !settled.isEmpty else { continue }
            if try await store.releaseBlockers(item.handle, settled: settled, author: "system") { released = true }
        }
        return released
    }

    package static func conditionName(_ experience: Experience) -> String {
        if experience.owes["repair"] != nil { return "repair" }
        return experience.kind == .decision ? "card" : experience.kind.rawValue
    }

    package static func forTurn(items: [DeskItem], session: String, door: String, personTurn: Bool, verifiedUser: Bool,
                                at: Date) -> [MyQueue.Entry] {
        let plan = DeskSequencing.compute(DeskState(items: items, generatedTs: ""), now: at)
        let thought = session == Happening.stream && !personTurn
        return items.compactMap(MyQueue.entry).filter { entry in
            guard entry.step.canRun, !MyQueue.isOver(entry, at: at), plan.byHandle[entry.item.handle]?.isReady == true,
                  let filed = DeskClock.parseISO(entry.step.filedAt ?? entry.item.openedAt), at > filed,
                  let when = MyQueue.when(entry) else { return false }
            switch when {
            case .nextTurn: return entry.owedToPerson == personTurn && (thought || entry.step.session == session)
            case .userWrites(let wanted):
                guard personTurn, wanted.map({ $0.rawValue == door }) ?? true else { return false }
                if entry.owedToPerson { return entry.step.session == session }
                return verifiedUser && entry.step.origin == "self" && !entry.peerBorn
            default: return false
            }
        }
    }

    package static func delivery(_ entry: MyQueue.Entry, words: String, occurrence once: String) -> String {
        guard entry.step.action == nil, entry.step.rhythm == nil, MyQueue.until(entry) == .once,
              let filed = DeskClock.parseISO(entry.step.filedAt ?? entry.item.openedAt) else { return once }
        return "queue:" + entry.item.handle + ":" + String(filed.timeIntervalSince1970) + ":say:" + SHA256Hex.of(utf8: words)
    }

    package static func row(_ entry: MyQueue.Entry, in state: DeskState, plan: DeskSequencing.ItemPlan?, at now: Date,
                            dataRoot: URL) -> JSONValue {
        var fields = JSONValue.objectOrEmpty(MyQueue.readout(entry, in: state, plan: plan,
            next: IntentionClock.next(entry.step, after: now), at: now))
        fields["words"] = .string(entry.step.title(dataRoot: dataRoot))
        fields["updated_at"] = .string(entry.item.updatedAt)
        fields["filed_at"] = nil
        fields["wait_for"] = nil
        return .object(fields)
    }


    package static let owner = MyQueue.clockOwner
    package static let freeTime = owner + ":free"
    package static func time(_ handle: String) -> String { owner + ":" + handle }

    package static func once(_ item: DeskItem, _ occurrence: Date) -> String {
        "queue:" + item.handle + ":" + String(occurrence.timeIntervalSince1970)
            + (item.step?.habitRevision.map { ":" + $0 } ?? "")
    }

    package struct Moment: Sendable {
        package let item: DeskItem
        package let occurrence: Date
        let isRevisit: Bool
    }

    package static func carried(_ item: DeskItem) -> Bool {
        MyQueue.carries(item)
    }

    static func freeState(dataRoot: URL, at: Date, steering: isolated ChatTurnSteering = .shared) -> (deadline: Date, idle: Bool) {
        let deadline = steering.turnActivityOrSeed(for: dataRoot, at: at).addingTimeInterval(MyQueue.freeAfter)
        return (deadline, !ChatTurnSteering.hasOpenResidentTurn(dataRoot: dataRoot))
    }

    static func owedMoments(_ experiences: [Experience]) -> Set<String> {
        Set(experiences.compactMap(\.happening).filter { $0.kind == .moment }.map(\.subject))
    }

    static func due(items: [DeskItem], context: MyQueue.Context, freeState: (deadline: Date, idle: Bool), owed: Set<String>?)
        -> (moments: [Moment], waitingForFree: Bool, unreadOwed: Set<String>) {
        let free = freeState.idle && context.now >= freeState.deadline ? freeState.deadline : nil
        let plan = DeskSequencing.compute(DeskState(items: items, generatedTs: ""), now: context.now)
        var moments: [Moment] = [], waiting = false
        var unreadOwed: Set<String> = []
        for item in items where carried(item) && item.step?.statusIsUnreadable != true && plan.byHandle[item.handle]?.isReady == true {
            let occurrence: Date?
            let again = owed?.contains("queue:" + item.handle) == false ? free : nil
            if let entry = MyQueue.entry(item) {
                guard entry.step.canRun, !MyQueue.isOver(entry, at: context.now), let when = MyQueue.when(entry),
                      let filed = DeskClock.parseISO(entry.step.filedAt ?? item.openedAt) else { continue }
                let ends = entry.step.action == nil && MyQueue.Until(entry.step.until) != .standing
                switch when {
                case .nextTurn, .userWrites: continue
                case .ownTurn, .quiet:
                    guard free != nil else { waiting = true; continue }
                    if ends, owed == nil { unreadOwed.insert(item.handle); continue }
                    occurrence = freeOccurrence(item, filed: filed, again: ends ? again : nil)
                case .at(let date):
                    guard context.now >= date else { continue }
                    if ends, free == nil { waiting = true }
                    if ends, free != nil, owed == nil { unreadOwed.insert(item.handle); continue }
                    occurrence = max(date, (ends ? again : nil) ?? date)
                case .every: occurrence = context.occurrence(entry.step, context.now)
                case .afterCard(let card):
                    occurrence = MyQueue.cardIsReleased(entry, card: card, completedCards: context.completedCards) ? filed : nil
                case .userHere, .userAway:
                    guard let presence = context.presence(), presence.since > filed, presence.here == (when == .userHere) else { continue }
                    occurrence = presence.since
                case .news, .signal: occurrence = MyQueue.releaseNotes(for: entry).compactMap { DeskClock.parseISO($0.ts) }.min()
                }
            } else {
                guard item.step?.causalWait == nil, let opened = DeskClock.parseISO(item.openedAt) else { continue }
                guard free != nil else { waiting = true; continue }
                guard owed != nil else { unreadOwed.insert(item.handle); continue }
                occurrence = freeOccurrence(item, filed: opened, again: again)
            }
            if let occurrence { moments.append(Moment(item: item, occurrence: occurrence, isRevisit: false)) }
        }
        let today = Calendar.current.startOfDay(for: context.now)
        for item in items where carried(item) && held(item, at: context.now) {
            if let entry = MyQueue.entry(item), MyQueue.isOver(entry, at: context.now) { continue }
            guard let touched = DeskClock.parseISO(item.updatedAt), touched < today,
                  owed?.contains("queue:" + item.handle) == false else { continue }
            guard free != nil else { waiting = true; continue }
            moments.append(Moment(item: item, occurrence: today, isRevisit: true))
        }
        return (moments, waiting, unreadOwed)
    }

    package static func held(_ item: DeskItem, at: Date) -> Bool {
        guard DeskSequencing.isActionableBlocked(item, now: at), item.blockedOn.isEmpty else { return false }
        guard let step = item.step else { return true }
        return step.causalWait == nil && step.action == nil && step.say == nil && step.canRun
    }

    private static func freeOccurrence(_ item: DeskItem, filed: Date, again: Date?) -> Date {
        let notes = item.notes.filter { $0.author != "agent" }.compactMap { DeskClock.parseISO($0.ts) }
        return (notes + [item.deferUntil.flatMap(DeskSequencing.parseDeferStamp), again].compactMap { $0 }).reduce(filed, max)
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
            guard entry.step.canRun else { return nil }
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

    package static func line(_ item: DeskItem, at: Date, dataRoot: URL, speechSpent: Bool = false) -> (head: String, rest: String) {
        let step = item.step
        let peers = (step?.peers ?? []).filter { !CapabilityLifecycle.ownerTrusts(dataRoot, $0) }
        let provenance = peers.isEmpty ? "" : " Peer steering retained: " + peers.joined(separator: ", ")
            + ". The answer covers this turn and its carried steps, without permanently trusting the peer."
        let released = MyQueue.entry(item).map { MyQueue.releaseNotes(for: $0).map { $0.text + " " }.joined() } ?? ""
        let said = (step?.words.trimmedNonEmpty ?? item.summary ?? item.title).trimmingCharacters(in: .whitespacesAndNewlines)
        let words = said.hasSuffix(".") && !said.hasSuffix("..") ? String(said.dropLast()) : said
        let name = "desk." + item.alias
        let doIt = "Do it now if it is safe, reversible and within what you are allowed. "
        let wait = step?.causalWait == nil
            ? " If it can't move yet, desk.wait {handle:\"\(name)\", on:<what it needs>} holds it until that settles. Left open with nothing it waits on, it comes back each time you are free; queue.drop {id:\"\(name)\"} if it is no longer worth doing."
            : " To change what brings it back, use queue.update {id:\"\(name)\", wait_for:<cause>}."
        let head: String
        var rest: String
        if held(item, at: at) {
            head = "You are holding \(name): \(words)."
            rest = "It waits on: \(item.waitingOn ?? item.blockedReason ?? "nothing you named"). Look whether that has happened. If it has, do it now. "
                + "If it is dead, close it\(step == nil ? "" : " (queue.drop {id:\"\(name)\"})"). If it still waits, leave it; it comes back tomorrow."
        } else if let step, step.rhythm != nil {
            head = "You meant to, now (" + MyQueue.shown(IntentionClock.occurrence(step, at: at) ?? at) + "): \(words) (\(name))."
            rest = IntentionClock.next(step, after: at).map { "It comes back " + MyQueue.shown($0) + "." } ?? "This is its last time."
        } else if step != nil {
            head = "You meant to (\(name)): \(words)."
            rest = doIt + "\(name) is open on your Desk." + wait
        } else {
            head = "Yours to carry, \(name): \(item.plainTitle) — \(words)."
            rest = doIt + "It stays yours until it is done." + wait
        }
        switch step.map({ MyQueue.Until($0.until) }) ?? .once {
        case .words(let until): rest += " It is done when: \(until)."
        case .time(let ends): rest += " It ends by itself " + MyQueue.shown(ends) + "."
        case .once, .standing: break
        }
        if let say = step?.say {
            rest += speechSpent
                ? " This speech occurrence is already settled. Do not repeat its words."
                : " Say this as it is, nothing added: \"\(say)\""
        }
        return (head, released + rest + provenance)
    }
}
