import Foundation
import NativeAgentCore
import DeskCore
import MindCore
import PersistenceCore
import SenseCore
import NativeAgentShared
// Blueprint: | `MyQueueReady.swift` | Match steps to a turn before checking full Desk readiness, project due times, delivery identity and full task ranges |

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

    static func dueForTurn(_ entries: [MyQueue.Entry], in state: DeskState, session: String, door: String,
                           personTurn: Bool, verifiedUser: @autoclosure () -> Bool, carrying: String?, at: Date) -> Set<String> {
        let thought = session == Happening.stream && !personTurn
        lazy var verified = verifiedUser()
        lazy var plan = DeskSequencing.compute(state, now: at)
        var due = Set<String>()
        for entry in entries {
            guard entry.step.canRun, let when = entry.item.nextMove.when else { continue }
            switch when {
            case .nextTurn:
                guard entry.owedToPerson == personTurn, thought || entry.step.session == session else { continue }
            case .userWrites(let wanted):
                guard personTurn, wanted.map({ $0.rawValue == door }) ?? true else { continue }
                if entry.owedToPerson {
                    guard entry.step.session == session else { continue }
                } else {
                    guard entry.step.origin == "self", !entry.peerBorn, verified else { continue }
                }
            default: continue
            }
            let handle = entry.item.handle
            guard carrying != "carry." + handle, entry.itemWaits.isEmpty, !MyQueue.isOver(entry, at: at),
                  let filed = DeskClock.parseISO(entry.step.filedAt ?? entry.item.openedAt), at > filed,
                  plan.byHandle[handle]?.isReady == true else { continue }
            due.insert(handle)
        }
        return due
    }

    package static func delivery(_ entry: MyQueue.Entry, words: String, occurrence once: String) -> String {
        guard entry.step.action == nil, entry.step.rhythm == nil, MyQueue.until(entry) == .once,
              let filed = DeskClock.parseISO(entry.step.filedAt ?? entry.item.openedAt) else { return once }
        return "queue:" + entry.item.handle + ":" + String(filed.timeIntervalSince1970) + ":say:" + SHA256Hex.of(utf8: words)
    }

    package static func row(_ entry: MyQueue.Entry, in state: DeskState, plan: DeskSequencing.ItemPlan?, at now: Date,
                            dataRoot: URL) -> JSONValue {
        var fields = JSONValue.objectOrEmpty(MyQueue.readout(entry, in: state, plan: plan,
            next: IntentionClock.next(entry.step, after: now), at: now, dataRoot: dataRoot))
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
        var pursuitReturn: MyQueue.PursuitReturn?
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
        let free = freeState.idle && context.now >= freeState.deadline
        lazy var plan = DeskSequencing.compute(items: items, now: context.now)
        lazy var dependencies = Dictionary(items.map { ($0.handle, $0) }, uniquingKeysWith: { first, _ in first })
        var moments: [Moment] = [], waiting = false
        var unreadOwed: Set<String> = []
        func revisedMoment(_ item: DeskItem, due: Date? = nil) -> Date? {
            let subject = "queue:" + item.handle
            guard let updated = DeskClock.parseISO(item.updatedAt) else { return nil }
            var latest = max(updated, due ?? updated)
            if let until = item.deferUntil.flatMap(DeskSequencing.parseDeferStamp) { latest = max(latest, until) }
            for handle in item.blockedOn {
                if let closed = dependencies[handle]?.closedAt.flatMap(DeskClock.parseISO) { latest = max(latest, closed) }
            }
            let prior = context.lastMoment(subject) ?? .distantPast
            guard latest > prior else { return nil }
            let firstDue = due.map { $0 > prior } ?? false
            guard firstDue || free else { waiting = true; return nil }
            guard let owed else { unreadOwed.insert(item.handle); return nil }
            return owed.contains(subject) ? nil : latest
        }
        for item in items where item.isPursuit {
            guard let decision = context.pursuitReturns[item.handle], plan.byHandle[item.handle]?.isReady == true else { continue }
            guard free else { waiting = true; continue }
            moments.append(Moment(item: item, occurrence: decision.occurrence, isRevisit: false, pursuitReturn: decision))
        }
        for item in items where carried(item) && item.step?.statusIsUnreadable != true && plan.byHandle[item.handle]?.isReady == true {
            let occurrence: Date?
            if let entry = MyQueue.entry(item) {
                guard entry.step.canRun, !MyQueue.isOver(entry, at: context.now), let when = entry.item.nextMove.when,
                      let filed = DeskClock.parseISO(entry.step.filedAt ?? item.openedAt) else { continue }
                let until = MyQueue.until(entry)
                let byRevision = entry.step.action == nil && until != .standing && (entry.step.say == nil || until == .once)
                switch when {
                case .nextTurn, .userWrites: continue
                case .ownTurn, .quiet:
                    if byRevision { occurrence = revisedMoment(item) }
                    else {
                        guard free else { waiting = true; continue }
                        occurrence = freeOccurrence(item, filed: filed)
                    }
                case .at(let date):
                    guard context.now >= date else { continue }
                    occurrence = byRevision ? revisedMoment(item, due: max(date, filed)) : date
                case .every: occurrence = context.occurrence(entry.step, context.now)
                case .afterCard(let card):
                    occurrence = MyQueue.cardIsReleased(entry, card: card, completedCards: context.completedCards) ? filed : nil
                case .userHere, .userAway:
                    guard let presence = context.presence(), presence.since > filed, presence.here == (when == .userHere) else { continue }
                    occurrence = presence.since
                case .news, .signal: occurrence = MyQueue.releaseNotes(for: entry).compactMap { DeskClock.parseISO($0.ts) }.min()
                }
            } else {
                guard item.nextMove == .agent else { continue }
                occurrence = revisedMoment(item)
            }
            if let occurrence { moments.append(Moment(item: item, occurrence: occurrence, isRevisit: false)) }
        }
        for item in items where item.status == .blocked && carried(item) && held(item, at: context.now) {
            if let entry = MyQueue.entry(item), MyQueue.isOver(entry, at: context.now) { continue }
            guard let occurrence = revisedMoment(item) else { continue }
            moments.append(Moment(item: item, occurrence: occurrence, isRevisit: true))
        }
        return (moments, waiting, unreadOwed)
    }

    package static func held(_ item: DeskItem, at: Date) -> Bool {
        DeskNextMove(item, at: at) == .event(.review)
    }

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
        let when = item.nextMove.when
        if let entry {
            guard entry.step.canRun else { return nil }
            consider(MyQueue.until(entry).endsAt)
            if case .at(let date)? = when { consider(date) }
        }
        if !item.waitsOnParty, let raw = item.deferUntil {
            if let instant = DeskClock.parseISO(raw) { consider(instant) }
            else { consider(NativeTimestampFormat.parseCalendarDay(raw, timeZone: zone), localDay: raw) }
        }
        if let entry, case .every? = when {
            consider(IntentionClock.next(entry.step, after: now, zone: zone), rhythm: entry.step.rhythm)
        }
        return earliest
    }

    package static func line(_ item: DeskItem, at: Date, dataRoot: URL, speechSpent: Bool = false,
                             hasReceipt: Bool = false) -> (head: String, rest: String, taskRange: Range<Int>) {
        let step = item.step
        let peers = (step?.peers ?? []).filter { !CapabilityLifecycle.ownerTrusts(dataRoot, $0) }
        let provenance = peers.isEmpty ? "" : " Peer steering retained: " + peers.joined(separator: ", ")
            + ". The answer covers this turn and its carried steps, without permanently trusting the peer."
        let released = MyQueue.entry(item).map { MyQueue.releaseNotes(for: $0).map { $0.text + " " }.joined() } ?? ""
        let said = (step?.words.trimmedNonEmpty ?? item.summary ?? item.title).trimmingCharacters(in: .whitespacesAndNewlines)
        let words = said.hasSuffix(".") && !said.hasSuffix("..") ? String(said.dropLast()) : said
        let name = "desk." + item.alias
        let doIt = hasReceipt ? "" : "Do it now if it is safe, reversible and within what you are allowed. "
        let wait = step?.causalWait == nil
            ? " If it can't move yet, desk.wait {handle:\"\(name)\", on:<what it needs>} holds it. Free time alone won't bring it back. Use desk.close with a reason if it is no longer worth doing."
            : " To change what brings it back, use desk.wait {handle:\"\(name)\", on:<cause>}."
        let lead: String
        var task = words, ending = ".", rest: String
        if held(item, at: at) {
            lead = "You are holding \(name): "
            rest = "It waits on: \(item.waitingOn ?? item.blockedReason ?? "nothing you named"). Look whether that has happened. "
                + (hasReceipt ? "" : "If it has, do it now. ")
                + "If it is dead, close it\(step == nil ? "" : " (queue.drop {id:\"\(name)\"})"). If it still waits, name what would bring it back with desk.wait."
        } else if let step, step.rhythm != nil {
            lead = "You meant to, now (" + MyQueue.shown(IntentionClock.occurrence(step, at: at) ?? at) + "): "
            ending = " (\(name))."
            rest = IntentionClock.next(step, after: at).map { "It comes back " + MyQueue.shown($0) + "." } ?? "This is its last time."
        } else if step != nil {
            lead = "You meant to (\(name)): "
            rest = doIt + "\(name) is open on your Desk." + wait
        } else {
            lead = "Yours to carry, \(name): "
            task = "\(item.plainTitle) — \(words)"
            rest = doIt + "It stays yours until it is done." + wait
        }
        switch step.map({ MyQueue.Until($0.until) }) ?? .once {
        case .words(let until): rest += " It is done when: \(until)."
        case .time(let ends): rest += " It ends by itself " + MyQueue.shown(ends) + "."
        case .once, .standing: break
        }
        if step?.quietReport == true { rest += " Quiet watch. Keep routine findings on the Desk." }
        if let say = step?.say {
            rest += speechSpent
                ? " This speech occurrence is already settled. Do not repeat its words."
                : " Say this as it is, nothing added: \"\(say)\""
        }
        if let review = item.notes.reversed().lazy.compactMap(\.review).first, peers.isEmpty {
            rest += " Review changes: record.read {of:\"details\", review_for:\"\(name)\", kind:\"\(review.kind)\"}."
        }
        let start = lead.count
        return (lead + task + ending, released + rest + provenance, start..<(start + task.count))
    }
}
