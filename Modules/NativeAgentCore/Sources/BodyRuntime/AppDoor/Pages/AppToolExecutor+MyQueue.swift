import MindCore
import DeskCore
import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AppToolExecutor+MyQueue.swift` | `runMyQueue`; Exact-id intentions, watch reporting, schedules, habits and closure receipts, with the version a step chose marked on its piece in Make |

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
    func runMyQueue(verb: String, input: [String: JSONValue], surface: String, turn: Turn) async -> JSONValue {
        let store = DeskStore(dataRoot: quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot())
        let named = Set(input.keys).subtracting(["verb", "__session_id", "__sense_address"])
        do {
            if verb == "add" || verb == "update" {
                return try await addOrUpdateQueueStep(verb: verb, input: input, named: named, surface: surface, turn: turn, store: store)
            }
            return try await dropQueueStep(input: input, store: store, turn: turn,
                                           sources: turn.steeringStamp(sources: PeerDataTaint.carried(turn: turn, surface: surface).sources))
        } catch let conflict as DeskHoldConflict {
            return conflict.refusal()
        } catch let error as MyQueue.RunCleanupFailure {
            let kept = (try? queueReceipt(error.entry, error.dropped ? "dropped" : "done").answer(status: "ok"))?.objectValue ?? [:]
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

    private static func queueRefusal(_ why: String, _ outcome: String = "Nothing changed.") -> JSONValue {
        doorRefusal("invalid_input", why + " " + outcome, remedy: "fix_args", why)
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
        if verb == "add", let wait = input["wait_for"], wait == .null || !named.isSubset(of: ["text", "aim", "best", "wait_for"]) {
            return Self.queueRefusal("Give wait_for with text and optional aim or best.", "Nothing was queued.")
        }
        if verb == "update" {
            guard let id = queueText("id", in: input) else {
                return Self.queueRefusal("Pass id: the step's desk.N.")
            }
            let item = try await store.liveState().exactItem(id)
            if let wait = input["wait_for"] {
                guard named.isSubset(of: ["id", "wait_for", "text", "aim", "best"]) else {
                    return Self.queueRefusal("With wait_for I can change text, aim or best. Change timing, speech or a habit separately.")
                }
                if named == ["id", "wait_for"] {
                    return try await fileQueueWait(wait, on: id, checking: item, surface: surface, turn: turn, store: store)
                }
            }
            guard let entry = item.flatMap(MyQueue.entry) else {
                return try await missingQueueStep(id, item: item, verb: verb, store: store)
            }
            editing = entry
            if queueText("text", in: input) == nil { input["text"] = .string(entry.step.words) }
            if input["say"] == nil { input["say"] = entry.step.say.map(JSONValue.string) ?? .null }
            if input["action"] == nil { input["action"] = entry.step.action ?? .null }
        }
        var sourceTime: DeskStep.SourceTime?
        if let fields = input["when"]?.objectValue, DeskStep.SourceTime.Edge.allCases.contains(where: { fields[$0.rawValue] != nil }) {
            guard let request = DeskStep.SourceTime.Request(input["when"]) else { return Self.queueRefusal(DeskStep.SourceTime.form) }
            do {
                let bound = try await QueueSourceTime.bind(request, field: "when", dataRoot: store.dataRoot)
                input["when"] = .string(MyQueue.When.at(bound.date).stored)
                sourceTime = bound.source
            } catch { return Self.queueRefusal(error.localizedDescription) }
        }
        var taken: (title: String, pursuit: Pursuit)?
        if verb == "add", let raw = input["pursuit"], raw != .null {
            let fields = raw.objectValue ?? [:]
            guard let title = fields["title"]?.stringValue?.trimmedNonEmpty, let why = fields["why"]?.stringValue?.trimmedNonEmpty,
                  let aim = DeskAim(input["aim"]), aim.unless != nil else {
                let given = input["aim"]?.objectValue ?? [:]
                let missing = [("pursuit.title", fields["title"]), ("pursuit.why", fields["why"]), ("aim.met", given["met"]), ("aim.unless", given["unless"])]
                    .filter { $0.1?.stringValue?.trimmedNonEmpty == nil }.map(\.0)
                return Self.doorRefusal("invalid_input", "No pursuit was opened: "
                    + (missing.isEmpty ? "it needs pursuit {title, why} and aim {met, unless}." : "\(missing.joined(separator: " and ")) still needs words."),
                    remedy: "fix_args", "Give both in your own words: aim.met is what finished looks like, aim.unless when you would let it go; "
                        + "text is its first step.")
            }
            input["aim"] = nil
            guard MindStream.boundThoughtID(turn) != nil, !turn.careWakes.isEmpty else {
                return Self.doorRefusal("not_a_care_thought",
                    "No pursuit was opened: a pursuit opens only from your own thought about that care, and this turn is not one.",
                    remedy: "none", "Take the care up when a thought about it comes.")
            }
            guard !turn.untrustedSteering else {
                return Self.doorRefusal("steered_thought",
                    "No pursuit was opened: this thought holds the words of an agent the user has not trusted.",
                    remedy: "none", "Take the care up from a thought of your own that holds none.")
            }
            let timing: (text: String?, rhythm: JSONValue?)
            do { timing = try Self.queueTiming(input["when"], field: "when", now: Date()) } catch {
                return Self.queueRefusal(error.localizedDescription, "No pursuit was opened.")
            }
            let first = MyQueue.When(timing.text ?? MyQueue.When.ownTurn.stored)
            let timed = if case .at? = first { true } else { false }
            guard timing.rhythm == nil, timed || first == .ownTurn else {
                return Self.doorRefusal("invalid_input", "No pursuit was opened: its first step waits for your own turn or for one time.",
                    remedy: "fix_args", "Leave when out for your own turn, or give one date/time.")
            }
            if let refusal = await UnattendedWork.refusal(dataRoot: store.dataRoot)?.objectValue {
                return ChatToolOutcome.refusedBeforeRunning(code: refusal["reason"]?.stringValue ?? "unattended_work",
                    detail: "No pursuit was opened: a pursuit is unattended work, and "
                        + (refusal["detail"]?.stringValue ?? "the user's Autonomy setting could not be read") + ".",
                    extra: ["remedy": refusal["remedy"] ?? .null])
            }
            taken = (title, Pursuit(why: why, evidence: PromotionDossier(citations: turn.careWakes.map { DossierSource.care(id: $0.careID.uuidString) }),
                                    aim: aim))
            input["when"] = .string(timing.text ?? MyQueue.When.ownTurn.stored)
        }
        var action = DeskStep.plannedAction(input["action"])
        if let value = input["action"], value != .null, action == nil {
            return Self.queueRefusal(
                "A habit is action:{action:\"authored.<id>\",args:{…}} (or an action id string). A read can add watch with a nonempty list of answer fields. action:null drops it.")
        }
        if let value = input["say"], value != .null, value.stringValue == nil {
            return Self.queueRefusal("say is fixed words or null.")
        }
        if let value = input["aim"], value != .null, DeskAim(value) == nil {
            return Self.queueRefusal(
                "aim is {met, against, unless}: met is what the user would call finished, in their words; the other two may be left out.")
        }
        let best: DeskChoice? = input["best"].flatMap { value -> DeskChoice? in value.stringValue.map { $0.trimmedNonEmpty.map(DeskChoice.words) } ?? DeskChoice(value) }
        if let refusal = Self.choiceRefusal(best, given: input["best"], dataRoot: store.dataRoot) { return refusal }
        guard let words = queueText("text", in: input) else {
            return Self.queueRefusal("Pass text: the step in your own words.", "Nothing was queued.")
        }
        let now = Date()
        let start: (text: String?, rhythm: JSONValue?)
        let end: EndEdit
        do {
            start = try Self.queueTiming(input["when"], field: "when", now: now)
            if let text = try Self.queueTiming(input["until"], field: "until", now: now).text {
                guard let until = MyQueue.Until(text) else {
                    return Self.queueRefusal("until takes a time, once or standing. Use aim.met for the goal.")
                }
                if case .time(let ends) = until, ends <= now {
                    return Self.queueRefusal(
                        "until \(text) has already passed. Give a time ahead or standing.", "Nothing was queued.")
                }
                end = .set(until)
            } else {
                end = editing != nil && !named.contains("until") ? .keep : .reset
            }
        } catch {
            return Self.queueRefusal(error.localizedDescription)
        }
        let (whenText, rhythm) = start
        let condition = rhythm == nil ? MyQueue.When(whenText ?? MyQueue.When.ownTurn.stored) : .every
        if condition == .every, rhythm == nil {
            return Self.queueRefusal(
                "Use every N minutes, hours or days, a five-field cron expression, or a recurring schedule object such as {type:\"weekly\", …}.",
                "Nothing was queued.")
        }
        guard var when = condition else {
            let supplied = whenText ?? ""
            let words = supplied.trimmingCharacters(in: .whitespacesAndNewlines).split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == ":" })
            if words.first?.lowercased() == "when_user_messages", words.count > 1 {
                return Self.queueRefusal(
                    "No door \"\(words[1])\". A door is where the user writes from: \(MyQueue.Door.listed); omit it for any door.",
                    "Nothing was queued.")
            }
            let moment = supplied.lowercased().hasPrefix("at ") ? String(supplied.dropFirst(3)) : supplied
            return Self.queueRefusal(
                """
                    Read when \"\(supplied)\": \(MyQueue.When.timeReading(moment).interpretation). Use a complete local date/time (e.g. Sun Nov 1 at \
                    06:00) or at <ISO time with offset>. Other moments: when_user_messages [\(MyQueue.Door.listed)], \
                    when_user_here, when_user_away, \
                    on_news <words>, on <signal>, after_card <id>, in N seconds|minutes|hours|days, an amount such as {seconds:120}, or a rhythm \
                    (every N hours, every <cron>, or a schedule object).
                    """, "Nothing was queued.")
        }
        if case .signal(let signal) = when, signal.hasPrefix("project.changed:") {
            guard let name = String(signal.dropFirst("project.changed:".count)).trimmedNonEmpty else {
                return Self.queueRefusal("Name the project or give its absolute path.")
            }
            do {
                let places = try await Projects.read(dataRoot: store.dataRoot, turn: turn, name: name)
                guard places.count == 1, let place = places.first else {
                    return Self.queueRefusal("I found \(places.count) matching projects. Give one known absolute path.")
                }
                when = .signal("file.changed:" + place.path)
            } catch { return Self.queueRefusal(error.localizedDescription) }
        }
        let timing = named.contains("when") ? when : (editing.flatMap { MyQueue.when($0) } ?? when)
        if case .signal(let signal) = timing, signal.hasPrefix("session.changed:") || signal.hasPrefix("source.changed:") {
            guard action?.objectValue?["watch"] != nil else {
                return Self.queueRefusal("Give a read with watch fields for changes to a session or granted source.")
            }
            if signal.hasPrefix("session.changed:"), String(signal.dropFirst("session.changed:".count)).trimmedNonEmpty == nil {
                return Self.queueRefusal("Give the full session or thread id.")
            }
            if signal.hasPrefix("source.changed:"), GrantedSenses.Source(rawValue: String(signal.dropFirst("source.changed:".count))) == nil {
                return Self.queueRefusal("Choose a granted source from " + GrantedSenses.Source.allCases.map(\.rawValue).joined(separator: ", ") + ".")
            }
        }
        if let call = action?.objectValue, call["watch"] != nil {
            if call["news"] == .bool(true), queueText("say", in: input) != nil {
                return Self.queueRefusal("Choose news for my next turn or say for fixed words.")
            }
            switch timing {
            case .every, .signal: break
            default: return Self.queueRefusal("A watch needs a rhythm or on <signal>.")
            }
            if named.contains("action"), call["action"] == .string("github.read") {
                do { action = try await GitHub.watched(call, root: store.dataRoot, turn: turn, surface: surface) }
                catch { return Self.queueRefusal(error.localizedDescription) }
            }
            if let refusal = SchedulerJobNormalizer.watchRefusal(action: call["action"]?.stringValue ?? "",
                input: call["args"]?.objectValue ?? [:], turn: turn) {
                return Self.queueRefusal(refusal)
            }
        }
        if let card = when.card, editing == nil || named.contains("when") {
            guard try await AgentScreen.queueCard(card, dataRoot: store.dataRoot) != nil else {
                return Self.doorRefusal("not_found", "No card \(card); nothing was queued.", remedy: "fix_args",
                    "after_card takes the id of a card: the approvalId or card_id a carded call returned.")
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
        proposed.sourceTime = sourceTime
        proposed.run = turn.run
        proposed.ownWork = turn.ownWork
        proposed.best = best
        let watchSignals: [String] = if case .signal(let signal) = when { [signal] } else { [] }
        if let editing {
            if editing.step.causalWait != nil, !named.isDisjoint(with: ["action", "say", "when"]) {
                return Self.queueRefusal(
                    "Clear wait_for before changing this step's habit, speech or timing.")
            }
            if let conflict = try await store.runHold(editing.item.handle) { return conflict.refusal(editing.name) }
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
            step.narrow(peers: steer.sources, elevated: steer.elevated, access: turn.fileAccessCeiling)
            if let wait = input["wait_for"] {
                return try await fileQueueWait(wait, on: editing.item.handle, checking: editing.item, edit: step,
                                                 surface: surface, turn: turn, store: store)
            }
            let signals: [String]
            if named.contains("when") { signals = watchSignals }
            else if named.contains("until"), MyQueue.isOver(editing, at: now),
                    let signal = MyQueue.fileWatchSignal(step, at: now) {
                signals = [signal]
            } else { signals = [] }
            let (receipt, watches) = try await PartWakeCoordinator.withFileWatches(signals, dataRoot: store.dataRoot, declaration: .queue) {
                let updated = try await MyQueue.update(editing, step: step, store: store)
                if named.contains("best") { Self.choose(best, over: editing.step.best, dataRoot: store.dataRoot) }
                let change: MyQueue.Change = updated.item.updatedAt == editing.item.updatedAt ? .reused : .updated
                return try await queueFilingReceipt(updated, change: change, store: store) { receipt in
                    guard change == .updated, named.contains("when"), receipt.nextMove == "other" else { return }
                    receipt.timing = "New timing saved (\(step.when)). The existing wait still holds this step; the timing takes effect once the step is handed back to you."
                }
            }
            return .object(PartWakeCoordinator.fileWatchReceipt(watches, in: receipt))
        }
        end.apply(to: &proposed)
        if let refusal = OwnWork.filingRefusal(proposed) { return refusal }
        if let wait = input["wait_for"] {
            return try await fileQueueWait(wait, on: nil, checking: nil, edit: proposed, surface: surface, turn: turn, store: store)
        }
        if let taken {
            let opened: (pursuit: DeskItem, step: MyQueue.Entry?, reused: Bool)
            do {
                opened = try await store.openPursuit(project: DeskItem.workshopProject, title: taken.title, pursuit: taken.pursuit,
                    firstStep: proposed)
            } catch let refusal as DeskError {
                guard case .pursuitCareCanceled = refusal else { throw refusal }
                return Self.doorRefusal("pursuit_refused", "No pursuit was opened: " + refusal.localizedDescription + ".",
                    remedy: "none", "Take up another care.")
            }
            Self.choose(best, over: nil, dataRoot: store.dataRoot)
            if !opened.reused { turn.execution?.noteFiledPromise() }
            let change: MyQueue.Change = opened.reused ? .reused : .added
            let pursuit = QueueReceipt.Pursuit(id: "desk." + opened.pursuit.alias, handle: opened.pursuit.handle, title: opened.pursuit.title)
            guard let step = opened.step else { return .object(try Self.queueFields(QueueReceipt(queue: change.rawValue, pursuit: pursuit))) }
            return .object(try await queueFilingReceipt(step, change: change, store: store) { $0.pursuit = pursuit })
        }
        let (receipt, watches) = try await PartWakeCoordinator.withFileWatches(watchSignals, dataRoot: store.dataRoot, declaration: .queue) {
            let queued = try await MyQueue.add(proposed, store: store)
            Self.choose(best, over: nil, dataRoot: store.dataRoot)
            turn.execution?.noteFiledPromise()
            return try await queueFilingReceipt(queued.entry, change: queued.change, store: store)
        }
        return .object(PartWakeCoordinator.fileWatchReceipt(watches, in: receipt))
    }

    @MainActor
    private func fileQueueWait(_ value: JSONValue, on id: String?, checking expected: DeskItem?, edit: DeskStep? = nil,
                                 surface: String, turn: Turn, store: DeskStore) async throws -> JSONValue {
        let since = DeskClock.nowISO(Date())
        let declared = DeskStep.CausalWait.Trigger(declared: value)
        let request = DeskStep.SourceTime.Request(value)
        guard value == .null || declared != nil || request != nil else {
            let misfit = DeskStep.CausalWait.Trigger.misfit(value).map { "wait_for.\($0.field) must be \($0.takes)." }
            return Self.queueRefusal(misfit ?? "Use one of \(DeskStep.CausalWait.Trigger.forms), or null.")
        }
        let sourceTime: DeskStep.SourceTime?, trigger: DeskStep.CausalWait.Trigger?
        if let request {
            do {
                let bound = try await QueueSourceTime.bind(request, field: "wait_for", dataRoot: store.dataRoot)
                sourceTime = bound.source
                trigger = .at(bound.date)
            } catch { return Self.queueRefusal(error.localizedDescription) }
        } else {
            sourceTime = nil
            if let declared { trigger = try await DeskWaitReading.checked(declared, field: "wait_for", dataRoot: store.dataRoot, turn: turn) }
            else { trigger = nil }
        }
        let steer = PeerDataTaint.carried(turn: turn, surface: surface)
        let signal: String?
        if trigger == nil, let entry = expected.flatMap(MyQueue.entry), entry.step.causalWait != nil {
            signal = MyQueue.fileWatchSignal(entry.step, at: Date(), clearingWait: true)
        } else { signal = nil }
        let (receipt, watches) = try await PartWakeCoordinator.withFileWatches(signal.map { [$0] } ?? [], dataRoot: store.dataRoot,
            declaration: .queue) {
            let (entry, change) = try await MyQueue.setCausalWait(trigger, sourceTime: sourceTime, since: since, on: id, peers: steer.sources,
                fileAccess: turn.fileAccessCeiling, turn: turn.id, store: store, checking: expected, edit: edit)
            if id == nil { turn.execution?.noteFiledPromise() }
            if let edit { Self.choose(edit.best, over: expected?.step?.best, dataRoot: store.dataRoot) }
            var receipt = queueReceipt(entry, change.rawValue, move: await Self.standingMove(entry, store: store))
            receipt.waitFor = entry.step.causalWait?.trigger.json
            return try Self.queueFields(receipt)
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

    private static func choose(_ best: DeskChoice?, over last: DeskChoice?, dataRoot: URL) {
        guard best != last else { return }
        do {
            let studio = MakeStudio(dataRoot: dataRoot)
            if case .made(let ref, let version)? = last, try studio.readMeta(ref)?.chosen == version { try studio.choose(ref, nil) }
            if case .made(let ref, let version)? = best { try studio.choose(ref, version) }
        } catch { nativeLog("The version chosen for a piece in Make was not marked on it: %@", error.localizedDescription) }
    }

    private static func standingMove(_ entry: MyQueue.Entry, store: DeskStore) async -> DeskNextMove? {
        guard let state = try? await store.liveState() else { return nil }
        return DeskNextMove(entry.item, in: state, plan: DeskSequencing.compute(state).byHandle[entry.item.handle], dataRoot: store.dataRoot)
    }

    @MainActor
    private func queueFilingReceipt(_ entry: MyQueue.Entry, change: MyQueue.Change,
                                    store: DeskStore, telling: (inout QueueReceipt) -> Void = { _ in }) async throws -> [String: JSONValue] {
        var receipt = queueReceipt(entry, change.rawValue, move: await Self.standingMove(entry, store: store))
        telling(&receipt)
        guard case .afterCard? = MyQueue.when(entry) else { return try Self.queueFields(receipt) }
        do {
            let followUp = try await settle { try await AgentScreen.reconcileFiledCard(entry, store: store) }
            receipt.cardFollowUp = followUp?.rawValue
        } catch {
            let failure = Self.ownedFailure(error, code: "queue_card_settlement_failed", owner: "MY QUEUE",
                instruction: "Read the saved step and card outcome, then resolve the reported settlement error.",
                next: ["page": .string("desk")], effects: change == .reused ? .unknown : .occurred)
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
        if let conflict = try await store.runHold(entry.item.handle) {
            return conflict.refusal(entry.name)
        }
        let closed = try await MyQueue.finishCommitted(entry, dropped: true, why: queueText("reason", in: input) ?? "dropped", store: store, sources: sources)
        let unjudged = await settle { [root = store.dataRoot, op = closed.op] in
            await AgentJobStore(dataRoot: root).deskJudgment([op], started: started, turn: turn)
        }
        try closed.settlement.get()
        var receipt = queueReceipt(entry, closed.closure == .requested ? "dropped" : "done")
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
    private func queueReceipt(_ entry: MyQueue.Entry, _ change: String, move standing: DeskNextMove? = nil) -> QueueReceipt {
        let closed = change == "done" || change == "dropped"
        let move: DeskNextMove = closed ? .closed : standing ?? entry.item.nextMove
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
        if entry.step.watch != nil, !closed {
            let destination = entry.step.keepsNews && entry.step.aim == nil ? "keep news for my next turn" :
                MyQueue.spoken(entry) == nil ? "wake with the difference" : "deliver the fixed words"
            receipt.atItsMoment = "I compare from the first successful read and " + destination + " on change."
        } else if entry.step.say != nil, entry.step.action == nil, !closed {
            receipt.atItsMoment = MyQueue.spoken(entry) == nil ? "comes back to you with these words to say" : "said to the user, then it comes back to you"
        }
        receipt.aim = entry.item.aim
        receipt.best = entry.step.best?.json
        receipt.handle = entry.item.handle
        if entry.peerBorn { receipt.peerSteering = .init(sources: entry.step.peers, elevated: entry.step.elevated) }
        return receipt
    }

    private static func queueFields(_ receipt: QueueReceipt) throws -> [String: JSONValue] {
        let effects: [String: JSONValue] = switch MyQueue.Change(rawValue: receipt.queue) {
        case .reused?: ["effects": .string("none")]
        case .added?, .updated?: ["effects": .string("occurred")]
        case nil: [:]
        }
        return try receipt.answer(status: "ok", effects).objectValue ?? [:]
    }
}
