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
        if let refused = Self.doorManyMalformed(entries) { return refused }
        var version: (page: String, token: String)?
        if let value = base["expected_version"], value != .null {
            guard let token = value.trimmedString, let separator = token.lastIndex(of: "@"), token.index(after: separator) < token.endIndex else {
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
        let snapshot = execution.notesSnapshot ?? DoorNotesSnapshot()
        var batchExecution = execution
        batchExecution.notesSnapshot = snapshot
        let outerBatch = snapshot.versions == nil
        if outerBatch { snapshot.versions = [:] }
        defer { if outerBatch { snapshot.versions = nil } }
        if let version { snapshot.versions?[version.page] = .string(version.token) }
        var shared = turn
        if shared[AnswerRoomPart.self] == nil { shared[AnswerRoomPart.self] = AnswerRoom(steps: entries.count) }
        let run = DoorManyRun(tally: DoorManyTally(entries: entries, base: base), turn: shared, perform: perform,
            snapshot: snapshot, batchExecution: batchExecution)
        for (index, entry) in entries.enumerated() {
            guard await doorManyStep(run, index: index, entry: entry) else { break }
        }
        run.tally.stopped = run.tally.stopped || Task.isCancelled
        let tally = run.tally
        return await settle { @MainActor [tally] in Self.doorManySettled(tally) }
    }
    static func doorManyMalformed(_ entries: [JSONValue]) -> JSONValue? {
        guard !entries.isEmpty else {
            return Self.doorRefusal("invalid_actions", "actions is empty. Nothing ran.",
                remedy: "correct_arguments", "Put at least one call in actions.")
        }
        return doorRetired(Set(entries.flatMap { ToolNameAliases.retiredStepKeys(in: $0.objectValue ?? [:]) }).sorted())
    }
    private static func doorManyWithdrawn(_ turn: Turn) async -> Bool {
        guard let session = turn.verifiedSessionID ?? turn.session else { return false }
        return await ChatTurnSteering.shared.withdrawsUnstarted(in: session, turn: turn)
    }

    @MainActor
    private static func doorManyAdmit(_ run: DoorManyRun) async -> Bool {
        if run.tally.stopped || Task.isCancelled { run.tally.stopped = true; return false }
        let turn = run.turn
        let arrival: (kind: WaitingArrival, crossed: Bool)? = if let session = turn.verifiedSessionID ?? turn.session {
            await ChatTurnSteering.shared.batchArrival(in: session, for: turn)
        } else { nil }
        let withdrawn = await doorManyWithdrawn(turn)
        if Task.isCancelled { run.tally.stopped = true; return false }
        if let arrival {
            run.tally.handedBack = .arrival(arrival.kind, crossed: arrival.crossed)
            return false
        }
        if withdrawn { run.tally.handedBack = .ownerWithdrawal; return false }
        return true
    }

    @MainActor
    private func doorManyStep(_ run: DoorManyRun, index: Int, entry: JSONValue) async -> Bool {
        let base = run.tally.base, turn = run.turn, perform = run.perform
        let snapshot = run.snapshot, batchExecution = run.batchExecution
        guard await Self.doorManyAdmit(run) else { return false }
        var call = base.filter { $0.key != "expected_version" }
        do {
            guard case .object(let fields) = entry else {
                let reply = ToolResult(Self.doorRefusal("invalid_actions", "This step is not a call, so it did not run; the other steps have their own receipts.",
                    remedy: "correct_arguments", "Write the step as an object: {action, args}, {page[, item]} or {item}."))
                run.tally.receipts.append(reply)
                run.tally.receiptSteps.append(index + 1)
                if run.tally.barrier == nil { run.tally.barrier = (index + 1, "app", reply) }
                run.tally.nextIndex = index + 1
                return true
            }
            call.merge(fields) { $1 }
            call = try Self.doorBatchCall(call)
            if base["preview"] == .bool(true) { call["preview"] = .bool(true) }
            let requested = JSONValue.trimmedScalarTextOrEmpty(call["action"])
            let root = quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()
            let action = (try await AppActions.resolvedAction(requested, dataRoot: root, turn: turn))?.action
            var name: String {
                action?.id ?? ["action", "page", "item"].map { JSONValue.trimmedScalarTextOrEmpty(call[$0]) }.first(where: { !$0.isEmpty })
                    ?? (JSONValue.trimmedScalarTextOrEmpty(call["find"]).isEmpty ? "app" : "find " + JSONValue.trimmedScalarTextOrEmpty(call["find"]))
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
            if run.tally.barrier != nil, !readOnly {
                run.tally.notRun.append((index + 1, name))
                run.tally.nextIndex = index + 1
                return true
            }
            let page: String
            if action?.id == "setting.set", case .object(let args)? = call["args"] {
                let id = JSONValue.trimmedScalarTextOrEmpty(args["setting"])
                if id.lowercased().hasPrefix("phone.") { page = "pairing" }
                else { page = try await SettingsActions.setting(id: id, host: quietHost())?.page ?? "" }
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
            let reply = ToolResult(receipt)
            if call["actions"]?.arrayValue == nil {
                let bytes = (try? receipt.serialize(pretty: false).utf8.count) ?? 0
                turn[AnswerRoomPart.self]?.take(bytes)
                batchExecution.localImageSink?.round.include(textBytes: bytes)
            }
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
            run.tally.receipts.append(reply)
            run.tally.receiptSteps.append(index + 1)
            run.tally.nextIndex = index + 1
            if run.tally.barrier != nil, reads { run.tally.readsAfter.append(name + (landed ? "" : ", which did not land")) }
            if run.tally.barrier == nil, !landed, !Self.doorNotAdmitted(reply) {
                run.tally.barrier = (index + 1, name, reply)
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
    private static func doorManyVerdict(_ tally: DoorManyTally) -> (result: [String: JSONValue], first: String) {
        let entries = tally.entries, receipts = tally.receipts, receiptSteps = tally.receiptSteps, barrier = tally.barrier
        let stopped = tally.stopped, handedBack = tally.handedBack, notRun = tally.notRun, nextIndex = tally.nextIndex
        var pending: [JSONValue] = []
        let shown: [JSONValue] = zip(receipts, receiptSteps).map { reply, step in
            let value = LocalToolImage.collecting(reply.payload, into: &pending)
            guard case .object(var fields) = value else { return value }
            fields["step"] = .int(Int64(step))
            return .object(fields)
        }
        let speaking = receipts.first { ChatToolOutcome.isWaitingApproval($0.payload) || $0.isWaitingInteraction }
            ?? (receipts.allSatisfy { ChatToolOutcome.neverRan($0.payload) }
                ? receipts.first { InlineInteractionNeed.isWaiting($0.payload) } : nil)
        let (landed, partial, unresolved, previews, partRead) = receipts.reduce(into: (0, 0, 0, 0, 0)) { count, reply in
            let readPart = reply.hasReadEvidence()
                && !ChatToolOutcome.hasReadEvidence(reply.payload, completeOnly: true, withinPage: true, verdict: reply.outcome)
            if reply.outcome == .succeeded, !readPart || ActCame(reply).to == .done {
                count.0 += 1
                if readPart { count.4 += 1 }
            } else if reply.said("partial") || readPart { count.1 += 1 }
            else if reply.said("preview") { count.3 += 1 }
            else if reply.outcome == .unknown { count.2 += 1 }
        }
        let summary = "\(landed) of \(receipts.count) steps completed"
            + (partRead > 0 ? " (\(partRead) with incomplete coverage)" : "")
            + (partial > 0 ? ", \(partial) partially completed" : "") + "."
        let first = zip(receiptSteps, receipts).first { $0.0 < barrier?.index ?? Int.max && Self.doorNotAdmitted($0.1) }.map { step, reply in
            let why = ChatToolOutcome.explanation(reply.payload) ?? "its receipt gives no reason"
            return "Step \(step) (\(JSONValue.trimmedScalarTextOrEmpty(entries[step - 1].objectValue?["action"]))) did not run: " + why
                + (why.hasSuffix(".") ? " " : ". ") } ?? ""
        var result: [String: JSONValue] = [
            "status": .string(stopped ? (receipts.isEmpty ? "canceled" : "partial")
                : landed == receipts.count ? "ok" : previews == receipts.count ? "preview"
                : landed > 0 || partial > 0 || previews > 0 ? "partial" : unresolved > 0
                ? "outcome_unknown" : receipts.allSatisfy { $0.outcome == .refused } ? "refused" : "failed"),
            "receipts": .array(shown),
        ]
        if !first.isEmpty || partRead > 0 || landed != receipts.count || stopped || handedBack != nil { result["detail"] = .string(first + summary) }
        if stopped {
            result["outcome"] = .string("canceled")
            result["unrun"] = .array(notRun.map { entries[$0.index - 1] } + entries.dropFirst(nextIndex))
        }
        result["remedy"] = landed == 0 && partial == 0 && previews == 0 ? .object(["kind": .string("per_receipt"),
            "instruction": .string("Each receipt says why it did not land and what to do next."), "next_call": .null]) : nil
        if !stopped, handedBack == nil, case .object(let waiting)? = speaking?.payload,
           !receipts.contains(where: { $0.outcome.isFailure && !Self.doorNotAdmitted($0) }) {
            result = waiting.merging(["receipts": .array(shown)]) { _, value in value }
            if landed + partial > 0 {
                result["detail"] = .string(JSONValue.trimmedScalarTextOrEmpty(result["detail"])
                    + " " + summary)
            }
        }
        if partRead > 0 { result["partial"] = .bool(true) }
        LocalToolImage.continuing(pending, in: &result)
        return (result, first)
    }
    @MainActor
    private static func doorManySettled(_ tally: DoorManyTally) -> JSONValue {
        let entries = tally.entries, receipts = tally.receipts, stopped = tally.stopped, handedBack = tally.handedBack
        let barrier = tally.barrier, notRun = tally.notRun, readsAfter = tally.readsAfter, nextIndex = tally.nextIndex
        let verdict = doorManyVerdict(tally)
        var result = verdict.result
        if let barrier {
            let state = ChatToolOutcome.isWaitingApproval(barrier.reply.payload) || barrier.reply.isWaitingInteraction ? "is waiting on you"
                : barrier.reply.outcome == .refused ? "was refused" : "failed"
            let reason = ChatToolOutcome.explanation(barrier.reply.payload) ?? "The receipt gives no further reason."
            result["detail"] = .string(verdict.first + "Step \(barrier.index) (\(barrier.action)) \(state): \(reason)" + (reason.hasSuffix(".") ? "" : ".")
                + (notRun.isEmpty ? "" : " I skipped " + notRun.map(\.action).joined(separator: ", ") + ".")
                + (readsAfter.isEmpty ? "" : " I ran " + readsAfter.joined(separator: ", ") + " afterward.")
                + (state == "is waiting on you" && !notRun.isEmpty ? " A step that must not wait for the answer goes before step \(barrier.index)." : ""))
            let because = state == "failed" ? "failed" : state == "was refused" ? "refused" : "waiting"
            result["stopped_at"] = .object(["step": .int(Int64(barrier.index)), "because": .string(because)])
            result["not_run"] = .array(notRun.map { .object(["step": .int(Int64($0.index)), "action": .string($0.action)]) })
            result["steps_total"] = .int(Int64(entries.count))
        }
        if !stopped, let handedBack {
            if let failure = receipts.first(where: { $0.carriesFailureEvidence }) {
                result["remedy"] = failure.remedy ?? result["remedy"] ?? nil
                if case .ownerWithdrawal = handedBack { result["ok"] = .bool(false) }
            } else {
                result["status"] = .string(receipts.isEmpty ? "skipped" : "partial")
                result["remedy"] = nil
            }
            let (reason, why, next): (String, String, String) = switch handedBack {
            case .arrival(let arrival, let crossed):
                ("person_arrival", " A \(arrival.subject) is waiting.", crossed ? "" : " Read the \(arrival.subject) before deciding what to do next.")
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
            if result["reason"] == nil, let barrier, barrier.reply.outcome.isFailure,
               case .string(let code)? = barrier.reply.payload.objectValue?["reason"] {
                result["reason"] = .string(code)
            }
        }
        if !tally.ran.isEmpty { result["ran"] = .array(tally.ran.map(JSONValue.string)) }
        if tally.titles != tally.ran { result["ran_titles"] = .array(tally.titles.map(JSONValue.string)) }
        let endings = receipts.map(\.outcome)
        if !stopped, handedBack == nil, result["result_class"] == nil, !endings.contains(.unknown),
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
    var receipts: [ToolResult] = []
    var receiptSteps: [Int] = []
    var ran: [String] = []
    var titles: [String] = []
    var stopped = false
    enum HandBack: Sendable {
        case arrival(WaitingArrival, crossed: Bool)
        case ownerWithdrawal
    }
    var handedBack: HandBack?
    var barrier: (index: Int, action: String, reply: ToolResult)?
    var notRun: [(index: Int, action: String)] = []
    var readsAfter: [String] = []
    var nextIndex = 0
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
