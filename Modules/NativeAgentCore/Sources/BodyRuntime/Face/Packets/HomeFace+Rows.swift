import MacNerves
import DeskCore
import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `HomeFace+Rows.swift` | Home's sections as keyed facts with the stem's verdict codes; approvals and the night's trials as the user's levers |

extension HomeFace {
    static let queueDoneOutcome = "Marked done from Home."
    static let queueDropOutcome = "Dropped from Home."

    static func levers(_ world: AgentWorld, now: Date, dataRoot: URL) -> [PartFace.Section] {
        let night = trials(world, now: now)
        return approvals(world, dataRoot: dataRoot) + refusedRuns(world)
            + (night.isEmpty ? [] : [.init(id: TrialLevers.sectionID, title: TrialLevers.sectionTitle, style: .list, rows: night)])
    }

    private static func refusedRuns(_ world: AgentWorld) -> [PartFace.Section] {
        var rows = world.abilityRuns.compactMap { id, value -> (id: String, run: [String: JSONValue])? in
            guard let run = value.objectValue?["lastRun"]?.objectValue, AbilityStore.retainedRunOutcome(run) == "refused" else { return nil }
            return (id, run)
        }.sorted { ($0.run["at"]?.stringValue ?? "", $0.id) > ($1.run["at"]?.stringValue ?? "", $1.id) }.prefix(5).map { entry in
            let run = entry.run, fault = run["error"]?.objectValue ?? run["stopped"]?.objectValue ?? run
            let cause = run["detail"]?.stringValue ?? fault["detail"]?.stringValue ?? fault["message"]?.stringValue ?? fault["reason"]?.stringValue
                ?? "The cause was not retained for this run; inspect its dispatch receipt."
            return PartFace.Row(id: "ability-run:" + entry.id, title: entry.id,
                detail: AgentScreen.failureReason(ContextSecretContentPolicy.redactedFragment(cause)),
                value: "Refused", at: run["at"]?.stringValue, tone: .attention, open: "page:tools/" + entry.id)
        }
        if let failure = world.failures["ability runs"] {
            rows.append(.init(id: "ability-runs:failed", title: "Ability runs unavailable", detail: failure, tone: .failed))
        } else if world.unread.contains("ability runs") {
            rows.append(.init(id: "ability-runs:unread", title: "Ability runs not read yet", tone: .attention))
        }
        return rows.isEmpty ? [] : [.init(id: "ability-runs", title: "Refused ability runs", style: .list, rows: rows)]
    }

    static func trials(_ world: AgentWorld, now: Date) -> [PartFace.Row] {
        var rows = TrialLevers.rows(world.trials, now: now)
        if let failure = world.failures["trials"] {
            rows.append(.init(id: "trials:failed", title: "Trials unavailable", detail: failure, tone: .failed))
        } else if world.unread.contains("trials") {
            rows.append(.init(id: "trials:unread", title: "Trials not read yet", tone: .attention))
        }
        return rows
    }

    static func approvals(_ world: AgentWorld, dataRoot: URL) -> [PartFace.Section] {
        var rows = world.approvals.map { approval in
            let matter = approval.matter(dataRoot: dataRoot)
            return PartFace.Row(id: "approval:" + approval.id,
                title: AgentScreen.clip(matter.title, 120),
                value: "Asking first", at: approval.lastRequestedAt ?? approval.createdAt, tone: .attention, open: "approval:" + approval.id)
        }
        if let failure = world.failures["approvals"] {
            rows.append(.init(id: "approvals:failed", title: "Approvals unavailable", detail: failure, tone: .failed))
        } else if world.unread.contains("approvals") {
            rows.append(.init(id: "approvals:unread", title: "Approvals not read yet", tone: .attention))
        }
        return rows.isEmpty ? [] : [.init(id: "approvals", title: "Asking first", style: .list, rows: rows)]
    }

