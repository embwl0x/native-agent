import SenseCore
import MindCore
import MacNerves
import Foundation
import PersistenceCore
import NativeAgentCore
import NativeAgentShared
import DeskCore
// Blueprint: | `AppToolExecutor+DoorBatch.swift` | Apply step-by-step admission, ordered effects, Stop and settlement |

extension AppToolExecutor {
    static func doorBatchCall(_ input: [String: JSONValue]) throws -> [String: JSONValue] {
        let call = ToolNameAliases.normalizedBatchStep(input)
        for key in ToolNameAliases.batchTextKeys where call[key] != nil && call[key]?.trimmedString == nil {
            throw ToolFailureError("\(key) must be nonblank text.", argumentPath: key, accepted: "nonblank text",
                effects: .none, code: "invalid_arguments", status: .refused)
        }
        return call
    }

    @MainActor
    func doorMany(_ entries: [JSONValue], base: [String: JSONValue], turn: Turn, execution: AppActionExecution) async throws -> JSONValue {
        guard let perform = execution.perform else {
            return Self.doorRefusal("door_unavailable",
                "This call did not come from inside a chat turn, so it has no gate to pass. Nothing ran.",
                remedy: "correct_arguments", "Call app from inside a chat turn; this caller cannot bind a chat by supplying a session id.")
        }
        var base = base
        var names: [String: Int] = [:]
        if let refused = try Self.doorManyMalformed(entries, base: base, names: &names) { return refused }
        if entries.count == 1 { base = Self.doorClosingSlots(base, from: "1") }
        var version: (page: String, token: String)?
        if let value = base["expected_version"], value != .null {
            guard let token = value.trimmedString, let separator = token.firstIndex(of: "@"), token.index(after: separator) < token.endIndex else {
                return Self.doorRefusal("invalid_arguments", "expected_version needs the version returned by a page read. Nothing ran.",
                    remedy: "correct_arguments", "Pass the full version, including the page name.")
            }
            let scope = token[..<separator].split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            if scope.count == 2, scope[0] == "senses", !scope[1].isEmpty {
                version = ("senses", token)
            } else if let name = scope.first, !name.isEmpty, let page = await doorPage(String(name)).page {
                version = (page.id, token)
            } else {
                return Self.doorRefusal("invalid_arguments", "The page named by expected_version could not be resolved. Nothing ran.",
                    remedy: "correct_arguments", "Pass the version returned by the page read.")
            }
        }
        if let together = try await doorAsksTogether(entries, base: base, turn: turn, execution: execution),
           !(await Self.doorManyWithdrawn(turn)) { return together }
        let named = Dictionary(uniqueKeysWithValues: names.map { ($0.value, $0.key) })
        let snapshot = execution.notesSnapshot ?? DoorNotesSnapshot()
        var batchExecution = execution
        batchExecution.notesSnapshot = snapshot
        let outerBatch = snapshot.versions == nil
        if outerBatch { snapshot.versions = [:] }
        defer { if outerBatch { snapshot.versions = nil } }
        if let version { snapshot.versions?[version.page] = .string(version.token) }
        var shared = turn
        if shared[AnswerRoomPart.self] == nil { shared[AnswerRoomPart.self] = AnswerRoom(steps: entries.count) }
        let run = DoorManyRun(tally: DoorManyTally(entries: entries, base: base, names: names, named: named), turn: shared, perform: perform,
            snapshot: snapshot, batchExecution: batchExecution)
        for (index, entry) in entries.enumerated() {
            guard await doorManyStep(run, index: index, entry: entry) else { break }
        }
        run.tally.stopped = run.tally.stopped || Task.isCancelled
        let tally = run.tally
        return await settle { @MainActor [tally] in await Self.doorManySettled(tally, turn: turn) }
    }
    static func doorManyMalformed(_ entries: [JSONValue], base: [String: JSONValue], names: inout [String: Int]) throws -> JSONValue? {
        guard (1...AppScriptRunner.actionLimit).contains(entries.count) else {
            let advice = try Self.doorBatchAdvice(.array(entries), input: base.merging(["actions": .array(entries)]) { _, entries in entries })
            return Self.doorRefusal("invalid_actions",
                "One call runs 1 to \(AppScriptRunner.actionLimit) actions; this one has \(entries.count). Nothing ran.",
                remedy: "correct_arguments", "Use try_instead's declared batch shape; split it into calls of at most \(AppScriptRunner.actionLimit).",
                extra: ["try_instead": advice])
        }
        for (index, entry) in entries.enumerated() {
            guard let given = entry.objectValue?["as"] else { continue }
            guard case .string(let name) = given, !name.isEmpty, !name.contains("."), !name.allSatisfy(\.isWholeNumber), names[name] == nil else {
                return Self.doorRefusal("invalid_actions",
                    "Step \(index + 1)'s as must be a name of its own: not empty, all digits, holding a dot, or one an earlier step took. Nothing was run.",
                    remedy: "correct_arguments", "Give each named step a distinct word, then call again.")
            }
            names[name] = index + 1
        }
        return Self.doorClosingMalformed(base, reason: "invalid_actions", infers: entries.count == 1,
            knows: { names[$0] != nil || Int($0).map { (1...entries.count).contains($0) } == true })
    }
    private static func doorManyWithdrawn(_ turn: Turn) async -> Bool {
        guard let session = turn.verifiedSessionID ?? turn.session else { return false }
        return await ChatTurnSteering.shared.withdrawsUnstarted(in: session, turn: turn)
    }

