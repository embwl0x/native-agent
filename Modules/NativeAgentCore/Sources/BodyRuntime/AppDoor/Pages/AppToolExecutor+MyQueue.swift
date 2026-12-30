import MacNerves
import MindCore
import DeskCore
import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AppToolExecutor+MyQueue.swift` | `runMyQueue`; Exact-id intentions, watch reporting, schedules, habits and closure receipts, with the saved Make choice and any marking failure |

extension AppToolExecutor {
    static func relativeSeconds(_ text: String) -> TimeInterval? {
        length(text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines).replacing(/^(?:in|after)\s+|\s+(?:from now|later)$/, with: ""))
    }

    static func lookBack(_ text: String) -> TimeInterval? {
        length(text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines).replacing(/^(?:the\s+)?(?:last|past)\s+|\s+ago$/, with: ""))
            .flatMap { $0 > 0 ? $0 : nil }
    }

    private static func length(_ text: String) -> TimeInterval? {
        var rest = text[...]
        guard !rest.isEmpty else { return nil }
        var total = 0.0
        while !rest.isEmpty {
            guard let part = rest.prefixMatch(of: /(-?\d+(?:\.\d+)?|an?(?=\s))\s*(seconds?|secs?|s|minutes?|mins?|m|hours?|hrs?|h|days?|d|weeks?|w)(?![a-z])\s*(?:,|and\s)?\s*/),
                  let unit = ["s": 1.0, "m": 60, "h": 3600, "d": 86400, "w": 604800][String(part.2.prefix(1))] else { return nil }
            total += (Double(part.1) ?? 1) * unit
            rest = rest[part.range.upperBound...]
        }
        return total
    }

    static func queueTiming(_ raw: JSONValue?, field: String, now: Date) throws -> (text: String?, rhythm: JSONValue?) {
        guard let raw, raw != .null else { return (nil, nil) }
        func invalid(_ words: String) -> ToolFailureError { ToolFailureError("\(field): \(words)", argumentPath: "$.\(field)", effects: .none) }
        func dateWord(_ text: String) -> Date? {
            NativeTimestampFormat.dateWordWindow(text, now: now)?.start
        }
        func relative(_ seconds: Double) throws -> String {
            let epoch = (now.timeIntervalSince1970 + seconds).rounded(.up)
            if seconds <= 0 { throw invalid("That moment has already passed.") }
            guard seconds > 0, (try? SchedulerJobNormalizer.checkedEpoch(epoch)) != nil else {
                throw invalid("Use a positive amount within the supported calendar range.")
            }
            return MyQueue.When.at(Date(timeIntervalSince1970: epoch)).stored
        }
        if case .object(let fields) = raw {
            let kind = try SchedulerJobNormalizer.admittedKind(fields, field: field)
            if kind.map(SchedulerJobNormalizer.rhythmKinds.contains) ?? (fields["cron"] != nil || fields["expression"] != nil) {
                guard field == "when", let rhythm = try SchedulerJobNormalizer.rhythm(raw) else {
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
                guard let unit = units[key], let count = value.scalarText.flatMap(Double.init), count.isFinite else {
                    throw invalid("Expected a relative amount in seconds, minutes, hours or days.")
                }
                if count < 0 { throw invalid("A duration from now cannot run into the past.") }
                total += count * unit
            }
            return (try relative(total), nil)
        }
        guard let text = field == "when" ? raw.scalarText : raw.stringValue else { throw invalid("Supply timing as text or an object.") }
        let dateText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let word = dateText.lowercased().hasPrefix("at ") ? String(dateText.dropFirst(3)) : dateText
        if let date = dateWord(word) { return (MyQueue.When.at(date).stored, nil) }
        if let seconds = relativeSeconds(text) { return (try relative(seconds), nil) }
        return (text.trimmedNonEmpty, field == "when" ? try SchedulerJobNormalizer.rhythm(raw) : nil)
    }

    private enum EndEdit {
        case keep, reset, set(MyQueue.Until)

        func apply(to step: inout DeskStep) {
            switch self {
            case .keep: break
            case .reset: step.until = (step.rhythm == nil ? MyQueue.Until.once : .standing).stored
            case .set(let end): step.until = end.stored
            }
        }
    }

    @MainActor
    func runMyQueue(verb: String, input: [String: JSONValue], surface: String, turn: Turn, checking: Bool = false) async -> JSONValue {
        let store = DeskStore(dataRoot: quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot())
        let named = Set(input.keys).subtracting(["verb", "__session_id", "__sense_address"])
        do {
            if verb == "add" || verb == "update" {
                return try await addOrUpdateQueueStep(verb: verb, input: input, named: named, surface: surface, turn: turn, store: store, checking: checking)
            }
            return try await dropQueueStep(input: input, store: store, turn: turn,
                                           sources: turn.steeringStamp(sources: PeerDataTaint.carried(turn: turn, surface: surface).sources))
        } catch let refusal as QueueRefusal {
            return refusal.answer
        } catch let error as ToolFailureError where error.effects == .none {
            return ChatToolOutcome.failure(error: error, tool: "app")
        } catch let conflict as DeskHoldConflict {
            return conflict.refusal()
        } catch let error as MyQueue.RunCleanupFailure {
            let kept = (try? queueReceipt(error.entry, error.dropped ? "dropped" : "done", move: .closed).answer(status: "ok"))?.objectValue ?? [:]
            return .object(Self.partSettlementFailure(kept,
                error: error.underlying, operation: "ability.queue_checkpoint_cleanup",
                id: error.runID, root: store.dataRoot))
        } catch is MyQueue.Superseded {
            do {
                let state = try await store.liveState()
                if let id = queueText("id", in: input) {
                    if let terminal = try await terminalQueueStep(id, item: state.exactItem(id), verb: verb, store: store) { return terminal }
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

    static func wouldWait(_ words: String) -> JSONValue {
        .object(["status": .string("would"), "detail": .string("The wait would be: " + words + ".")])
    }

    private static func wouldWait(_ moment: DeskWaitReading.Moment, now: Date) -> JSONValue {
        guard moment.when != .ownTurn else { return .null }
        let next = moment.rhythm.flatMap { SchedulerJobNormalizer.nextOccurrence($0, after: now) }
        return DeskNextMove.event(.moment(moment.when)).comesBack(next: next, at: now, handoff: { $0 }).map(wouldWait) ?? .null
    }

    static func queueRefusal(_ why: String, _ outcome: String = "Nothing changed.") -> JSONValue {
        doorRefusal("invalid_input", why + " " + outcome, remedy: "fix_args", why)
    }

    @MainActor
    private func queueText(_ key: String, in input: [String: JSONValue]) -> String? {
        input[key]?.scalarText.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    @MainActor
    private func addOrUpdateQueueStep(verb: String, input: [String: JSONValue], named: Set<String>, surface: String,
                                      turn: Turn, store: DeskStore, checking: Bool) async throws -> JSONValue {
        var input = input
        var editing: MyQueue.Entry?
        let now = Date()
        var named = named
        if let until = input["until"], let aim = try Self.endingAim(until, now: now) {
            var fields = input["aim"]?.objectValue ?? [:]
            guard input["aim"] == nil || input["aim"]?.objectValue != nil,
                  let goal = aim.json.objectValue, goal.allSatisfy({ fields[$0.key] == nil || fields[$0.key] == $0.value }) else {
                throw DeskWaitReading.invalid("until", "The two endings disagree, so I need one aim.")
            }
            fields.merge(goal) { old, _ in old }
            input["aim"] = .object(fields)
            named.insert("aim")
            named.remove("until")
            input["until"] = nil
        }
        let parts = ["when", "wait_for"].compactMap { key in input[key].map { (key, $0) } }
        if verb == "update" {
            guard let id = queueText("id", in: input) else {
                return Self.queueRefusal("Pass id: the step's desk.N.")
            }
            let item = try await store.liveState().exactItem(id)
            if named == ["id", "wait_for"], item.flatMap(MyQueue.entry) == nil {
                let moment = try await DeskWaitReading.moment(parts, now: now, store: store, turn: turn)
                guard moment.wait != nil || input["wait_for"] == .null else { throw DeskWaitReading.refusal("wait_for") }
                return try await fileQueueWait(moment.wait, on: id, checking: item, surface: surface, turn: turn, store: store, previewing: checking)
            }
            guard let entry = item.flatMap(MyQueue.entry) else {
                return try await missingQueueStep(id, item: item, verb: verb, store: store)
            }
            editing = entry
            if queueText("text", in: input) == nil { input["text"] = .string(entry.step.words) }
            if input["say"] == nil { input["say"] = entry.step.say.map(JSONValue.string) ?? .null }
            if input["action"] == nil { input["action"] = entry.step.action ?? .null }
        }
        let scheduled = input["say"]?.nonblankString != nil || DeskStep.plannedAction(input["action"]) != nil
        let watch = input["action"]?.objectValue?["watch"] != nil
        let moment = try await DeskWaitReading.moment(parts, now: now, store: store, turn: turn, scheduled: scheduled, watch: watch)
        if input["wait_for"] != nil, input["wait_for"] != .null, moment.wait == nil { named.insert("when") }
        if moment.wait != nil { named.insert("wait_for") }
        if named.contains("when"), editing?.step.declaredWait != nil { named.insert("wait_for") }
        let taken = try await queuePursuit(verb, input: &input, moment: moment, turn: turn, store: store)
        let draft = try await queueProposal(input, named: named, editing: editing, moment: moment,
            surface: surface, turn: turn, store: store, now: now)
        var proposed = draft.step
        if named.contains("needs") {
            guard let audience = QueueSourceTime.Audience(turn, root: store.dataRoot), audience.sees(proposed),
                  editing.map({ audience.sees($0.step) }) != false else {
                return Self.queueRefusal("I can take needs in the user’s own conversation.")
            }
        }
        if let raw = input["needs"], raw != .null {
            let declaration = DeskRoom.Declaration(raw)
            guard declaration != nil || DeskRoom.Declaration.exceedsBound(raw) else { return Self.queueRefusal(DeskRoom.form) }
            proposed.needs = raw
            if let declaration {
                do { proposed.needSources = try await QueueSourceTime.sources(declaration, root: store.dataRoot) }
                catch is CancellationError { throw CancellationError() }
                catch { proposed.needSourceIssue = error.localizedDescription }
            }
        }
        let end = draft.end
        if let editing {
            return try await editQueueStep(editing, proposed: proposed, end: end, named: named, wait: moment.wait,
                now: now, surface: surface, turn: turn, store: store, previewing: checking)
        }
        end.apply(to: &proposed)
        try Self.checkEnd(proposed, wait: moment.wait)
        if let refusal = OwnWork.filingRefusal(proposed) { return refusal }
        if checking {
            if let wait = moment.wait {
                try await MyQueue.checkCausalWait(wait, on: nil, fileAccess: turn.fileAccessCeiling, turn: turn.id, store: store, edit: proposed)
                return Self.wouldWait(wait.trigger.words)
            }
            return Self.wouldWait(moment, now: now)
        }
        if let taken {
            proposed.declaredWait = moment.wait
            let firstStep = proposed
            let opened: (pursuit: DeskItem, filing: MyQueue.Filing?)
            let watches: Result<[JSONValue], SenseFailure>
            do {
                (opened, watches) = try await PartWakeCoordinator.withFileWatches(Array(MyQueue.signals(firstStep, at: now)),
                    dataRoot: store.dataRoot, declaration: .queue, isDeclared: { $0.filing?.change == .added }) {
                    try await store.openPursuit(project: DeskItem.workshopProject, title: taken.title, pursuit: taken.pursuit, firstStep: firstStep)
                }
            } catch let refusal as DeskError {
                guard case .pursuitCareCanceled = refusal else { throw refusal }
                return Self.doorRefusal("pursuit_refused", "No pursuit was opened: " + refusal.localizedDescription + ".",
                    remedy: "none", "Take up another care.")
            }
            let pursuit = QueueReceipt.Pursuit(id: "desk." + opened.pursuit.alias, handle: opened.pursuit.handle, title: opened.pursuit.title)
            let reused: String? = proposed.causalWait == nil ? nil
                : "I kept the existing pursuit's timing. To change it, use queue.update with id \(pursuit.id) and wait_for."
            guard let filing = opened.filing else {
                return .object(try Self.queueFields(QueueReceipt(queue: MyQueue.Change.reused.rawValue, timing: reused, pursuit: pursuit)))
            }
            if filing.change == .added { turn.execution?.noteFiledPromise() }
            let receipt = try await queueFilingReceipt(filing, turn: turn, store: store) {
                $0.pursuit = pursuit
                if filing.change == .reused { $0.timing = reused }
            }
            return .object(PartWakeCoordinator.fileWatchReceipt(watches, in: receipt))
        }
        if let wait = moment.wait {
            return try await fileQueueWait(wait, on: nil, checking: nil, edit: proposed, surface: surface, turn: turn, store: store)
        }
        let signals = Array(MyQueue.signals(proposed, at: now))
        let (receipt, watches) = try await PartWakeCoordinator.withFileWatches(signals, dataRoot: store.dataRoot, declaration: .queue) {
            let queued = try await MyQueue.add(proposed, store: store)
            turn.execution?.noteFiledPromise()
            return try await queueFilingReceipt(queued, turn: turn, store: store)
        }
        return .object(PartWakeCoordinator.fileWatchReceipt(watches, in: receipt))
    }

    struct QueueRefusal: Error {
        let answer: JSONValue
    }

    @MainActor
    private func queuePursuit(_ verb: String, input: inout [String: JSONValue], moment: DeskWaitReading.Moment, turn: Turn, store: DeskStore) async throws
        -> (title: String, pursuit: Pursuit)? {
        var taken: (title: String, pursuit: Pursuit)?
        if verb == "add", let raw = input["pursuit"], raw != .null {
            let fields = raw.objectValue ?? [:]
            guard let title = fields["title"]?.stringValue?.trimmedNonEmpty, let why = fields["why"]?.stringValue?.trimmedNonEmpty,
                  let aim = DeskAim(input["aim"]) else {
                let given = input["aim"]?.objectValue ?? [:]
                let needed = [("pursuit.title", fields["title"]), ("pursuit.why", fields["why"]), ("aim.met", given["met"])]
                let missing = needed.first { $0.1?.nonblankString == nil }?.0 ?? "aim"
                let words = missing == "aim.met" ? "What would finish this pursuit?" : "I need \(missing) in words."
                throw QueueRefusal(answer: Self.failure("invalid_input", words, extra: ["argument_path": .string("args." + missing)]))
            }
            input["aim"] = nil
            guard MindStream.boundThoughtID(turn) != nil, !turn.careWakes.isEmpty else {
                throw QueueRefusal(answer: Self.doorRefusal("not_a_care_thought",
                    "No pursuit was opened: a pursuit opens only from your own thought about that care, and this turn is not one.",
                    remedy: "none", "Take the care up when a thought about it comes."))
            }
            guard !turn.untrustedSteering else {
                throw QueueRefusal(answer: Self.doorRefusal("steered_thought",
                    "No pursuit was opened: this thought holds the words of an agent the user has not trusted.",
                    remedy: "none", "Take the care up from a thought of your own that holds none."))
            }
            guard moment.rhythm == nil else {
                throw DeskWaitReading.invalid("when", "A pursuit starts with a step, so I need a single moment or a cause.")
            }
            if let refusal = await UnattendedWork.refusal(dataRoot: store.dataRoot)?.objectValue {
                throw QueueRefusal(answer: ChatToolOutcome.refusedBeforeRunning(code: refusal["reason"]?.stringValue ?? "unattended_work",
                    detail: "No pursuit was opened: a pursuit is unattended work, and "
                        + (refusal["detail"]?.stringValue ?? "the user's Autonomy setting could not be read") + ".",
                    extra: ["remedy": refusal["remedy"] ?? .null]))
            }
            taken = (title, Pursuit(why: why, evidence: PromotionDossier(citations: turn.careWakes.map { DossierSource.care(id: $0.careID.uuidString) }),
                                    aim: aim))
        }
        return taken
    }

    @MainActor
    private func queueProposal(_ input: [String: JSONValue], named: Set<String>, editing: MyQueue.Entry?, moment: DeskWaitReading.Moment,
                               surface: String, turn: Turn, store: DeskStore, now: Date) async throws -> (step: DeskStep, end: EndEdit) {
        var action = DeskStep.plannedAction(input["action"])
        if let value = input["action"], value != .null, action == nil {
            throw QueueRefusal(answer: Self.queueRefusal(
                "A habit is action:{action:\"authored.<id>\",args:{…}} (or an action id string). Use watch:[fields] on a read or watch:{reads,code}. action:null drops it."))
        }
        if let value = input["say"], value != .null, value.stringValue == nil {
            throw QueueRefusal(answer: Self.queueRefusal("say is fixed words or null."))
        }
        if let value = input["aim"], value != .null, DeskAim(value) == nil {
            throw QueueRefusal(answer: Self.queueRefusal(
                "aim is {met, against, unless}: met is what the user would call finished, in their words; the other two may be left out."))
        }
        let best: DeskChoice? = input["best"].flatMap { value -> DeskChoice? in value.stringValue.map { $0.trimmedNonEmpty.map(DeskChoice.words) } ?? DeskChoice(value) }
        if let refusal = Self.choiceRefusal(best, given: input["best"], dataRoot: store.dataRoot) { throw QueueRefusal(answer: refusal) }
        guard let words = queueText("text", in: input) else {
            throw QueueRefusal(answer: Self.failure("invalid_input", "What step should I take?", extra: ["argument_path": .string("args.text")]))
        }
        let when = moment.when, rhythm = moment.rhythm
        let end = try queueEnding(input, named: named, editing: editing, now: now)
        if case .userWrites(let about?) = when, DeskWaitRow.userBinding(about) != nil, let row = when.row {
            _ = try await DeskWaitReading.checked(.row(row), field: "when", dataRoot: store.dataRoot, turn: turn)
        }
        let timing = named.contains("when") ? when : (editing.flatMap { MyQueue.When($0.step.when, card: $0.step.card) } ?? when)
        if case .signal(let signal) = timing { try checkSignal(signal, watching: action?.objectValue?["watch"] != nil) }
        if let call = action?.objectValue, call["watch"] != nil {
            if call["news"] == .bool(true), queueText("say", in: input) != nil {
                throw QueueRefusal(answer: Self.queueRefusal("Choose news for my next turn or say for fixed words."))
            }
            switch timing {
            case .every, .signal: break
            default: throw QueueRefusal(answer: Self.queueRefusal("A watch needs a rhythm or on <signal>."))
            }
            do { action = try await watchedAction(call, binding: named.contains("action"), store: store, turn: turn, surface: surface) }
            catch let refusal as QueueRefusal { throw refusal }
            catch { throw QueueRefusal(answer: Self.queueRefusal(error.localizedDescription)) }
        }
        if let card = when.card, editing == nil || named.contains("when") {
            guard try await AgentScreen.queueCard(card, dataRoot: store.dataRoot) != nil else {
                throw QueueRefusal(answer: Self.doorRefusal("not_found", "No card \(card); nothing was queued.", remedy: "fix_args",
                    "after_card takes the id of a card: the approvalId or card_id a carded call returned."))
            }
        }
        let steer = PeerDataTaint.carried(turn: turn, surface: surface)
        var proposed = DeskStep(words: words, when: when.stored, card: when.card, action: action,
                                                    peers: steer.sources, elevated: steer.elevated,
                                                    session: turn.verifiedSessionID,
                                                    origin: turn.originPrincipal,
                                                    replyRoute: TurnEnvelope.current(turn: turn, surface: surface).persistedMetadata(),
                                                    rhythm: rhythm, aim: DeskAim(input["aim"]), say: queueText("say", in: input),
                                                    fileAccessCeiling: turn.fileAccessCeiling, turn: turn.id)
        if proposed.action != nil || proposed.say != nil {
            let requested = QuietSetting.userOpened(turn)
            if proposed.action != nil { proposed.actionRequested = requested }
            if proposed.say != nil { proposed.sayRequested = requested }
        }
        proposed.sourceTime = moment.source
        proposed.run = turn.run
        proposed.ownWork = turn.ownWork
        proposed.best = best
        return (proposed, end)
    }

    private static func checkEnd(_ step: DeskStep, wait: DeskStep.CausalWait?) throws {
        guard let end = step.ends.endsAt else { return }
        let date: Date
        if let wait {
            guard wait.trigger.choices.allSatisfy({ $0.time != nil }), let first = wait.trigger.time else { return }
            date = first
        } else if case .at(let at)? = MyQueue.When(step.when) { date = at }
        else { return }
        if end <= date { throw DeskWaitReading.invalid("until", "The step ends before it can come back.") }
    }

    static func endingAim(_ value: JSONValue, now: Date) throws -> DeskAim? {
        if let aim = DeskAim(value) { return aim }
        guard let words = value.nonblankString, MyQueue.Until(words) == nil,
              NativeTimestampFormat.dateWordWindow(words, now: now) == nil, relativeSeconds(words) == nil else { return nil }
        let lower = words.lowercased()
        guard lower.range(of: #"^(?:cron\s|(?:in|at|every)\s+[-+.\d]|\d{4}-\d\d-|[0-9]+:)"#, options: .regularExpression) == nil,
              words.contains(where: \.isLetter) else {
            throw DeskWaitReading.invalid("until", "I need one unambiguous ending time.")
        }
        return DeskAim(met: words)
    }

    private func queueEnding(_ input: [String: JSONValue], named: Set<String>, editing: MyQueue.Entry?, now: Date) throws -> EndEdit {
        let end: EndEdit
        do {
            if let text = try Self.queueTiming(input["until"], field: "until", now: now).text {
                guard let until = MyQueue.Until(text) else {
                    throw QueueRefusal(answer: Self.failure("invalid_input", "I need an ending time, once, standing or words for the aim.",
                        extra: ["argument_path": .string("args.until")]))
                }
                if case .time(let ends) = until, ends <= now {
                    throw DeskWaitReading.invalid("until", "That ending has already passed.")
                }
                end = .set(until)
            } else {
                end = editing != nil && !named.contains("until") ? .keep : .reset
            }
        } catch let refusal as QueueRefusal { throw refusal }
        catch let error as ToolFailureError where error.effects == .none {
            throw QueueRefusal(answer: ChatToolOutcome.failure(error: error, tool: "app"))
        } catch {
            throw QueueRefusal(answer: Self.queueRefusal(error.localizedDescription))
        }
        return end
    }

    @MainActor
    private func editQueueStep(_ editing: MyQueue.Entry, proposed: DeskStep, end: EndEdit, named: Set<String>, wait: DeskStep.CausalWait?,
                               now: Date, surface: String, turn: Turn, store: DeskStore, previewing: Bool) async throws -> JSONValue {
        var step = editing.step
        if named.contains("text") { step.words = proposed.words }
        if named.contains("action"), step.action != proposed.action {
            step.action = proposed.action
            step.actionRequested = proposed.actionRequested
        }
        if named.contains("say"), step.say != proposed.say {
            step.say = proposed.say
            step.sayRequested = proposed.sayRequested
        }
        if step.say != nil { step.quietReport = false }
        if named.contains("when") {
            step.when = proposed.when
            step.sourceTime = proposed.sourceTime
            step.card = proposed.card
            step.rhythm = proposed.rhythm
            step.clockStart = nil
        }
        end.apply(to: &step)
        if named.contains("aim") { step.aim = proposed.aim }
        if named.contains("best") { step.best = proposed.best }
        if named.contains("needs") {
            step.needs = proposed.needs
            step.needSources = proposed.needSources
            step.needSourceIssue = proposed.needSourceIssue
            if step.needs != editing.step.needs { step.room = nil }
        }
        step.narrow(peers: proposed.peers, elevated: proposed.elevated, access: turn.fileAccessCeiling)
        if !named.isDisjoint(with: ["wait_for", "when", "until"]) {
            try Self.checkEnd(step, wait: named.contains("wait_for") ? wait : step.declaredWait)
        }
        if named.contains("wait_for"), wait != nil || editing.step.declaredWait != nil || !named.contains("when") {
            return try await fileQueueWait(wait, on: editing.item.handle, checking: editing.item, edit: step,
                                             surface: surface, turn: turn, store: store, previewing: previewing)
        }
        if previewing {
            guard named.contains("when"), let when = MyQueue.When(step.when, card: step.card) else { return .null }
            return Self.wouldWait(DeskWaitReading.Moment(when: when, rhythm: step.rhythm), now: now)
        }
        let check = named.contains("when") || named.contains("action") || named.contains("until") && MyQueue.isOver(editing, at: now)
        let signals = check ? Array(MyQueue.signals(step, at: now)) : []
        let (receipt, watches) = try await PartWakeCoordinator.withFileWatches(signals, dataRoot: store.dataRoot, declaration: .queue) {
            let updated = try await MyQueue.update(editing, step: step, store: store)
            return try await queueFilingReceipt(updated, turn: turn, store: store) { receipt in
                guard updated.change == .updated, named.contains("when"), receipt.nextMove == "other" || receipt.nextMove == "owner" else { return }
                receipt.timing = "New timing saved (\(updated.entry.step.when)). The existing wait still holds this step; the timing takes effect once the step is handed back to you."
            }
        }
        return .object(PartWakeCoordinator.fileWatchReceipt(watches, in: receipt))
    }

    @MainActor
    private func fileQueueWait(_ wait: DeskStep.CausalWait?, on id: String?, checking expected: DeskItem?, edit: DeskStep? = nil,
                                 surface: String, turn: Turn, store: DeskStore, previewing: Bool = false) async throws -> JSONValue {
        if previewing {
            try await MyQueue.checkCausalWait(wait, on: id, fileAccess: turn.fileAccessCeiling, turn: turn.id, store: store, checking: expected, edit: edit)
            return wait.map { Self.wouldWait($0.trigger.words) } ?? .null
        }
        let steer = PeerDataTaint.carried(turn: turn, surface: surface)
        let signals: [String]
        if wait == nil, let entry = expected.flatMap(MyQueue.entry), entry.step.causalWait != nil {
            signals = Array(MyQueue.signals(edit ?? entry.step, at: Date(), clearingWait: true))
        } else { signals = wait?.trigger.signals ?? [] }
        let (receipt, watches) = try await PartWakeCoordinator.withFileWatches(signals, dataRoot: store.dataRoot,
            declaration: .queue) {
            let filing = try await MyQueue.setCausalWait(wait, on: id, peers: steer.sources,
                fileAccess: turn.fileAccessCeiling, turn: turn.id, met: turn.metWaits, store: store, checking: expected, edit: edit)
            if id == nil { turn.execution?.noteFiledPromise() }
            return try await queueFilingReceipt(filing, turn: turn, store: store)
        }
        return .object(PartWakeCoordinator.fileWatchReceipt(watches, in: receipt))
    }

    private static func choiceRefusal(_ best: DeskChoice?, given: JSONValue?, dataRoot: URL) -> JSONValue? {
        guard let given, given != .null, given.stringValue == nil || best != nil else { return nil }
        guard let best else {
            return queueRefusal("best takes words or {ref, version} with a Make ref and positive version. null clears it.")
        }
        do {
            guard case .made(let ref, _) = best, let chosen = try best.standing(in: dataRoot), !chosen.stands else { return nil }
            let versions = try MakeStudio(dataRoot: dataRoot).readMeta(ref)?.all.suffix(20).map { String($0.n) }.joined(separator: ", ")
            let why = versions.map { "\(ref) has no version \(chosen.version). It has \($0)." } ?? "Nothing in Make is called \(ref)."
            return doorRefusal("unknown_version", why, remedy: "fix_args", "Choose a retained version from make.read.")
        } catch {
            return ownedFailure(error, code: "make_unreadable", owner: "Make", instruction: "Read the piece, then choose its version again. Nothing changed.",
                next: ["page": .string("make")], effects: .none)
        }
    }

    @MainActor
    private func filingReceipt(_ filing: MyQueue.Filing) -> QueueReceipt {
        var receipt = queueReceipt(filing.entry, filing.change.rawValue, move: filing.move)
        receipt.makeMarkFailure = filing.makeMarkFailure
        receipt.waitFor = filing.entry.step.causalWait?.trigger.json
        return receipt
    }

    @MainActor
    private func queueFilingReceipt(_ filing: MyQueue.Filing, turn: Turn, store: DeskStore,
                                    telling: (inout QueueReceipt) -> Void = { _ in }) async throws -> [String: JSONValue] {
        let entry = filing.entry
        var receipt = filingReceipt(filing)
        telling(&receipt)
        if entry.step.needs != nil { receipt.room = await QueueSourceTime.report(turn: turn, root: store.dataRoot, filing: entry) }
        guard case .afterCard? = MyQueue.when(entry) else { return try Self.queueFields(receipt) }
        do {
            let followUp = try await settle { try await AgentScreen.reconcileFiledCard(entry, store: store) }
            receipt.cardFollowUp = followUp?.rawValue
        } catch {
            let failure = Self.ownedFailure(error, code: "queue_card_settlement_failed", owner: "MY QUEUE",
                instruction: "Read the saved step and card outcome, then resolve the reported settlement error.",
                next: ["page": .string("desk")], effects: filing.change == .reused ? .unknown : .occurred)
            return try Self.queueFields(receipt).merging(JSONValue.objectOrEmpty(failure)) { _, value in value }
        }
        return try Self.queueFields(receipt)
    }

    @MainActor
    private func dropQueueStep(input: [String: JSONValue], store: DeskStore, turn: Turn, sources: [String]) async throws -> JSONValue {
        let started = Date()
        guard let id = queueText("id", in: input) else {
            return Self.queueRefusal("Pass id: the step's desk.N from home.")
        }
        let item = try await store.liveState().exactItem(id)
        guard let entry = item.flatMap(MyQueue.entry) else {
            return try await missingQueueStep(id, item: item, verb: "drop", store: store)
        }
        let closed = try await MyQueue.finishCommitted(entry, dropped: true, why: queueText("reason", in: input) ?? "dropped", store: store, sources: sources)
        let unjudged = await settle { [root = store.dataRoot, op = closed.op] in
            await AgentJobStore(dataRoot: root).deskJudgment([op], started: started, turn: turn)
        }
        try closed.settlement.get()
        var receipt = queueReceipt(entry, closed.closure == .requested ? "dropped" : "done", move: .closed)
        if closed.closure == .finishedHabit { receipt.outcomeSummary = "habit finished" }
        receipt.linkedReturnsUnjudged = unjudged.map { $0 + " Read the linked returns and decide their endings directly." }
        return try receipt.answer(status: "ok", ["effects": .string("occurred")])
    }

    @MainActor
    private func missingQueueStep(_ id: String, item: DeskItem?, verb: String, store: DeskStore) async throws -> JSONValue {
        if let terminal = try await terminalQueueStep(id, item: item, verb: verb, store: store) { return terminal }
        let why = item.map { "I found desk.\($0.alias) on the Desk outside the open queue." }
            ?? "I found no queue step for \(id)."
        return Self.doorRefusal("not_found", why, remedy: "fix_args",
            item == nil ? "Use the exact id from queue.list. Missing work does not prove completion." : "Read the item with desk.read before changing it.")
    }

    @MainActor
    private func terminalQueueStep(_ id: String, item: DeskItem?, verb: String, store: DeskStore) async throws -> JSONValue? {
        if let item {
            let resume = MyQueue.resumeRun(findingKey: item.findingKey)
            let queueRow = item.isPursuit || item.project == MyQueue.project && (item.step != nil || resume != nil)
            guard item.status.isTerminal, queueRow || item.step?.promiseCaptures.isEmpty == false else { return nil }
            let receipt = try queueCompletion(verb: verb, "desk." + item.alias, done: item.status == .done, at: item.closedAt, summary: item.summary,
                notes: item.notes, refs: item.refs)
            return await settleDroppedQueueRun(receipt, findingKey: item.findingKey, store: store)
        }
        guard let archived = try await store.archivedRecord(id),
              archived.project == MyQueue.project || archived.refs.contains(where: {
                  if case .step(let step) = $0.kind { return !step.promiseCaptures.isEmpty }; return false
              }), archived.finalStatus != .superseded else { return nil }
        let receipt = try queueCompletion(verb: verb, archived.handle, done: archived.finalStatus == .done, at: archived.closedAt,
            summary: archived.summary, notes: archived.carriedNotes, refs: archived.refs, decisions: archived.decisions, artifacts: archived.artifacts)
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
    private func queueCompletion(verb: String, _ id: String, done: Bool, at: String?, summary: String?, notes: [DeskNote], refs: [DeskRef],
                                 decisions: [String]? = nil, artifacts: [String]? = nil) throws -> JSONValue {
        let change = done ? "done" : "dropped"
        let when = at.map { " at " + $0 } ?? "; completion time is not recorded"
        let outcome = summary.map { " Saved outcome: " + $0 + "." } ?? " No outcome summary was recorded."
        let receipt = QueueReceipt(id: id, confirmation: "\(id) is already \(change)\(when)." + outcome, queue: change,
            outcomeSummary: summary, completedAt: at,
            notes: notes.map { DeskNoteEntry(timestamp: $0.ts, text: $0.text, author: $0.author, truncated: false) },
            linkedEvidence: refs.map { DeskLink($0, whole: true) }, decisions: decisions, artifacts: artifacts)
        if !done, verb == "drop" {
            return try receipt.answer(status: "no_change", ["effects": .string("none")])
        }
        var fields = try receipt.fields()
        fields["queue"] = nil
        fields["confirmation"] = nil
        return Self.failure(done ? "already_done" : "already_dropped", "\(id) is already \(change)\(when)." + outcome,
            extra: fields.merging(["remedy": .object(["kind": .string("none"),
                "instruction": .string("Read the saved completion evidence; this step needs no further closure."), "next_call": .null])]) { _, value in value })
    }

    @MainActor
    private func queueReceipt(_ entry: MyQueue.Entry, _ change: String, move: DeskNextMove) -> QueueReceipt {
        let closed = change == "done" || change == "dropped"
        let rest = closed ? nil : OwnWork.rest(entry.item)
        var receipt = QueueReceipt(id: entry.name,
            confirmation: "\(entry.name) \(change): \(entry.step.words.trimmedNonEmpty ?? entry.item.title)", queue: change,
            nextMove: rest == nil ? move.who : "event", when: rest ?? move.condition)
        if !closed, rest == nil, let source = entry.step.following { receipt.timing = source.reason() }
        let until = MyQueue.until(entry)
        if move.when == .every {
            let count = until == .once ? 1 : 3
            var times: [String] = [], cursor = Date()
            while times.count < count, let next = IntentionClock.next(entry.step, after: cursor) {
                times.append(MyQueue.shown(next)); cursor = next
            }
            receipt.next = times
        }
        receipt.until = switch until {
        case .once: "once"
        case .standing: "standing"
        case .time(let date): "at " + MyQueue.shown(date)
        }
        receipt.habit = entry.step.action
        receipt.say = entry.step.say
        if entry.step.declaredWait != nil, !closed, entry.step.action != nil || entry.step.say != nil {
            receipt.atItsMoment = "I’ll review what came before acting or speaking."
        } else if entry.step.watch != nil, !closed {
            let destination = entry.step.keepsNews && entry.step.aim == nil ? "keep news for my next turn" :
                MyQueue.spoken(entry) == nil ? "wake with the difference" : "deliver the fixed words"
            if entry.step.question == nil { receipt.atItsMoment = "I compare from the first successful read and " + destination + " on change." }
            else if MyQueue.spoken(entry) != nil { receipt.atItsMoment = "I deliver the fixed words on yes and review other changes." }
            else { receipt.atItsMoment = "I " + destination + " when the answer first stands or changes." }
        } else if entry.step.say != nil, entry.step.action == nil, !closed {
            receipt.atItsMoment = MyQueue.spoken(entry) == nil ? "comes back to you with these words to say" : "said to the user, then it comes back to you"
        } else if entry.step.action == nil, !closed, rest == nil, !entry.item.takesRounds {
            switch move.when {
            case .at?, .every?:
                receipt.atItsMoment = "I wake then whether or not anything changed. For a look that wakes me only on a change, give action a read with watch and a rhythm."
            default: break
            }
        }
        receipt.aim = entry.item.aim
        receipt.best = entry.step.best?.json
        receipt.handle = entry.item.handle
        if entry.peerBorn { receipt.peerSteering = .init(sources: entry.step.peers, elevated: entry.step.elevated) }
        return receipt
    }

    private static func queueFields(_ receipt: QueueReceipt) throws -> [String: JSONValue] {
        if receipt.makeMarkFailure != nil {
            return try receipt.answer(status: "ok", ["effects": .string("partial")]).objectValue ?? [:]
        }
        let effects: [String: JSONValue] = switch MyQueue.Change(rawValue: receipt.queue) {
        case .reused?: ["effects": .string("none")]
        case .added?, .updated?: ["effects": .string("occurred")]
        case nil: [:]
        }
        return try receipt.answer(status: "ok", effects).objectValue ?? [:]
    }
}