    static func thoughts(_ world: AgentWorld, keys: inout RowKeys) -> [JSONValue] {
        world.thoughts.map { line -> JSONValue in
            let thought = line.thought
            let read = line.consequences.map { consequenceWords($0, desk: world.desk) }
            let did = read.filter { $0.open != nil } + read.filter { $0.open == nil && $0.words != nil } + read.filter { $0.words == nil }
            if let open = did.first?.open { keys.add(thought.id, open: open) }
            return fact([
                "did": .array(did.map { fact(["words": text($0.words), "thing": text($0.thing)]) }),
                "id": .string(thought.id), "at": recorded(thought.at), "outcome": text(thought.outcome?.thought?.rawValue),
                "mattered": .bool(Thought.movedCare(thought.claims)),
                "node": text(thought.thought?.node), "kind": text(thought.thought?.kind),
                "through": .array((thought.thought?.through ?? []).map(JSONValue.string)),
                "count": .int(Int64(thought.thought?.happenings.count ?? 0)),
                "attended": .array(line.attended.compactMap { $0.happening.map(happening) }),
            ])
        }
    }

    private static func consequenceWords(_ consequence: AgentWorld.Consequence, desk: DeskState?)
        -> (words: String?, thing: String?, open: String?) {
        guard let handle = consequence.handle, let item = desk?.items.first(where: { $0.handle == handle }) else {
            return (ToolActivityPresentation.knownTitle(consequence.action), nil, nil)
        }
        guard consequence.disclosed else { return (item.spokenStatus, nil, nil) }
        return (AgentScreen.clip(item.stateWords, 60), AgentScreen.clip(item.plainTitle, 100), "page:desk/" + handle)
    }

    static func owed(_ world: AgentWorld) -> JSONValue {
        .object(["count": .int(Int64(world.owedToMe.count)), "rows": .array(world.owedToMe.prefix(12).compactMap { owed -> JSONValue? in
            guard case .object(var fields)? = owed.happening.map(happening) else { return nil }
            fields["id"] = .string(owed.id)
            fields["at"] = recorded(owed.at) ?? .null
            return .object(fields)
        })])
    }

    private static func happening(_ happening: Happening) -> JSONValue {
        fact(["kind": .string(happening.kind.rawValue), "door": .string(happening.door), "words": .string(happening.words),
              "quoted": .bool(happening.peers != nil || happening.elevated != nil), "returns": .bool(happening.route != nil)])
    }

    static func waits(_ world: AgentWorld, keys: inout RowKeys) -> [JSONValue] {
        var rows: [JSONValue] = []
        for item in (world.desk?.items ?? []).filter(OwnerAttentionPolicy.waitsOnOwner).sorted(by: { $0.updatedAt > $1.updatedAt }) {
            keys.add("desk." + item.alias, open: "page:desk/" + item.handle)
            rows.append(fact(["key": .string("desk." + item.alias), "kind": .string("desk"), "title": .string(AgentScreen.clip(item.title, 100)),
                "at": .string(item.updatedAt)]))
        }
        for item in world.asksToOpen {
            keys.add("ask:" + item.id, open: "card:" + item.id)
            rows.append(fact(["key": .string("ask:" + item.id), "kind": .string("ask"), "title": .string(AgentScreen.clip(item.title, 100)),
                "detail": .string(AgentScreen.clip(item.summary, 140)), "at": .string(item.created_at)]))
        }
        return rows
    }

    static func repairs(_ open: [Experience], person: Bool, keys: inout RowKeys, cache: inout [String: RepairRow]) -> [JSONValue] {
        open.filter { ($0.owes["repair"]?.to == "person") == person }.map { act -> JSONValue in
            keys.add(act.id, open: "page:home/desk")
            if let kept = cache[act.id], kept.source == act { return kept.facts }
            let debt = RepairDebt(act).readout(act)
            let call = debt.nextCall.map { AgentScreen.failureReason($0.recorded ?? $0.words) }
            let words = [debt.words, debt.tap].compactMap { $0 }.map(AgentScreen.failureReason).joined(separator: " · ")
            let detail = AgentScreen.clip(words, 240) + (call.map { " · " + $0 } ?? "")
            let row = fact(["key": .string(act.id), "kind": .string("repair"),
                "title": .string(AgentScreen.failureReason(debt.title)),
                "detail": .string(detail), "state": text(debt.state), "at": .string(act.updatedAt ?? act.at)])
            cache[act.id] = RepairRow(source: act, facts: row)
            return row
        }
    }