    @MainActor
    private static func doorManyAdmit(_ run: DoorManyRun) async -> Bool {
        if run.tally.stopped || Task.isCancelled { run.tally.stopped = true; return false }
        let turn = run.turn
        let arrival: WaitingArrival? = if let session = turn.verifiedSessionID ?? turn.session {
            await ChatTurnSteering.shared.waitingArrival(in: session)
        } else { nil }
        let withdrawn = await doorManyWithdrawn(turn)
        if Task.isCancelled { run.tally.stopped = true; return false }
        if let arrival {
            run.tally.handedBack = .arrival(arrival)
            return false
        }
        if withdrawn { run.tally.handedBack = .ownerWithdrawal; return false }
        return true
    }

    @MainActor
    private func doorManyStep(_ run: DoorManyRun, index: Int, entry: JSONValue) async -> Bool {
        let base = run.tally.base, names = run.tally.names, named = run.tally.named, turn = run.turn, perform = run.perform
        let snapshot = run.snapshot, batchExecution = run.batchExecution
        guard await Self.doorManyAdmit(run) else { return false }
        var call = base.filter { $0.key != "expected_version" && !ToolNameAliases.appDeedKeys.contains($0.key) }
        do {
            guard case .object(let fields) = entry else {
                let advice = try Self.doorBatchAdvice(entry, input: base.filter { !ToolNameAliases.appDeedKeys.contains($0.key) }
                    .merging(["actions": entry]) { _, entry in entry })
                let reply = ToolResult(Self.failure("invalid_actions", "Each entry is one app call, an object. Nothing ran.",
                    extra: ["try_instead": advice, "remedy": .object(["kind": .string("correct_arguments"),
                        "instruction": .string("Write this entry using try_instead's declared shape; earlier entries keep their receipts."),
                        "next_call": advice.objectValue.map { .object(["tool": .string("app"), "input": .object($0)]) } ?? .null])]))
                run.tally.receipts.append(reply)
                run.tally.receiptSteps.append(index + 1)
                if run.tally.barrier == nil { run.tally.barrier = (index + 1, "app", reply) }
                run.tally.nextIndex = index + 1
                return true
            }
            call.merge(fields) { $1 }
            let expect = call.removeValue(forKey: "expect")
            let cleanup = call.removeValue(forKey: "cleanup") == .bool(true)
            call.removeValue(forKey: "as")
            call = ToolNameAliases.normalizedBatchStep(call)
            if base["preview"] == .bool(true) { call["preview"] = .bool(true) }
            let requested = JSONValue.trimmedScalarTextOrEmpty(call["action"])
            let root = quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()
            let action = (try await AppActions.resolvedAction(requested, dataRoot: root, turn: turn))?.action
            var name: String {
                action?.id ?? ["action", "page", "item"].map { JSONValue.trimmedScalarTextOrEmpty(call[$0]) }.first(where: { !$0.isEmpty })
                    ?? (JSONValue.trimmedScalarTextOrEmpty(call["find"]).isEmpty ? "app" : "find " + JSONValue.trimmedScalarTextOrEmpty(call["find"]))
            }
            var sources = Set<Int>()
            do {
                call = try Self.doorBatchCall(Self.doorBound(call, came: run.tally.came, names: names,
                    previewed: run.tally.previewed, before: index + 1, used: { sources.insert($0) }))
            } catch let unfound as DoorUnfound {
                run.tally.nextIndex = index + 1
                if run.tally.barrier != nil { run.tally.notRun.append((index + 1, name, unfound.notOne ? "only_not_one" : "found_not_there")); return true }
                let reply = ToolResult(Self.failure(unfound.notOne ? "only_not_one" : "found_not_there",
                    unfound.notOne ? "only takes exactly one, and \(unfound.why). Step \(index + 1) was not run."
                        : "\(unfound.reference) is not there: \(unfound.why). Step \(index + 1) was not run.",
                    extra: ["remedy": .object(["kind": .string("correct_arguments"),
                        "instruction": .string(unfound.notOne ? "Narrow the earlier step until it returns one, or choose one yourself with found and its index; earlier steps keep their receipts."
                            : "Name an earlier step that came back and a place in what it returned; earlier steps keep their receipts."),
                        "next_call": .null])]))
                run.tally.receipts.append(reply)
                run.tally.receiptSteps.append(index + 1)
                run.tally.barrier = (index + 1, name, reply)
                return true
            }
            let readOnly: Bool
            if let action {
                readOnly = action.readOnly(args: call["args"]?.objectValue ?? [:])
            } else if requested.isEmpty {
                let visible = presentation.visiblePageInput
                let read = try await Self.doorStoreRead { [call] in
                    try Self.doorReadOnly(call, turn: turn, dataRoot: root, visible: visible)
                }
                readOnly = read != nil
                if let read { call = read }
            } else {
                readOnly = false
            }
            if run.tally.barrier != nil, !readOnly, !cleanup {
                run.tally.notRun.append((index + 1, name, "stopped"))
                run.tally.nextIndex = index + 1
                return true
            }
            let page: String
            if action?.id == "setting.set", case .object(let args)? = call["args"] {
                page = try await SettingsActions.setting(id: JSONValue.trimmedScalarTextOrEmpty(args["setting"]), host: quietHost())?.page ?? ""
            } else if action?.tool == "sense_lifecycle",
                      (call["expected_version"] ?? snapshot.versions?["senses"])?.trimmedString?.hasPrefix("senses/") == true {
                page = "senses"
            } else { page = action?.page ?? "" }
            if call["expected_version"] == nil { call["expected_version"] = snapshot.versions?[page] }
            guard await Self.doorManyAdmit(run) else { return false }
            let receipt: JSONValue
            do {
                let stepTurn = call["preview"] == .bool(true) ? turn.with(\.doorPreview, .program("actions")) : turn
                let result = try await perform("app", call, stepTurn, batchExecution)
                if call["preview"] == .bool(true) { receipt = result }
                else {
                    do {
                        receipt = try await TurnEngine.followDeterminedRead(result, isError: false,
                            asked: "app", input: call, turn: turn, cancelFlagPath: turn.cancelFlagPath) { input, _ in
                                try await TurnTraceContext.$automaticOrigin.withValue("body") {
                                    try await perform("app", input, turn, batchExecution)
                                }
                            }.0
                    } catch {
                        run.tally.stopped = true
                        receipt = result
                    }
                }
            }
            catch is CancellationError {
                run.tally.stopped = true
                receipt = ChatToolOutcome.failure(error: CancellationError(), tool: "app")
            } catch { receipt = ChatToolOutcome.failure(error: error, tool: "app") }
            var reply = ToolResult(receipt)
            if call["actions"]?.arrayValue == nil { turn[AnswerRoomPart.self]?.take((try? receipt.serialize(pretty: false).utf8.count) ?? 0) }
            if call["expected_version"] != nil, case .object(let fields) = reply.payload, let after = fields["page_version"] { snapshot
                .versions?[page] = after }
            let reads = readOnly || reply.payload.objectValue?["read_only"] == .bool(true)
            let landed = !(reply.outcome.isFailure || reply.executionUnconfirmed
                || ChatToolOutcome.isWaitingApproval(reply.payload) || reply.isWaitingInteraction)
            let previewed = reply.payload.objectValue?["execution"] == .string("preview") || reply.payload.objectValue?["status"] == .string("preview")
            let ran = call["preview"] != .bool(true) || readOnly && !previewed && !ChatToolOutcome.neverRan(receipt)
            if !previewed, ran, name != "app", !ChatToolOutcome.neverRan(receipt) {
                run.tally.ran.append(name)
                run.tally.titles.append(ToolNameAliases.stepWords("app", input: .object(fields)) ?? name)
            }
            if previewed { run.tally.previewed.insert(index + 1) }
            else if ran, landed {
                run.tally.came[index + 1] = ToolResult.stepAnswer(receipt)
                if call["preview"] != .bool(true), reply.outcome == .succeeded, !reply.isOpen,
                   !ChatToolOutcome.neverRan(receipt), !ChatToolOutcome.effectsUnknown(receipt), reply.effects != .partial {
                    run.tally.consumedReads.formUnion(sources.intersection(run.tally.readSteps))
                    if (reply.payload.objectValue?["read_only"]?.boolValue ?? readOnly),
                       (call["actions"] ?? .null) == .null, (call["script"] ?? .null) == .null,
                       ChatToolOutcome.hasReadEvidence(receipt, completeOnly: true, withinPage: true, verdict: reply.outcome) {
                        run.tally.readSteps.insert(index + 1)
                    }
                }
            }
            let unjudged: String? = previewed ? "this step was only previewed" : !ran ? "this step did not run"
                : run.tally.barrier != nil ? "the deed had already stopped" : nil
            if expect != nil, let unjudged, case .object(var fields) = reply.payload {
                fields["expect"] = .string("not judged: " + unjudged)
                reply = ToolResult(.object(fields))
            }
            run.tally.receipts.append(reply)
            run.tally.receiptSteps.append(index + 1)
            run.tally.nextIndex = index + 1
            if run.tally.barrier != nil, reads || cleanup {
                let shown: String = named[index + 1].map { "\($0) (\(name))" } ?? name
                run.tally.readsAfter.append(shown + (reads ? "" : " as cleanup") + (landed ? "" : ", which did not land"))
            }
            if run.tally.barrier == nil, !landed, !Self.doorNotAdmitted(reply) {
                run.tally.barrier = (index + 1, name, reply)
            } else if run.tally.barrier == nil, ran, let expect, let value = run.tally.came[index + 1] {
                let misses = Self.doorMisses(expect, value, at: "result", said: Self.doorSaid(call["args"]), receipt: receipt)
                if !misses.isEmpty {
                    run.tally.barrier = (index + 1, name, reply)
                    run.tally.surprise = (index + 1, run.tally.receipts.count - 1, misses)
                }
            }
        } catch {
            if error is CancellationError { run.tally.stopped = true }
            let reply = ToolResult(ChatToolOutcome.failure(error: error, tool: "app"))
            run.tally.receipts.append(reply)
            run.tally.receiptSteps.append(index + 1)
            run.tally.nextIndex = index + 1
            let requested = ["action", "page", "item"].map { JSONValue.trimmedScalarTextOrEmpty(call[$0]) }
                .first(where: { !$0.isEmpty }) ?? "app"
            if run.tally.barrier == nil { run.tally.barrier = (index + 1, requested, reply) }
        }
        return true
    }
    @MainActor
    private static func doorManyVerdict(_ tally: DoorManyTally) -> (result: [String: JSONValue], first: String, failure: ToolResult?, landed: Int) {
        let entries = tally.entries, receipts = tally.receipts, receiptSteps = tally.receiptSteps, named = tally.named, barrier = tally.barrier
        let stopped = tally.stopped, handedBack = tally.handedBack, notRun = tally.notRun, nextIndex = tally.nextIndex, surprise = tally.surprise
        let label = tally.label
        let shown: [JSONValue] = zip(receipts, receiptSteps).map { reply, step in
            guard case .object(var fields) = reply.payload else { return reply.payload }
            fields["step"] = .int(Int64(step))
            fields["as"] = named[step].map(JSONValue.string)
            return .object(fields)
        }
        let failure = receipts.first { $0.carriesFailureEvidence }
        let speaking = receipts.first { ChatToolOutcome.isWaitingApproval($0.payload) || $0.isWaitingInteraction }
            ?? (receipts.allSatisfy { ChatToolOutcome.neverRan($0.payload) }
                ? receipts.first { InlineInteractionNeed.isWaiting($0.payload) } : nil)
        let (landed, partial, unresolved, previews, partRead) = receipts.enumerated().reduce(into: (0, 0, 0, 0, 0)) { count, step in
            let reply = step.element
            let readPart = reply.hasReadEvidence()
                && !ChatToolOutcome.hasReadEvidence(reply.payload, completeOnly: true, withinPage: true, verdict: reply.outcome)
            if step.offset != surprise?.receipt, readPart, reply.outcome == .succeeded,
               reply.payload.objectValue?["read_only"] == .bool(true) {
                count.0 += 1
                count.4 += 1
            }
            else if step.offset == surprise?.receipt || reply.payload.objectValue?["status"] == .string("partial") || readPart { count.1 += 1 }
            else if reply.outcome == .succeeded || reply.payload.objectValue?["status"] == .string("queued") { count.0 += 1 }
            else if reply.payload.objectValue?["status"] == .string("preview") { count.3 += 1 }
            else if reply.outcome == .unknown { count.2 += 1 }
        }
        let summary = "\(landed) of \(receipts.count) steps completed as requested"
            + (partRead > 0 ? " (\(partRead) read part of what is there; the receipt says how to read on)" : "")
            + (partial > 0 ? ", \(partial) partially completed" : "") + "."
        let first = zip(receiptSteps, receipts).first { $0.0 < barrier?.index ?? Int.max && Self.doorNotAdmitted($0.1) }.map { step, reply in
            let why = ChatToolOutcome.explanation(reply.payload) ?? "its receipt gives no reason"
            return "Step \(step) (\(label(step, JSONValue.trimmedScalarTextOrEmpty(entries[step - 1].objectValue?["action"])))) did not run: " + why
                + (why.hasSuffix(".") ? " " : ". ") } ?? ""
        var result: [String: JSONValue] = [
            "status": .string(stopped ? (receipts.isEmpty ? "canceled" : "partial")
                : landed == receipts.count ? "ok" : previews == receipts.count ? "preview"
                : landed > 0 || partial > 0 || previews > 0 ? "partial" : unresolved > 0
                ? "outcome_unknown" : receipts.allSatisfy { $0.outcome == .refused } ? "refused" : "failed"),
            "detail": .string(first + summary),
            "receipts": .array(shown),
        ]
        if stopped {
            result["outcome"] = .string("canceled")
            result["unrun"] = .array(notRun.map { entries[$0.index - 1] } + entries.dropFirst(nextIndex))
        }
        result["remedy"] = landed == 0 && partial == 0 && previews == 0 ? .object(["kind": .string("per_receipt"),
            "instruction": .string("Each receipt says why it did not land and what to do next."), "next_call": .null]) : nil
        let realFailure = receipts.contains { $0.outcome.isFailure && !Self.doorNotAdmitted($0) }
        if !stopped, handedBack == nil, !realFailure, case .object(let waiting)? = speaking?.payload {
            result = waiting.merging(["receipts": .array(shown)]) { _, value in value }
            if landed + partial > 0 {
                result["detail"] = .string(JSONValue.trimmedScalarTextOrEmpty(result["detail"])
                    + " " + summary)
            }
        }
        return (result, first, failure, landed)
    }
    @MainActor
    private static func doorManySettled(_ tally: DoorManyTally, turn: Turn) async -> JSONValue {
        let entries = tally.entries, base = tally.base, names = tally.names, named = tally.named, receipts = tally.receipts
        let receiptSteps = tally.receiptSteps, stopped = tally.stopped, handedBack = tally.handedBack, barrier = tally.barrier
        let notRun = tally.notRun, readsAfter = tally.readsAfter, nextIndex = tally.nextIndex, came = tally.came, previewed = tally.previewed
        let surprise = tally.surprise, label = tally.label
        let verdict = doorManyVerdict(tally)
        var result = verdict.result
        let first = verdict.first, failure = verdict.failure, landed = verdict.landed
        if let barrier {
            let state = ChatToolOutcome.isWaitingApproval(barrier.reply.payload) || barrier.reply.isWaitingInteraction ? "is waiting on you"
                : barrier.reply.outcome == .refused ? "was refused" : "failed"
            let reason = ChatToolOutcome.explanation(barrier.reply.payload) ?? "The receipt gives no further reason."
            let stop: String = if let surprise {
                "Step \(barrier.index) (\(label(barrier.index, barrier.action))) did not come back as expected: " + surprise.at.map { miss in
                    "at \(miss.place) expected \(Self.doorShown(miss.expected)), found \(miss.found.map(Self.doorShown) ?? "nothing")"
                }.joined(separator: "; ") + "."
            } else { "Step \(barrier.index) (\(label(barrier.index, barrier.action))) \(state): \(reason)" + (reason.hasSuffix(".") ? "" : ".") }
            result["detail"] = .string(first + stop
                + " Not run after it: " + (notRun.isEmpty ? "none." : notRun.map { label($0.index, $0.action) }.joined(separator: ", ") + ".")
                + " Ran after it: " + (readsAfter.isEmpty ? "none." : readsAfter.joined(separator: ", ") + ".")
                + (state == "is waiting on you" && !notRun.isEmpty ? " A step that must not wait for the answer goes before step \(barrier.index)." : ""))
            let because = surprise != nil ? "surprise" : state == "failed" ? "failed" : state == "was refused" ? "refused" : "waiting"
            var stoppedAt: [String: JSONValue] = ["step": .int(Int64(barrier.index)), "because": .string(because)]
            stoppedAt["as"] = named[barrier.index].map(JSONValue.string)
            result["stopped_at"] = .object(stoppedAt)
            if let surprise {
                result["surprise"] = .array(surprise.at.map { miss in
                    .object(["place": .string(miss.place), "expected": miss.expected, "found": Self.doorBounded(miss.found)])
                })
            } else { result["failed_step"] = .int(Int64(barrier.index)) }
            result["not_run"] = .array(notRun.map { skipped -> JSONValue in
                var entry: [String: JSONValue] = ["step": .int(Int64(skipped.index)), "action": .string(skipped.action),
                                                  "because": .string(skipped.because)]
                entry["as"] = named[skipped.index].map(JSONValue.string)
                return .object(entry)
            })
            result["steps_total"] = .int(Int64(entries.count))
        }
        if !stopped, let handedBack {
            if let failure {
                result["remedy"] = failure.remedy ?? result["remedy"] ?? nil
                if case .ownerWithdrawal = handedBack { result["ok"] = .bool(false) }
            } else {
                result["status"] = .string(receipts.isEmpty ? "skipped" : "partial")
                result["remedy"] = nil
            }
            let (reason, why, next): (String, String, String) = switch handedBack {
            case .arrival(let arrival):
                ("person_arrival", " A \(arrival.subject) is waiting.", " Read the \(arrival.subject) before deciding what to do next.")
            case .ownerWithdrawal:
                ("owner_withdrawal", " The user withdrew unstarted work.", "")
            }
            result["reason"] = .string(reason)
            result["detail"] = .string(JSONValue.trimmedScalarTextOrEmpty(result["detail"]) + why
                + " Steps \(nextIndex + 1) through \(entries.count) did not start; earlier steps keep their receipts." + next)
            let skipped = Set(notRun.map(\.index))
            result["unrun"] = .array(entries.enumerated().compactMap { index, entry in
                index >= nextIndex || skipped.contains(index + 1) ? entry : nil
            })
            result["next_step"] = .int(Int64(nextIndex + 1))
            if receipts.isEmpty {
                result["execution"] = .string("not_run")
                result["effects"] = .string("none")
            }
        }
        if !stopped, handedBack == nil, !receipts.isEmpty {
            let first = receipts[0].payload.objectValue ?? [:]
            if receipts.allSatisfy({ $0.outcome == .refused && $0.payload.objectValue?["execution"] == .string("not_run") }),
               case .object(let refused) = ChatToolOutcome.refusedBeforeRunning(
                code: JSONValue.trimmedScalarTextOrEmpty(first["reason"]).isEmpty
                    ? "refused" : JSONValue.trimmedScalarTextOrEmpty(first["reason"]),
                detail: JSONValue.trimmedScalarTextOrEmpty(result["detail"]),
                extra: result.filter { !["status", "reason", "detail", "failure_code", "effects", "execution", "outcome"].contains($0.key) }) {
                result = refused
            } else if receipts.allSatisfy({ $0.payload.objectValue?["would_refuse"] != nil }) {
                result["status"] = .string("preview")
                result["would_refuse"] = first["would_refuse"]
                result["execution"] = .string("not_run")
                result["effects"] = .string("none")
            }
        }
        if result["effects"] == nil, !receipts.isEmpty, receipts.allSatisfy({ receipt in
            let fields = receipt.payload.objectValue
            return fields?["effects"] == .string("none")
                || (fields?["effects"] == nil && fields?["read_only"] == .bool(true) && receipt.outcome == .succeeded)
        }) {
            result["effects"] = .string("none")
            if result["reason"] == nil, surprise == nil, let barrier, barrier.reply.outcome.isFailure,
               case .string(let code)? = barrier.reply.payload.objectValue?["reason"] {
                result["reason"] = .string(code)
            }
        }
        let proof = DoorClosingProof(previewed: base["preview"] == .bool(true) || !previewed.isEmpty,
            settled: !(stopped || handedBack != nil || barrier != nil || receipts.count != entries.count || landed != receipts.count
                || receipts.contains { PersistedToolReceipt.asksJudgment($0.payload) }),
            unproven: entries.indices.first(where: { entries[$0].objectValue?["expect"] == nil && !tally.consumedReads.contains($0 + 1) })
                .map { "step \($0 + 1) carried no expect" },
            permanent: zip(receipts, receiptSteps).first(where: { Self.doorFinal($0.0.payload) }).map { "step \($0.1)" },
            onlyRead: result["effects"] == .string("none"), came: came, names: names, previewedSteps: previewed, steps: entries.count)
        result["then_say"] = await Self.doorClosing(base, proof, turn: turn)
        if !tally.ran.isEmpty { result["ran"] = .array(tally.ran.map(JSONValue.string)) }
        if tally.titles != tally.ran { result["ran_titles"] = .array(tally.titles.map(JSONValue.string)) }
        let endings = receipts.map(\.outcome)
        if !stopped, handedBack == nil, surprise == nil, result["result_class"] == nil, !endings.contains(.unknown),
           let worst = endings.first(where: { $0 == .failed }) ?? endings.first(where: \.isFailure) {
            result["result_class"] = .string(worst.rawValue)
        }
        return .object(result)
    }

