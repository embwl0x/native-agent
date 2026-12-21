import MindCore
import DeskCore
import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AppToolExecutor+MyQueue.swift` | `runMyQueue`; Exact-id intentions, watch reporting, schedules, habits and closure receipts |

extension AppToolExecutor {
    static func relativeSeconds(_ text: String) -> TimeInterval? {
        let words = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ")
        if words.count == 3, words[0] == "in", let count = Double(words[1]),
           let unit = ["second": 1.0, "seconds": 1, "sec": 1, "secs": 1, "minute": 60, "minutes": 60, "min": 60, "mins": 60,
                       "hour": 3600, "hours": 3600, "day": 86400, "days": 86400][String(words[2])] {
            return count * unit
        }
        return nil
    }

    private static func queueTiming(_ raw: JSONValue?, field: String, now: Date) throws -> (text: String?, rhythm: JSONValue?) {
        guard let raw, raw != .null else { return (nil, nil) }
        func invalid(_ words: String) -> ToolFailureError { ToolFailureError("\(field): \(words)", argumentPath: "$.\(field)", effects: .none) }
        func dateWord(_ text: String) -> Date? {
            NativeTimestampFormat.dateWordWindow(text, now: now)?.start
        }
        func relative(_ seconds: Double) throws -> String {
            let epoch = now.timeIntervalSince1970 + seconds
            guard seconds > 0, (try? SchedulerJobNormalizer.checkedEpoch(epoch)) != nil else {
                throw invalid("Use a positive amount within the supported calendar range.")
            }
            return MyQueue.When.at(Date(timeIntervalSince1970: epoch)).stored
        }
        if case .object(let fields) = raw {
            let kind = try SchedulerJobNormalizer.admittedKind(fields, field: field)
            if kind.map(SchedulerJobNormalizer.rhythmKinds.contains) ?? (fields["cron"] != nil || fields["expression"] != nil) {
                guard field == "when", let rhythm = SchedulerJobNormalizer.rhythm(raw) else {
                    throw invalid("Supply a valid recurring schedule for when and a single ending condition for until.")
                }
                return (nil, rhythm)
            }
            let values = fields.filter { $0.key != "type" && $0.key != "kind" }
            if let key = ["at", "run_at", "runAt"].first(where: { values[$0] != nil }) {
                let at = field == "when" ? values[key]?.scalarText : values[key]?.stringValue
                guard values.count == 1, kind == nil || kind == "once" || kind == "at",
                      let at, let date = dateWord(at) ?? MyQueue.When.timeReading(at).date else {
                    throw invalid("An absolute moment takes one date/time and an optional once or at kind.")
                }
                return (MyQueue.When.at(date).stored, nil)
            }
            let units: [String: Double] = ["seconds": 1, "interval_seconds": 1, "intervalSeconds": 1, "minutes": 60, "hours": 3600, "days": 86400]
            guard kind.map(SchedulerJobNormalizer.momentKinds.contains) ?? true, !values.isEmpty else {
                throw invalid("Use a valid timing object for \(field).")
            }
            var total = 0.0
            for (key, value) in values {
                guard let unit = units[key], let count = value.scalarText.flatMap(Double.init), count.isFinite, count >= 0 else {
                    throw invalid("Expected a relative amount in seconds, minutes, hours or days.")
                }
                total += count * unit
            }
            return (try relative(total), nil)
        }
        guard let text = field == "when" ? raw.scalarText : raw.stringValue else { throw invalid("Supply timing as text or an object.") }
        let dateText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let word = dateText.lowercased().hasPrefix("at ") ? String(dateText.dropFirst(3)) : dateText
        if let date = dateWord(word) { return (MyQueue.When.at(date).stored, nil) }
        if let seconds = relativeSeconds(text) { return (try relative(seconds), nil) }
        return (text.trimmedNonEmpty, field == "when" ? SchedulerJobNormalizer.rhythm(raw) : nil)
    }

    @MainActor
    func runMyQueue(verb: String, input: [String: JSONValue], surface: String, turn: Turn) async -> JSONValue {
        let store = DeskStore(dataRoot: quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot())
        let named = Set(input.keys).subtracting(["verb", "__session_id", "__sense_address"])
        do {
            if verb == "add" || verb == "update" {
                return try await addOrUpdateQueueStep(verb: verb, input: input, named: named, surface: surface, turn: turn, store: store)
            }
            return try await closeQueueStep(verb: verb, input: input, store: store, turn: turn,
                                            sources: turn.steeringStamp(sources: PeerDataTaint.carried(turn: turn, surface: surface).sources))
        } catch let conflict as DeskHoldConflict {
            return conflict.refusal()
        } catch let error as MyQueue.RunCleanupFailure {
            return .object(Self.partSettlementFailure(JSONValue.objectOrEmpty(queueReceipt(error.entry, error.dropped ? "dropped" : "done")),
                error: error.underlying, operation: "ability.queue_checkpoint_cleanup",
                id: error.runID, root: store.dataRoot))
        } catch is MyQueue.Superseded {
            do {
                let state = try await store.liveState()
                if let id = queueText("id", in: input) {
                    let alias = DeskState.exactNumber(id)
                    if let terminal = try await terminalQueueStep(id, alias: alias, in: state, verb: verb, store: store) { return terminal }
                }
                return Self.failure("queue_changed", "The queued step changed before this operation; nothing changed.",
                    extra: ["remedy": .object(["kind": .string("fix_args"),
                        "instruction": .string("Read its current Desk record before changing it."), "next_call": .null])])
            } catch {
                return Self.ownedFailure(error, code: "queue_failed", owner: "MY QUEUE",
                    instruction: "Read the Desk and resolve the reported storage error before another change.",
                    next: ["page": .string("desk")], effects: .none)
            }
        } catch let error as SenseFailure where error.code == "file_watch_unavailable" {
            return ChatToolOutcome.refusedBeforeRunning(code: error.code, detail: error.message, extra: ["remedy": error.remedy ?? .null])
        } catch {
            return Self.ownedFailure(error, code: "queue_failed", owner: "MY QUEUE",
                instruction: "Read home to reconcile the queue and resolve the reported cause before another change.",
                next: ["page": .string("home")], effects: .unknown)
        }
    }

    @MainActor
    private func queueText(_ key: String, in input: [String: JSONValue]) -> String? {
        input[key]?.scalarText.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    @MainActor
    private func addOrUpdateQueueStep(verb: String, input: [String: JSONValue], named: Set<String>, surface: String,
                                      turn: Turn, store: DeskStore) async throws -> JSONValue {
        var input = input
        var editing: MyQueue.Entry?
        if verb == "update" {
            guard let id = queueText("id", in: input) else {
                return Self.doorRefusal("invalid_input", "Nothing changed.", remedy: "fix_args", "Pass id: the step's desk.N.")
            }
            if let value = input["wait_for"] {
                let trigger = DeskStep.CausalWait.Trigger(declared: value)
                guard named == ["id", "wait_for"], value == .null || trigger != nil else {
                    return Self.doorRefusal("invalid_input", "Nothing changed.", remedy: "fix_args",
                        "Pass id and wait_for alone. Use {at:<ISO time>}, {happening:{kind:<kind>,subject:<exact subject>}}, {desk:<id>}, or null.")
                }
                let steer = PeerDataTaint.carried(turn: turn, surface: surface)
                let expected: DeskItem?
                if trigger == nil {
                    let alias = DeskState.exactNumber(id)
                    let state = try await store.liveState()
                    expected = state.items.first { $0.handle == id || $0.alias == alias }
                } else { expected = nil }
                let signal: String? = expected.flatMap(MyQueue.entry).flatMap { entry in
                    entry.step.causalWait == nil ? nil : MyQueue.fileWatchSignal(entry.step, at: Date(), clearingWait: true)
                }
                let (receipt, watches) = try await PartWakeCoordinator.withFileWatches(signal.map { [$0] } ?? [], dataRoot: store.dataRoot,
                    declaration: .queue) {
                    let (entry, change) = try await MyQueue.setCausalWait(trigger, on: id, peers: steer.sources,
                        fileAccess: turn.fileAccessCeiling, store: store, checking: expected)
                    var receipt = JSONValue.objectOrEmpty(queueReceipt(entry, change.rawValue))
                    receipt["wait_for"] = entry.step.causalWait?.trigger.json ?? .null
                    return receipt
                }
                return .object(PartWakeCoordinator.fileWatchReceipt(watches, in: receipt))
            }
            let alias = DeskState.exactNumber(id)
            let state = try await store.liveState()
            guard let entry = MyQueue.entries(state).first(where: { $0.item.alias == alias || $0.item.handle == id }) else {
                return try await missingQueueStep(id, alias: alias, in: state, verb: verb, store: store)
            }
            editing = entry
            if queueText("text", in: input) == nil { input["text"] = .string(entry.step.words) }
            if input["say"] == nil { input["say"] = entry.step.say.map(JSONValue.string) ?? .null }
            if input["action"] == nil { input["action"] = entry.step.action ?? .null }
        }
        var taken: (title: String, pursuit: Pursuit)?
        if verb == "add", let raw = input["pursuit"], raw != .null {
            let fields = raw.objectValue ?? [:]
            guard let title = fields["title"]?.stringValue?.trimmedNonEmpty, let why = fields["why"]?.stringValue?.trimmedNonEmpty,
                  let done = fields["done"]?.stringValue?.trimmedNonEmpty,
                  let abandon = fields["abandon"]?.stringValue?.trimmedNonEmpty else {
                return Self.doorRefusal("invalid_input", "No pursuit was opened: pursuit needs title, why, done and abandon.",
                    remedy: "fix_args", "pursuit takes {title, why, done, abandon} in your own words; text is its first step.")
            }
            guard MindStream.boundThoughtID(turn) != nil, !turn.careWakes.isEmpty else {
                return Self.doorRefusal("not_a_care_thought",
                    "No pursuit was opened: a pursuit opens only from your own thought about that care, and this turn is not one.",
                    remedy: "none", "Take the care up when a thought about it comes.")
            }
            let steer = PeerDataTaint.carried(turn: turn, surface: surface)
            guard steer.sources.isEmpty, steer.elevated.isEmpty else {
                return Self.doorRefusal("steered_thought",
                    "No pursuit was opened: this thought carries another agent's steering, and a pursuit opens only from your own unsteered thought.",
                    remedy: "none", "Take the care up from a thought of your own that no other agent steered.")
            }
            let timing: (text: String?, rhythm: JSONValue?)
            do { timing = try Self.queueTiming(input["when"], field: "when", now: Date()) } catch {
                return Self.doorRefusal("invalid_input", "No pursuit was opened.", remedy: "fix_args", error.localizedDescription)
            }
            let first = MyQueue.When(timing.text ?? MyQueue.When.ownTurn.stored)
            let timed = if case .at? = first { true } else { false }
            guard timing.rhythm == nil, timed || first == .ownTurn else {
                return Self.doorRefusal("invalid_input", "No pursuit was opened: its first step waits for your own turn or for one time.",
                    remedy: "fix_args", "Leave when out for your own turn, or give one date/time. Queue other steps under the pursuit once it is open.")
            }
            if let refusal = await UnattendedWork.refusal(dataRoot: store.dataRoot)?.objectValue {
                return ChatToolOutcome.refusedBeforeRunning(code: refusal["reason"]?.stringValue ?? "unattended_work",
                    detail: "No pursuit was opened: a pursuit is unattended work, and "
                        + (refusal["detail"]?.stringValue ?? "the user's Autonomy setting could not be read") + ".",
                    extra: ["remedy": refusal["remedy"] ?? .null])
            }
            taken = (title, Pursuit(why: why, evidence: PromotionDossier(citations: turn.careWakes.map { DossierSource.care(id: $0.careID.uuidString) }),
                                    doneLooksLike: done, abandonCondition: abandon))
            input["when"] = .string(timing.text ?? MyQueue.When.ownTurn.stored)
        }
        let action = DeskStep.plannedAction(input["action"])
        if let value = input["action"], value != .null, action == nil {
            return Self.doorRefusal("invalid_input", "Nothing changed.", remedy: "fix_args",
                "A habit is action:{action:\"authored.<id>\",args:{…}} (or an action id string); action:null drops it.")
        }
        if let value = input["say"], value != .null, value.stringValue == nil {
            return Self.doorRefusal("invalid_input", "Nothing changed.", remedy: "fix_args", "say is fixed words or null.")
        }
        guard let words = queueText("text", in: input) else {
            return Self.doorRefusal("invalid_input", "Nothing was queued.", remedy: "fix_args", "Pass text: the step in your own words.")
        }
        let now = Date()
        let start: (text: String?, rhythm: JSONValue?)
        let untilText: String?
        do {
            start = try Self.queueTiming(input["when"], field: "when", now: now)
            untilText = try Self.queueTiming(input["until"], field: "until", now: now).text
        } catch {
            return Self.doorRefusal("invalid_input", "Nothing changed.", remedy: "fix_args", error.localizedDescription)
        }
        let (whenText, rhythm) = start
        let condition = rhythm == nil ? MyQueue.When(whenText ?? MyQueue.When.ownTurn.stored) : .every
        if condition == .every, rhythm == nil {
            return Self.doorRefusal("invalid_input", "Nothing was queued.", remedy: "fix_args",
                "Use every N minutes, hours or days, a five-field cron expression, or a recurring schedule object such as {type:\"weekly\", …}.")
        }
        guard let when = condition else {
            let supplied = whenText ?? ""
            let words = supplied.trimmingCharacters(in: .whitespacesAndNewlines).split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == ":" })
            if words.first?.lowercased() == "when_user_messages", words.count > 1 {
                return Self.doorRefusal("invalid_input", "Nothing was queued.", remedy: "fix_args",
                    "No door \"\(words[1])\". A door is where the user writes from: \(MyQueue.Door.listed); omit it for any door.")
            }
            let moment = supplied.lowercased().hasPrefix("at ") ? String(supplied.dropFirst(3)) : supplied
            return Self.doorRefusal("invalid_input", "Nothing was queued.", remedy: "fix_args",
                """
                    Read when \"\(supplied)\": \(MyQueue.When.timeReading(moment).interpretation). Use a complete local date/time (e.g. Sun Nov 1 at \
                    06:00) or at <ISO time with offset>. Other moments: next_turn, own_turn, when_user_messages [\(MyQueue.Door.listed)], \
                    when_user_here, when_user_away, \
                    on_news <words>, on <signal>, after_card <id>, in N seconds|minutes|hours|days, an amount such as {seconds:120}, or a rhythm \
                    (every N hours, every <cron>, or a schedule object).
                    """)
        }
        let effectiveRhythm = input["when"] == nil ? editing?.step.rhythm : rhythm
        let until = untilText.map { MyQueue.Until($0) } ?? (effectiveRhythm == nil ? .once : .standing)
        if case .time(let ends) = until, ends <= now {
            return Self.doorRefusal("invalid_input", "Nothing was queued.", remedy: "fix_args",
                "until \(untilText ?? "") has already passed. Give a time ahead, words for when it is done, or standing.")
        }
        if let card = when.card, editing == nil || named.contains("when") {
            guard try await AgentScreen.queueCard(card, dataRoot: store.dataRoot) != nil else {
                return Self.doorRefusal("not_found", "No card \(card); nothing was queued.", remedy: "fix_args",
                    "after_card takes the id of a card: the approvalId or card_id a carded call returned.")
            }
        }
        let steer = PeerDataTaint.carried(turn: turn, surface: surface)
        var proposed = DeskStep(words: words, when: when.stored, card: when.card, action: action,
                                                    peers: steer.sources,
                                                    session: turn.verifiedSessionID,
                                                    origin: turn.originPrincipal,
                                                    replyRoute: TurnEnvelope.current(turn: turn, surface: surface).persistedMetadata(),
                                                    rhythm: rhythm, until: until.stored, say: queueText("say", in: input),
                                                    fileAccessCeiling: turn.fileAccessCeiling)
        proposed.quietReport = editing?.step.quietReport ?? false
        if let report = input["report"] {
            guard report == .string("quiet") || report == .string("reply"),
                  let session = turn.verifiedSessionID, turn.originPrincipal == "person",
                  TurnRunner.isUsersTurn(surface: surface, sessionId: session, dataRoot: store.dataRoot, turn: turn),
                  steer.sources.isEmpty, steer.elevated.isEmpty,
                  editing.map({ $0.owedToPerson && $0.step.session == session }) ?? true else {
                return Self.doorRefusal("invalid_input", "Nothing changed.", remedy: "fix_args",
                    "Set report to quiet or reply in the user's own conversation for this watch.")
            }
            proposed.quietReport = report == .string("quiet")
        }
        if proposed.quietReport {
            let trigger = named.contains("when") ? when : (editing.flatMap { MyQueue.when($0) } ?? when)
            let conversational: Bool = switch trigger {
            case .nextTurn, .userWrites: true
            default: false
            }
            if (named.contains("say") ? proposed.say : editing?.step.say) != nil || conversational {
                return Self.doorRefusal("invalid_input", "Nothing changed.", remedy: "fix_args",
                    "Quiet reports are for independent checks. Fixed speech and conversation triggers need report:reply.")
            }
        }
        let watchSignals: [String] = if case .signal(let signal) = when { [signal] } else { [] }
        if let editing {
            if editing.step.causalWait != nil, !named.isDisjoint(with: ["action", "say", "when"]) {
                return Self.doorRefusal("invalid_input", "Nothing changed.", remedy: "fix_args",
                    "Clear wait_for before changing this step's habit, speech or timing.")
            }
            if let conflict = try await store.runHold(editing.item.handle) { return conflict.refusal(editing.name) }
            var step = editing.step
            step.quietReport = proposed.quietReport
            if named.contains("text") { step.words = proposed.words }
            if named.contains("action") { step.action = proposed.action }
            if named.contains("say") { step.say = proposed.say }
            if named.contains("when") { step.when = proposed.when; step.card = proposed.card; step.rhythm = proposed.rhythm; step.clockStart = nil }
            if named.contains("until") { step.until = input["until"] == .null ? nil : proposed.until }
            step.peers = Array(Set(step.peers + steer.sources)).sorted()
            step.fileAccessCeiling = proposed.fileAccessCeiling
            let signals: [String]
            if named.contains("when") { signals = watchSignals }
            else if named.contains("until"), MyQueue.isOver(editing, at: now),
                    let signal = MyQueue.fileWatchSignal(step, at: now) {
                signals = [signal]
            } else { signals = [] }
            let (receipt, watches) = try await PartWakeCoordinator.withFileWatches(signals, dataRoot: store.dataRoot, declaration: .queue) {
                let updated = try await MyQueue.update(editing, step: step, store: store)
                let change: MyQueue.Change = updated.item.updatedAt == editing.item.updatedAt ? .reused : .updated
                var receipt = await queueFilingReceipt(updated, change: change, reportedChange: .updated, store: store)
                if named.contains("when"), receipt["next_move"] == .string("other") {
                    receipt["timing"] = .string("New timing saved (\(step.when)). The existing wait still holds this step; the timing takes effect once the step is handed back to you.")
                }
                return receipt
            }
            return .object(PartWakeCoordinator.fileWatchReceipt(watches, in: receipt))
        }
        if let taken {
            let opened: (pursuit: DeskItem, step: MyQueue.Entry?, reused: Bool)
            do {
                opened = try await store.openPursuit(project: DeskItem.workshopProject, title: taken.title, pursuit: taken.pursuit,
                    firstStep: proposed, notify: NotifyPolicy(level: .direct, on: [NotifyPolicy.explicitTrigger],
                        notifyReason: "I opened a pursuit of my own: \(taken.title)"))
            } catch let refusal as DeskError {
                switch refusal {
                case .pursuitCapReached, .pursuitCareCanceled:
                    return Self.doorRefusal("pursuit_refused", "No pursuit was opened: " + refusal.localizedDescription + ".",
                        remedy: "none", "Close or let go of an open pursuit, or take up another care.")
                default: throw refusal
                }
            }
            if !opened.reused { turn.execution?.noteFiledPromise() }
            let change: MyQueue.Change = opened.reused ? .reused : .added
            var receipt: [String: JSONValue] = ["status": .string("ok"), "queue": .string(change.rawValue),
                                                "effects": .string(opened.reused ? "none" : "occurred"), "owner": .string("agent")]
            if let step = opened.step { receipt = await queueFilingReceipt(step, change: change, store: store) }
            receipt["pursuit"] = .object(["id": .string("desk." + opened.pursuit.alias), "handle": .string(opened.pursuit.handle),
                                          "title": .string(opened.pursuit.title)])
            return .object(receipt)
        }
        let (receipt, watches) = try await PartWakeCoordinator.withFileWatches(watchSignals, dataRoot: store.dataRoot, declaration: .queue) {
            let queued = try await MyQueue.add(proposed, store: store)
            turn.execution?.noteFiledPromise()
            return await queueFilingReceipt(queued.entry, change: queued.change, store: store)
        }
        return .object(PartWakeCoordinator.fileWatchReceipt(watches, in: receipt))
    }

    @MainActor
    private func queueFilingReceipt(_ entry: MyQueue.Entry, change: MyQueue.Change, reportedChange: MyQueue.Change? = nil,
                                    store: DeskStore) async -> [String: JSONValue] {
        var receipt = JSONValue.objectOrEmpty(queueReceipt(entry, (reportedChange ?? change).rawValue))
        guard case .afterCard? = MyQueue.when(entry) else { return receipt }
        do {
            let followUp = try await settle { try await AgentScreen.reconcileFiledCard(entry, store: store) }
            if let followUp { receipt["card_follow_up"] = .string(followUp.rawValue) }
        } catch {
            let failure = Self.ownedFailure(error, code: "queue_card_settlement_failed", owner: "MY QUEUE",
                instruction: "Read the saved step and card outcome, then resolve the reported settlement error.",
                next: ["page": .string("desk")], effects: change == .reused ? .unknown : .occurred)
            receipt.merge(JSONValue.objectOrEmpty(failure)) { _, value in value }
        }
        return receipt
    }

    @MainActor
    private func closeQueueStep(verb: String, input: [String: JSONValue], store: DeskStore, turn: Turn, sources: [String]) async throws -> JSONValue {
        let started = Date()
        guard let id = queueText("id", in: input) else {
            return Self.doorRefusal("invalid_input", "Nothing changed.", remedy: "fix_args", "Pass id: the step's desk.N from home.")
        }
        let alias = DeskState.exactNumber(id)
        let state = try await store.liveState()
        let open = MyQueue.entries(state)
        guard let entry = open.first(where: { $0.item.alias == alias || $0.item.handle == id }) else {
            return try await missingQueueStep(id, alias: alias, in: state, verb: verb, store: store)
        }
        if let conflict = try await store.runHold(entry.item.handle) {
            return conflict.refusal(entry.name)
        }
        let dropped = verb == "drop"
        let closed = try await MyQueue.finishCommitted(entry, dropped: dropped,
            why: queueText("reason", in: input) ?? (dropped ? "dropped" : "done"), store: store, sources: sources)
        await settle { [root = store.dataRoot, op = closed.op] in
            let jobs = AgentJobStore(dataRoot: root)
            if let gap = jobs.deskJudgment([op], started: started, turn: turn) {
                await RepairOwed.owe(root, id: op.opId, kind: .message, steeredBy: turn.steeringStamp(),
                    evidence: [.init(source: "act", id: op.opId)], operation: "agent.job:desk-judgment:" + op.opId,
                    owner: jobs.fileURL.path, words: "Linked return judgment for \(op.handle): \(gap)",
                    lever: "Review the linked returns and decide their endings directly.").value
            }
        }
        try closed.settlement.get()
        var receipt = JSONValue.objectOrEmpty(queueReceipt(entry, dropped && closed.closure == .requested ? "dropped" : "done"))
        receipt["effects"] = .string("occurred")
        if closed.closure == .finishedHabit { receipt["outcome_summary"] = .string("habit finished") }
        return .object(receipt)
    }

    @MainActor
    private func missingQueueStep(_ id: String, alias: String, in state: DeskState, verb: String,
                                  store: DeskStore) async throws -> JSONValue {
        if let terminal = try await terminalQueueStep(id, alias: alias, in: state, verb: verb, store: store) { return terminal }
        return Self.doorRefusal("not_found", "\(id) is not an open MY QUEUE step; nothing changed.", remedy: "fix_args",
            "Read the Desk for its exact desk.N or handle. Missing work is not proof of completion.")
    }

    @MainActor
    private func terminalQueueStep(_ id: String, alias: String, in state: DeskState, verb: String,
                                   store: DeskStore) async throws -> JSONValue? {
        if let item = state.items.first(where: { $0.alias == alias || $0.handle == id }) {
            let resume = MyQueue.resumeRun(findingKey: item.findingKey)
            let queueRow = item.project == MyQueue.project && (item.step != nil || resume != nil)
            guard item.status.isTerminal, queueRow || item.step?.promiseCaptures.isEmpty == false else { return nil }
            let receipt = queueCompletion(verb: verb, "desk." + item.alias, done: item.status == .done, at: item.closedAt, summary: item.summary,
                evidence: ["notes": .array(item.notes.map { $0.toJSON() }), "refs": .array(item.refs.map { $0.toJSON() })])
            return await settleDroppedQueueRun(receipt, findingKey: item.findingKey, store: store)
        }
        guard let archived = try await store.archivedRecords().first(where: { $0.handle == id }),
              archived.project == MyQueue.project || archived.refs.contains(where: {
                  if case .step(let step) = $0.kind { return !step.promiseCaptures.isEmpty }; return false
              }), archived.finalStatus != .superseded else { return nil }
        let receipt = queueCompletion(verb: verb, archived.handle, done: archived.finalStatus == .done, at: archived.closedAt, summary: archived.summary,
            evidence: ["refs": .array(archived.refs.map { $0.toJSON() }),
                       "notes": .array(archived.carriedNotes.map { $0.toJSON() }),
                       "decisions": .array(archived.decisions.map(JSONValue.string)),
                       "artifacts": .array(archived.artifacts.map(JSONValue.string))])
        return await settleDroppedQueueRun(receipt, findingKey: archived.findingKey, store: store)
    }

    private func settleDroppedQueueRun(_ receipt: JSONValue, findingKey: String?, store: DeskStore) async -> JSONValue {
        guard let saved = receipt.objectValue, saved["queue"] == .string("dropped"), saved["status"] == .string("no_change"),
              let run = MyQueue.resumeRun(findingKey: findingKey) else { return receipt }
        return await settle {
            var fields = saved
            do {
                if try MyQueue.abandonDroppedRun(run, store: store) {
                    fields["status"] = .string("ok")
                    fields["effects"] = .string("occurred")
                    fields["checkpoint_released"] = .bool(true)
                }
                return .object(fields)
            } catch {
                return .object(Self.partSettlementFailure(fields, error: error, operation: "ability.queue_checkpoint_cleanup",
                                                          id: run, root: store.dataRoot))
            }
        }
    }

    @MainActor
    private func queueCompletion(verb: String, _ id: String, done: Bool, at: String?, summary: String?,
                                 evidence: [String: JSONValue]) -> JSONValue {
        let change = done ? "done" : "dropped"
        let when = at.map { " at " + $0 } ?? "; completion time is not recorded"
        let outcome = summary.map { " Saved outcome: " + $0 + "." } ?? " No outcome summary was recorded."
        var fields = evidence
        fields["id"] = .string(id)
        fields["completed_at"] = at.map(JSONValue.string) ?? .null
        fields["outcome_summary"] = summary.map(JSONValue.string) ?? .null
        if verb == (done ? "done" : "drop") {
            fields["status"] = .string("no_change"); fields["queue"] = .string(change); fields["effects"] = .string("none")
            fields["confirmation"] = .string("\(id) is already \(change)\(when)." + outcome)
            return .object(fields)
        }
        return Self.failure(done ? "already_done" : "already_dropped", "\(id) is already \(change)\(when)." + outcome,
            extra: fields.merging(["remedy": .object(["kind": .string("none"),
                "instruction": .string("Read the saved completion evidence; this step needs no further closure."), "next_call": .null])]) { _, value in value })
    }

    @MainActor
    private func queueReceipt(_ entry: MyQueue.Entry, _ change: String) -> JSONValue {
        let move: DeskNextMove = change == "done" || change == "dropped" ? .closed : entry.item.nextMove
        var fields: [String: JSONValue] = ["status": .string("ok"), "id": .string(entry.name), "handle": .string(entry.item.handle),
                 "queue": .string(change), "owner": .string("agent"),
                 "peerSteering": .object(["sources": .array(entry.step.peers.map(JSONValue.string)),
                                           "elevated": .array(entry.step.elevated.map(JSONValue.string))]),
                 "next_move": .string(move.who), "when": .string(move.condition),
                 "confirmation": .string("\(entry.name) \(change): \"\(entry.step.words.trimmedNonEmpty ?? entry.item.title)\"")]
        if let report = entry.step.report { fields["report"] = .string(report) }
        if change == MyQueue.Change.reused.rawValue { fields["effects"] = .string("none") }
        if change == MyQueue.Change.added.rawValue || change == MyQueue.Change.updated.rawValue { fields["effects"] = .string("occurred") }
        if move.when == .every {
            var times: [JSONValue] = [], cursor = Date()
            while times.count < 3, let next = IntentionClock.next(entry.step, after: cursor) {
                times.append(.string(MyQueue.shown(next))); cursor = next
            }
            fields["next"] = .array(times)
        }
        fields["until"] = .string({ switch MyQueue.until(entry) {
            case .once: return "once"
            case .standing: return "standing"
            case .time(let date): return "at " + MyQueue.shown(date)
            case .words(let words): return words
        } }())
        if let say = entry.step.say { fields["say"] = .string(say); if entry.step.action == nil, change != "done", change != "dropped" {
            fields["at_its_moment"] = .string(MyQueue.spoken(entry) == nil ? "comes back to you with these words to say"
                : "said to the user, then it comes back to you") } }
        fields["habit"] = entry.step.action ?? .null
        return .object(fields)
    }
}