    static func queue(_ world: AgentWorld, now: Date, free: (deadline: Date, idle: Bool), keys: inout RowKeys) -> [JSONValue] {
        var rows: [JSONValue] = []
        if let desk = world.desk {
            let plan = world.deskPlan ?? DeskSequencing.compute(desk, now: now)
            let evidence = world.queueEvidence.flatMap { $0.revision == desk.generatedTs ? $0 : nil }
            let owed = world.readings["owed to me"] != nil && world.failures["owed to me"] == nil && !world.pending.contains("owed to me")
                ? MyQueueReady.owedMoments(world.owedToMe) : nil
            var states: [String: String] = [:], unreadOwed: Set<String> = []
            let checked = evidence != nil && !world.pending.contains("queue evidence")
            if checked, var context = evidence?.context {
                context.now = now
                let due = MyQueueReady.due(items: desk.items, context: context, freeState: free, owed: owed)
                for moment in due.moments { states[moment.item.handle] = moment.isRevisit ? "held" : "ready" }
                unreadOwed = due.unreadOwed
            }
            for entry in MyQueue.entries(desk) {
                var state = "unread", blockers: [String] = [], when: String?, detail: String?
                let blocked = plan.byHandle[entry.item.handle]?.effectiveBlockers ?? []
                if entry.step.statusIsUnreadable {
                    state = "unavailable"
                    detail = "Saved step status unreadable."
                } else if entry.step.status == .stopped {
                    state = "stopped"
                } else if MyQueue.isOver(entry, at: now) {
                    state = "expired"
                } else if let party = DeskNextMove.party(entry.item) {
                    state = "waits"
                    when = party == .owner ? "Waiting on you" : AgentScreen.clip(party.condition, 140)
                } else if let verdict = states[entry.item.handle] {
                    state = verdict
                    if verdict == "ready", case .at(let date)? = entry.item.nextMove.when { detail = "Due " + MyQueue.shown(date) }
                } else if !blocked.isEmpty {
                    state = "blocked"
                    blockers = blocked.map { blocker in
                        guard blocker.hasPrefix("exp:") else {
                            return "on desk." + (desk.items.first { $0.handle == blocker }?.alias ?? blocker)
                        }
                        let id = String(blocker.dropFirst(4))
                        guard let condition = evidence?.conditions[id] else { return "on experience \(id) (unavailable)" }
                        return "on " + MyQueueReady.conditionName(condition) + " " + id
                    }
                } else if plan.byHandle[entry.item.handle]?.isReady == false {
                    let step = plan.byHandle[entry.item.handle]
                    state = step?.blockedByCycle == true ? "cycle" : step?.isDeferred == true ? "deferred" : "conditions"
                } else if plan.byHandle[entry.item.handle] == nil {
                    state = "conditions_unavailable"
                } else if entry.step.causalWait == nil, entry.item.nextMove.when == nil {
                    state = "unavailable"
                    detail = AgentScreen.failureReason("The saved condition '\(entry.step.when)' is unavailable. Repair the saved condition.")
                } else if let words = waitWords(entry, now: now, checked: checked && !unreadOwed.contains(entry.item.handle)) {
                    state = "waits"
                    when = words
                }
                let note = entry.item.notes.max { $0.ts < $1.ts }
                let from = entry.peerBorn ? (entry.step.peers + entry.step.elevated).compactMap { peer in
                    world.contacts.first { $0.id == peer || $0.agents.contains(peer) }?.name
                } : nil
                let title = entry.item.plainTitle == entry.item.title || from?.isEmpty != false ? entry.item.plainTitle
                    : "A step from \(from?.joined(separator: ", ") ?? "")'s turn"
                let step = PartFace.Value.string(entry.name)
                let done: [String: PartFace.Value] = ["id": step, "reason": .string(queueDoneOutcome)]
                let drop: [String: PartFace.Value] = ["id": step, "reason": .string(queueDropOutcome)]
                keys.add(entry.name, open: "page:desk/" + entry.item.handle,
                    actions: [(PartFace.Call("queue.done", done), false), (PartFace.Call("queue.drop", drop), true)])
                rows.append(fact([
                    "key": .string(entry.name), "kind": .string("step"), "title": .string(AgentScreen.clip(title, 100)),
                    "from": from.map { JSONValue.array($0.map(JSONValue.string)) },
                    "words": from != nil || entry.step.words != entry.item.title ? .string(AgentScreen.clip(entry.step.words, 140)) : nil,
                    "inferred": .bool(entry.step.source != nil),
                    "blockedReason": text(entry.item.blockedReason.map { AgentScreen.clip($0, 100) }),
                    "state": .string(state), "blockers": blockers.isEmpty ? nil : JSONValue.array(blockers.map(JSONValue.string)), "when": text(when),
                    "detail": text(detail), "at": .string(note?.ts ?? entry.item.updatedAt),
                ]))
            }
            for item in desk.items where item.assignee == "agent" && item.project != MyQueue.project
                && MyQueue.entry(item) == nil && !item.status.isTerminal && !item.blockedOn.isEmpty {
                let close = PartFace.Call("desk.close", ["handle": .string(item.handle), "reason": .string("Closed from Home."),
                    "expected_updated_at": .string(item.updatedAt)])
                keys.add("blocked:desk." + item.alias, open: "page:desk/" + item.handle, actions: [(close, true)])
                rows.append(fact(["key": .string("blocked:desk." + item.alias), "kind": .string("blocked"),
                    "title": .string(AgentScreen.clip(item.title, 100)), "detail": text(item.blockedReason.map { AgentScreen.clip($0, 140) }),
                    "state": text(states[item.handle]),
                    "waitsOn": .array(item.blockedOn.map(JSONValue.string)), "at": .string(item.updatedAt)]))
            }
            let bodyItems = BodyQueue.open(desk)
            let bodyHandles = Set(bodyItems.map(\.handle))
            let dueItems = desk.items.filter {
                states[$0.handle] != nil && !bodyHandles.contains($0.handle) && keys.all["blocked:desk." + $0.alias] == nil
            }
            for item in bodyItems + dueItems where MyQueue.entry(item) == nil {
                let close = PartFace.Call("desk.close", ["handle": .string(item.handle), "reason": .string("Closed from Home."),
                    "expected_updated_at": .string(item.updatedAt)])
                keys.add("body:desk." + item.alias, open: "page:desk/" + item.handle, actions: bodyHandles.contains(item.handle) ? [(close, true)] : [])
                rows.append(fact(["key": .string("body:desk." + item.alias), "kind": .string("body"),
                    "title": .string(AgentScreen.clip(item.title, 100)), "assignee": text(item.assignee), "at": .string(item.updatedAt),
                    "state": text(states[item.handle])]))
            }
        }
        if world.reviews.count > 0 {
            keys.add("memory.proposals", open: "page:memory_proposals")
            rows.append(fact(["key": .string("memory.proposals"), "kind": .string("reviews"), "count": .int(Int64(world.reviews.count)),
                "capped": .bool(world.reviews.capped)]))
        }
        for contact in world.contacts {
            let record = AgentScreen.latest(contact, records: world.records)
            if record?.sendEvidence["needs_input"] == .bool(true) || record?.sendEvidence["needs_authentication"] == .bool(true) {
                keys.add("input:" + contact.id, open: "page:home/agent/" + contact.id)
                rows.append(fact(["key": .string("input:" + contact.id), "kind": .string("input"), "name": .string(AgentScreen.clip(contact.name, 60)),
                    "at": record.map { JSONValue.string(clock($0.updatedAt)) }]))
            }
        }
        return rows
    }