    static func doorNotAdmitted(_ reply: ToolResult) -> Bool {
        guard case .object(let fields) = reply.payload else { return false }
        if case .array(let steps)? = fields["receipts"] { return !steps.isEmpty && steps.allSatisfy { doorNotAdmitted(ToolResult($0)) } }
        guard reply.effects == nil || reply.effects == ToolFailureError.Effects.none, !reply.isWaitingInteraction else { return false }
        return [fields, fields["result"]?.objectValue ?? [:]].contains { said in
            said["not_run_status"] != nil || said["execution"] == .string("not_run")
                || ["denied", "blocked", "pending_approval"].contains(said["status"]?.stringValue ?? "")
        }
    }
}

private struct DoorManyTally: Sendable {
    let entries: [JSONValue]
    let base: [String: JSONValue]
    let names: [String: Int]
    let named: [Int: String]
    var receipts: [ToolResult] = []
    var receiptSteps: [Int] = []
    var ran: [String] = []
    var titles: [String] = []
    var stopped = false
    enum HandBack: Sendable {
        case arrival(WaitingArrival)
        case ownerWithdrawal
    }
    var handedBack: HandBack?
    var barrier: (index: Int, action: String, reply: ToolResult)?
    var notRun: [(index: Int, action: String, because: String)] = []
    var readsAfter: [String] = []
    var nextIndex = 0
    var came: [Int: JSONValue] = [:]
    var readSteps: Set<Int> = []
    var consumedReads: Set<Int> = []
    var previewed: Set<Int> = []
    var surprise: (index: Int, receipt: Int, at: [AppToolExecutor.DoorMiss])?
    func label(_ step: Int, _ action: String) -> String { named[step].map { "\($0) (\(action))" } ?? action }
}

private final class DoorManyRun {
    var tally: DoorManyTally
    let turn: Turn
    let perform: AppActionExecution.Perform
    let snapshot: DoorNotesSnapshot
    let batchExecution: AppActionExecution
    init(tally: DoorManyTally, turn: Turn, perform: @escaping AppActionExecution.Perform, snapshot: DoorNotesSnapshot,
         batchExecution: AppActionExecution) {
        self.tally = tally
        self.turn = turn
        self.perform = perform
        self.snapshot = snapshot
        self.batchExecution = batchExecution
    }
}
