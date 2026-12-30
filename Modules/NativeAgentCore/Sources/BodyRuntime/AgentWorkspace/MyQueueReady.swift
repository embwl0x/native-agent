import Foundation
import NativeAgentCore
import DeskCore
import MindCore
import PersistenceCore
import SenseCore
import NativeAgentShared
// Blueprint: | `MyQueueReady.swift` | Check full Desk readiness and project due times, delivery identity and full task ranges |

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
                guard let experience = conditions[String(blocker.dropFirst(4))], !experience.owes.contains(where: { key, owed in
                    !owed.phase.isSettled && (experience.owes["decide"] == nil || !key.hasPrefix("deliver:"))
                }) else { continue }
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
        experience.kind == .decision ? "card" : experience.kind.rawValue
    }

    static func deskTiming(_ item: DeskItem, at now: Date) -> String? {
        guard !item.status.isTerminal, let step = item.step else { return nil }
        if case .event(.cause(let trigger)) = item.nextMove, let words = trigger.userWords { return "Waits for " + words }
        if case .news(let words)? = item.nextMove.when { return "Waits for " + MyQueue.news(words) }
        guard step.watch != nil, step.canRun, case .event(.moment(let when)) = item.nextMove else { return step.timeSummary }
        if step.ends.endsAt.map({ $0 <= now }) == true { return "Watch ended" }
        let next = IntentionClock.next(step, after: now)
        let check = next.map { "Next check " + MyQueue.shown($0) }
        let delivery = step.aim == nil && step.keepsNews ? "I’ll keep changes for my next turn." :
            step.aim == nil && step.say != nil ? "I’ll let you know when it changes." : "I’ll review changes."
        return [when == .every ? "Watch" : "Watch on change", check, delivery].compactMap { $0 }.joined(separator: " · ")
    }

    static func isReminder(_ item: DeskItem) -> Bool {
        guard let entry = MyQueue.entry(item), entry.step.requestedWords,
              entry.step.action == nil, MyQueue.spoken(entry) != nil else { return false }
        switch item.nextMove.when {
        case .at?, .every?: return true
        default: return false
        }
    }

    static func stamp(_ item: DeskItem) -> String {
        var filed = item.step?.filedAt ?? item.openedAt
        if let step = item.step, case .at(let date)? = MyQueue.When(step.when, card: step.card) {
            filed += "@" + String(date.timeIntervalSince1970)
        }
        if let step = item.step, step.action == nil, step.rhythm == nil, let say = step.say {
            return filed + ":" + SHA256Hex.of(utf8: say)
        }
        return filed + (item.step?.habitRevision.map { ":" + $0 } ?? "")
    }

    static func declaration(_ item: DeskItem, at date: Date, rhythm: JSONValue? = nil, zone: TimeZone = .current,
                            localDay: String? = nil) -> OneClock.Time {
        OneClock.Time(id: time(item.handle), rhythm: rhythm, next: date, zone: zone, localDay: localDay,
            payload: .object(["handle": .string(item.handle), "since": .string(stamp(item))]))
    }

    static func accepted(_ moment: Moment, in times: [String: OneClock.Time]) -> Bool {
        guard moment.pursuitReturn == nil, !moment.isRevisit,
              var saved = times[time(moment.item.handle)], saved.declarationStamp == stamp(moment.item) else { return false }
        saved.bindQueueRhythm(moment.item.step?.rhythm)
        return saved.accepted(moment.occurrence) || saved.cancelled == true
    }

    static func carriesDirectly(_ item: DeskItem) -> Bool {
        guard let entry = MyQueue.entry(item) else { return false }
        return entry.step.action != nil || MyQueue.spoken(entry) != nil
    }

    static func heldOccurrence(_ event: Happening) -> String? {
        guard event.kind == .moment, event.once.hasPrefix("held:queue:") else { return nil }
        return String(event.once.dropFirst("held:".count))
    }

    static func offer(_ item: DeskItem, occurrence: Date, dataRoot: URL) async throws {
        let line = line(item, at: occurrence, dataRoot: dataRoot)
        let subject = "queue:" + item.handle, step = item.step
        let key = (carriesDirectly(item) ? "held:" : "") + once(item, occurrence)
        let moment = Happening(.moment, subject: subject, door: subject, who: "self", words: line.head, once: key,
            route: item.workSession, peers: step?.peers, elevated: step?.elevated, shows: line.rest,
            cause: step?.turn, taskRange: line.taskRange, taskAccess: step?.fileAccessCeiling)
        try await Attention.postMoment(moment, dataRoot: dataRoot)
    }

    package static func delivery(_ entry: MyQueue.Entry, words: String, occurrence once: String) -> String {
        guard entry.step.action == nil, entry.step.rhythm == nil, MyQueue.until(entry) == .once,
              let filed = DeskClock.parseISO(entry.step.filedAt ?? entry.item.openedAt) else { return once }
        return "queue:" + entry.item.handle + ":" + String(filed.timeIntervalSince1970) + ":say:" + SHA256Hex.of(utf8: words)
    }

    package static func row(_ entry: MyQueue.Entry, in state: DeskState, plan: DeskSequencing.ItemPlan?, at now: Date,
                            dataRoot: URL) -> QueueEntry {
        let move = DeskNextMove(entry.item, in: state, plan: plan, dataRoot: dataRoot, at: now)
        var row = QueueEntry(entry, in: state, plan: plan, move: move, next: IntentionClock.next(entry.step, after: now), at: now, dataRoot: dataRoot,
                             resting: OwnWork.rest(entry.item), handoff: DeskWaitReading.handoff(dataRoot))
        row.words = entry.step.title(dataRoot: dataRoot)
        row.updatedAt = entry.item.updatedAt
        row.filedAt = nil
        row.waitFor = nil
        return row
    }

    package static let owner = MyQueue.clockOwner
    package static func time(_ handle: String) -> String { owner + ":" + handle }

    package static func once(_ item: DeskItem, _ occurrence: Date) -> String {
        "queue:" + item.handle + ":" + String(occurrence.timeIntervalSince1970)
            + (item.step?.habitRevision.map { ":" + $0 } ?? "")
    }

    static func lastCheck(_ item: DeskItem) -> Date? {
        item.notes.compactMap { note -> Date? in
            guard let key = note.carriedOccurrence, let at = MyQueueCarried.occurrenceDate(key),
                  key == once(item, at) else { return nil }
            return at
        }.max()
    }

    package struct Moment: Sendable {
        package let item: DeskItem
        package let occurrence: Date
        let isRevisit: Bool
        var pursuitReturn: MyQueue.PursuitReturn?
    }

    package struct Index: Sendable {
        let plan: DeskSequencing.Plan
        let items: [String: DeskItem]
        let withLiveSteps: Set<String>

        package init(_ items: [DeskItem], now: Date) {
            plan = DeskSequencing.compute(items: items, now: now)
            self.items = Dictionary(items.map { ($0.handle, $0) }, uniquingKeysWith: { first, _ in first })
            withLiveSteps = Set(items.filter { !$0.status.isTerminal }.compactMap(\.laneOf))
        }

        func waitsOnSteps(_ item: DeskItem) -> Bool { item.isPursuit && withLiveSteps.contains(item.handle) }
        func isReady(_ item: DeskItem) -> Bool { plan.byHandle[item.handle]?.isReady == true && !waitsOnSteps(item) }
    }

    package static func carried(_ item: DeskItem) -> Bool {
        MyQueue.carries(item)
    }

    static func owedMoments(_ experiences: [Experience]) -> Set<String> {
        Set(experiences.compactMap(\.happening).filter { $0.kind == .moment }.map(\.subject))
    }

    static func due(items: [DeskItem], index: Index? = nil, context: MyQueue.Context, owed: Set<String>?)
        -> (moments: [Moment], unreadOwed: Set<String>) {
        let running = ChatTurnSteering.openRuns()
        let index = index ?? Index(items, now: context.now)
        var moments: [Moment] = []
        var unreadOwed: Set<String> = []
        func revisedMoment(_ item: DeskItem, due: Date? = nil) -> Date? {
            let subject = "queue:" + item.handle
            guard let updated = DeskClock.parseISO(item.updatedAt) else { return nil }
            var latest = max(updated, due ?? updated)
            if let until = item.deferUntil.flatMap(DeskSequencing.parseDeferStamp) { latest = max(latest, until) }
            for handle in item.blockedOn {
                if let closed = index.items[handle]?.closedAt.flatMap(DeskClock.parseISO) { latest = max(latest, closed) }
            }
            var handled = item.handledThrough.flatMap(DeskClock.parseISO) ?? context.lastEnded[item.handle] ?? .distantPast
            if item.goesOn, let ended = item.round.flatMap({ DeskClock.parseISO($0.at) }) { (latest, handled) = (max(latest, ended), .distantPast) }
            guard latest > max(context.lastMoment(subject) ?? .distantPast, handled) else { return nil }
            guard let owed else { unreadOwed.insert(item.handle); return nil }
            return owed.contains(subject) ? nil : latest
        }
        for item in items where item.isPursuit {
            guard let decision = context.pursuitReturns[item.handle], index.isReady(item) else { continue }
            moments.append(Moment(item: item, occurrence: decision.occurrence, isRevisit: false, pursuitReturn: decision))
        }
        for item in items where carried(item) && context.pursuitReturns[item.handle] == nil && item.step?.canRun != false && index.isReady(item)
            && (item.step?.run.map(running.contains) != true || isReminder(item)) && !(item.isOwnWork && item.goesOn && context.presence()?.here == true) {
            let occurrence: Date?
            if item.nextMove == .event(.change) {
                if let entry = MyQueue.entry(item), MyQueue.isOver(entry, at: context.now) { continue }
                occurrence = revisedMoment(item)
            } else if let entry = MyQueue.entry(item) {
                guard entry.step.canRun, !MyQueue.isOver(entry, at: context.now), let when = entry.item.nextMove.when,
                      let filed = DeskClock.parseISO(entry.step.filedAt ?? item.openedAt) else { continue }
                let until = MyQueue.until(entry)
                let byRevision = item.opensRound || item.round?.quietTurn != nil && entry.step.say == nil && entry.step.action == nil
                    || entry.step.action == nil && until != .standing && (entry.step.say == nil || until == .once)
                switch when {
                case .userWrites: continue
                case .ownTurn:
                    if byRevision { occurrence = revisedMoment(item) }
                    else {
                        let outside = outsideOccurrence(item, filed: filed)
                        if entry.step.action != nil, let handled = item.handledThrough.flatMap(DeskClock.parseISO), outside <= handled { continue }
                        occurrence = outside
                    }
                case .at(let date):
                    guard context.now >= date else { continue }
                    if byRevision, isReminder(item), let words = entry.step.say, !MyQueue.spokeUnderOccurrence(entry, words: words) {
                        occurrence = date
                    } else {
                        occurrence = byRevision ? revisedMoment(item, due: max(date, filed)) : date
                    }
                case .every:
                    let tick = context.occurrence(entry.step, context.now)
                    if entry.step.question != nil {
                        let released = MyQueue.releaseNotes(for: entry).compactMap { DeskClock.parseISO($0.ts) }.max()
                        let last = lastCheck(item)
                        occurrence = [tick, released].compactMap { $0 }.filter { $0 > (last ?? .distantPast) }.max()
                    } else { occurrence = tick }
                case .afterCard(let card):
                    occurrence = MyQueue.cardIsReleased(entry, card: card, completedCards: context.completedCards) ? filed : nil
                case .userHere, .userAway:
                    guard let presence = context.presence(), presence.since > filed, presence.here == (when == .userHere) else { continue }
                    occurrence = presence.since
                case .news, .signal:
                    let dates = MyQueue.releaseNotes(for: entry).compactMap { DeskClock.parseISO($0.ts) }
                    let released = entry.step.question == nil ? dates.min() : dates.max()
                    let primed = entry.step.watch == nil || (lastCheck(item) ?? .distantPast) >= filed
                    occurrence = released ?? (primed ? nil : filed)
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
        return (moments, unreadOwed)
    }

    package static func held(_ item: DeskItem, at: Date) -> Bool {
        DeskNextMove(item, at: at) == .event(.review)
    }

    private static func outsideOccurrence(_ item: DeskItem, filed: Date) -> Date {
        let notes = item.notes.filter { $0.author != "agent" }.compactMap { DeskClock.parseISO($0.ts) }
        return (notes + [item.deferUntil.flatMap(DeskSequencing.parseDeferStamp)].compactMap { $0 }).reduce(filed, max)
    }

    package static func next(_ item: DeskItem, after now: Date, zone: TimeZone) -> OneClock.Time? {
        guard carried(item) else { return nil }
        var earliest: OneClock.Time?
        func consider(_ date: Date?, rhythm: JSONValue? = nil, localDay: String? = nil) {
            guard let date, date > now, earliest.map({ date < $0.next }) ?? true else { return }
            earliest = declaration(item, at: date, rhythm: rhythm, zone: zone, localDay: localDay)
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

    static func roomLossLine(_ item: DeskItem) -> (head: String, taskRange: Range<Int>) {
        let lead = "Calendar left no room for desk.\(item.alias). Reconsider the plan and keep its timing. Do not carry out the step or send its reminder now.\n“"
        let task = item.step?.words.trimmedNonEmpty ?? item.plainTitle
        return (lead + task + "”", lead.count..<(lead.count + task.count))
    }

    package static func line(_ item: DeskItem, at: Date, dataRoot: URL, speechSpent: Bool = false,
                             arrival: DeskStep.CausalWait.Trigger? = nil) -> (head: String, rest: String, taskRange: Range<Int>) {
        let step = item.step
        let following = arrival == nil || arrival?.time != nil ? step?.following : nil
        let provenance = Self.provenance(step, dataRoot: dataRoot)
        let released = step?.question != nil ? "" : MyQueue.entry(item).map { MyQueue.releaseNotes(for: $0).map { $0.text + " " }.joined() } ?? ""
        let own = item.round == nil ? nil : item.pursuit
        let said = (own?.why ?? step?.words.trimmedNonEmpty ?? item.summary ?? item.title).trimmingCharacters(in: .whitespacesAndNewlines)
        let words = said.hasSuffix(".") && !said.hasSuffix("..") ? String(said.dropLast()) : said
        let name = "desk." + item.alias
        let yours = item.takesRounds ? "" : "It is yours: go on with it, and leave it done, waiting on what would move it, or let go with the reason."
        let lead: String
        var task = words, ending = ".", rest: String
        if let source = following, source.lost != nil {
            lead = "Reconsider \(name) because " + source.reason() + " — "
            rest = ""
        } else if held(item, at: at) {
            lead = "You are holding \(name): "
            rest = "It waits on: \(item.waitingOn ?? item.blockedReason ?? "nothing you named"). " + yours
        } else if arrival == nil, let step, step.rhythm != nil {
            lead = "You meant to, now (" + MyQueue.shown(IntentionClock.occurrence(step, at: at) ?? at) + "): "
            ending = " (\(name))."
            rest = IntentionClock.next(step, after: at).map { "It comes back " + MyQueue.shown($0) + "." } ?? "This is its last time."
            if step.owedToPerson, step.say == nil { rest += " Say something only when there is something to say." }
        } else if own == nil, step?.words.trimmedNonEmpty != nil {
            lead = "You meant to (\(name)): "
            rest = yours
        } else {
            lead = "Yours to carry, \(name): "
            task = "\(item.plainTitle) — \(words)"
            rest = yours
        }
        if let source = following, source.stale { rest = source.reason() + ". Check before acting." }
        if case .time(let ends)? = step?.ends { rest += " It ends by itself " + MyQueue.shown(ends) + "." }
        if let aim = item.aim, !item.takesRounds { rest += " It is done when: \(aim.met)." }
        if step?.question != nil {
            rest += " Check failed reads before telling the user."
        } else if step?.watch != nil {
            rest += " Report only a confirmed change. Check a failed reading before telling the user."
        } else if following?.lost == nil, let say = step?.say {
            rest += speechSpent
                ? " This speech occurrence is already settled. Do not repeat its words."
                : " Say this as it is, nothing added: \"\(say)\""
        }
        let notes = item.notes.filter { $0.author != "system" && $0.carriedOccurrence == nil && $0.releaseCondition == nil }.suffix(2).map { note in
            (DeskClock.parseISO(note.ts).map { MyQueue.shown($0) + ", " } ?? "") + String(note.text.prefix(300)) + (note.text.count > 300 ? "…" : "")
        }
        if !notes.isEmpty { rest += " Latest notes on it: " + notes.joined(separator: " | ") }
        let start = lead.count
        return (lead + task + ending, (released + rest + provenance).trimmingCharacters(in: .whitespaces), start..<(start + task.count))
    }

    static func provenance(_ step: DeskStep?, dataRoot: URL) -> String {
        let peers = (step?.peers ?? []).filter { !CapabilityLifecycle.ownerTrusts(dataRoot, $0) }
        return peers.isEmpty ? "" : " Peer steering retained: " + peers.joined(separator: ", ")
            + ". The answer covers this turn and its carried steps, without permanently trusting the peer."
    }
}