    private static func waitWords(_ entry: MyQueue.Entry, now: Date, checked: Bool) -> String? {
        if let wait = entry.step.causalWait { return "Waits for " + wait.trigger.words }
        guard let condition = entry.item.nextMove.when else { return "Condition unavailable" }
        switch condition {
        case .userWrites(let door): return "Waits for your message" + (door.map { " on " + $0.rawValue } ?? "")
        case .nextTurn: return "Next turn"
        case _ where !checked: return nil
        case .every:
            return IntentionClock.next(entry.step, after: now).map { "Next " + MyQueue.shown($0) } ?? "No next scheduled time"
        case .at(let date): return "Due " + MyQueue.shown(date)
        case .afterCard(let card): return "Waits after card " + card
        case .ownTurn: return "Waits for my own turn"
        case .quiet: return "Waits for quiet"
        case .userHere: return "Waits until you're here"
        case .userAway: return "Waits until you step away"
        case .news(let words): return "Waits on news about " + words
        case .signal(let name): return "Waits on " + name
        }
    }

    static func people(_ world: AgentWorld, keys: inout RowKeys) -> [JSONValue] {
        var rows = world.contacts.map { contact -> (at: String?, fact: JSONValue) in
            let record = AgentScreen.latest(contact, records: world.records), chat = world.threads[contact.id]
            let health = world.health[world.healthID(for: contact, record: record)]
            var state = "none", problem: String?, execution: [String: JSONValue?] = [:]
            var at = record.flatMap { $0.exchanges?.last.map { $0.settledAt ?? $0.sentAt } ?? $0.operationStartedAt }
            if world.unread.contains("people") {
                state = world.failures["people"] == nil ? "unread" : "unavailable"
            } else if let record, record.phase != "sending", record.sendFailed {
                state = "send_failed"
            } else if let word = health?.problemWord {
                state = "problem"; problem = word; at = health?.checkedAt
            } else if let record, health?.resolves(record) == true {
                state = "ready"; at = health?.checkedAt
            } else if let heard = chat?.heard, heard > (record?.updatedAt ?? .distantPast) {
                state = "replied_in_chat"; at = heard
            } else if let record {
                let receipt = record.sendEvidence
                let message = record.readInput?["message_id"]?.stringValue
                if ["sending", "waiting"].contains(record.phase) {
                    if let message, let answered = world.answered[message] {
                        state = "replied"; at = answered
                    } else { state = "waiting"; at = record.operationStartedAt ?? record.updatedAt }
                } else if receipt["needs_input"] == .bool(true) || receipt["needs_authentication"] == .bool(true) {
                    state = "asks_input"
                } else if record.phase == "attention" {
                    state = receipt["status"] == .string("outcome_unknown") ? "send_unconfirmed" : "needs_attention"
                } else if record.retainedReply?.text ?? record.exchanges?.last?.reply != nil {
                    state = "replied"
                    at = record.exchanges?.last?.settledAt ?? record.exchanges?.last?.sentAt ?? at
                } else { state = "sent" }
            }
            let exchangeAt = record?.exchanges?.last?.settledAt ?? record?.operationStartedAt ?? record?.updatedAt ?? .distantPast
            if !world.unread.contains("people"), record?.sendFailed != true, health?.problem == nil,
               let job = world.jobs.first(where: { $0.agent == contact.id || contact.agents.contains($0.agent) }),
               let jobAt = (job.completedAt ?? job.startedAt ?? job.createdAt).flatMap(NativeTimestampFormat.parseISO8601FractionalFirst),
               jobAt > max(exchangeAt, chat?.at ?? .distantPast) {
                state = "execution"
                execution = ["run": .string(job.runStatus ?? job.status ?? job.state ?? "not recorded"), "delivery": text(job.deliveryOutcome),
                    "failed": .bool(job.executionError != nil)]
                at = jobAt
            }
            keys.add(contact.id, open: "page:home/agent/" + contact.id)
            let shown = at.map(clock)
            return (shown, fact(["key": .string(contact.id), "kind": .string("contact"), "name": .string(AgentScreen.clip(contact.name, 60)),
                "about": text(contact.kind), "state": .string(state), "problem": text(problem),
                "execution": execution.isEmpty ? nil : fact(execution), "at": text(shown)]))
        }
        rows.sort { ($0.at ?? "") > ($1.at ?? "") }
        var found: [JSONValue] = []
        for id in world.found.keys.sorted() {
            guard let offer = world.found[id] else { continue }
            keys.add("found:" + id, open: "page:agents")
            found.append(fact(["key": .string("found:" + id), "kind": .string("found"), "name": .string(AgentScreen.clip(offer.name, 60)),
                "app": .bool(id.hasPrefix("app:")), "at": text(offer.offeredAt.map(clock))]))
        }
        return rows.map(\.fact) + found
    }

    static func helpers(_ world: AgentWorld, keys: inout RowKeys) -> [JSONValue] {
        world.bots.sorted {
            (world.running.contains($0.id) ? 1 : 0, world.latest[$0.id]?.runAt ?? .distantPast)
                > (world.running.contains($1.id) ? 1 : 0, world.latest[$1.id]?.runAt ?? .distantPast)
        }.map { bot -> JSONValue in
            let entry = world.latest[bot.id], running = world.running.contains(bot.id)
            var state = "never", failed = false
            if world.unread.contains("running helpers") { state = "unread" }
            else if running { state = "running" }
            else if let entry {
                state = entry.runtimeStatus.rawValue
                failed = entry.runtimeStatus == .failed || entry.runtimeStatus == .interrupted
            }
            let key = "bot:" + bot.id.uuidString
            keys.add(key, open: "page:home/agent/" + key)
            return fact(["key": .string(key), "name": .string(AgentScreen.clip(bot.name, 60)),
                "detail": .string(entry.map { AgentScreen.clip($0.headline, 120) } ?? bot.scheduleWords),
                "state": .string(state), "failed": .bool(failed), "paused": .bool(bot.paused),
                "at": running ? nil : text(entry.map { clock($0.runAt) })])
        }
    }

    static func senses(_ world: AgentWorld, keys: inout RowKeys) -> [JSONValue] {
        var rows: [JSONValue] = []
        let at = text(world.readings["senses"].map { clock($0.at) })
        for (index, words) in world.senses.enumerated() {
            keys.add("sense:" + String(index), open: "page:home/senses")
            rows.append(fact(["key": .string("sense:" + String(index)), "words": .string(words), "at": at]))
        }
        for (index, failure) in world.senseFailures.enumerated() {
            keys.add("sense:failed:" + String(index), open: "page:home/senses")
            rows.append(fact(["key": .string("sense:failed:" + String(index)), "failure": .string(failure)]))
        }
        return rows
    }

    static func elsewhere(_ world: AgentWorld, person: String, keys: inout RowKeys) -> [JSONValue] {
        let conversations = world.today?.conversations ?? []
        var rows = conversations.prefix(12).map { entry -> JSONValue in
            let activity = entry.activity
            let line = AgentScreen.todayLine(entry, world: world, person: person)
            let key = "elsewhere:" + activity.session
            keys.add(key, open: "chat:" + activity.session, actions: [
                (PartFace.Call("chat.search", ["session_id": .string(activity.session), "sort": .string("newest"), "limit": .int(12)]), false),
            ])
            return fact(["key": .string(key), "title": .string(line.title),
                "detail": .string(line.detail), "at": .string(clock(activity.last))])
        }
        if conversations.count > rows.count {
            rows.append(fact(["key": .string("today:more"), "title": .string("+\(conversations.count - rows.count) more today")]))
        }
        return rows
    }

    static func places(_ world: AgentWorld, dataRoot: URL, layout: SurfaceLayoutAvailability,
                       mailBadge: (words: String, at: Date)?, keys: inout RowKeys) -> [JSONValue] {
        layout.contentNames("places", profile: SurfaceLayoutStore.profile).map(AppDoorNames.resolve).map { place -> JSONValue in
            let detail: String?
            let at: Date?
            if place == "browser" {
                detail = BrowserConnectionMirror.connected.map { $0 ? "Chrome connected" : "Chrome not connected" } ?? "Chrome connection unobserved"
                at = nil
            } else if place == "desk", let state = world.desk {
                detail = "board: \(world.split.active.count) active · \(world.split.parked.count) parked · \(world.split.waiting.count) waiting · "
                    + (world.deskBoardCountSummary ?? state.boardCountSummary)
                at = world.readings["desk"]?.at
            } else {
                let badge = place == MacIntegrationID.mail ? mailBadge : AgentReadBadges.shared.latest(place, dataRoot: dataRoot)
                detail = badge?.words
                at = badge?.at
            }
            keys.add(place, open: "page:home/" + place)
            return fact(["key": .string(place), "name": .string(place.capitalized), "detail": text(detail),
                "at": text(at.map(clock))])
        }
    }

    static func mac(_ world: AgentWorld, now: Date, keys: inout RowKeys) -> [JSONValue] {
        world.windows.filter { $0.isRecent(at: now) }.map { item -> JSONValue in
            let key = "mac:" + item.app + ":" + (item.kind ?? "")
            keys.add(key, open: "page:home/mac")
            return fact(["key": .string(key), "app": .string(item.app), "about": text(item.kind), "readout": text(item.readout),
                "at": .string(clock(Date(timeIntervalSince1970: item.at)))])
        }
    }
}
