import SenseCore
import MacNerves
import Foundation
import Synchronization
import PersistenceCore
import NativeAgentCore
import NativeAgentShared
import DeskCore
// Blueprint: | `AppToolExecutor+ActionReceipts.swift` | Execute admitted calls and settle receipts with owner observations |

extension AppToolExecutor {
    @MainActor
    func doorRun(_ door: DoorBoundCall) async throws -> (receipt: JSONValue, result: JSONValue) {
        let action = door.action, args = door.args, read = door.read, input = door.input, surface = door.surface, turn = door.turn
        let execution = door.execution, root = door.root, call = door.call, scope = door.scope, returnsVersion = door.returnsVersion
        if action.id == "ability.resume" {
            let result = Self.actionResult(await doorPartResume(args, preview: input["preview"] == .bool(true),
                surface: surface, root: root, turn: turn, execution: execution), action: action, args: args)
            return (result, result)
        }
        if action.id == "turn.plan" {
            let result = try await runFolded(action, input: call, surface: surface, turn: turn, execution: execution)
            let answer = Self.actionResult(result, action: action, args: args)
            return (answer, answer)
        }
        if action.isFold && !action.authored || action.id == "chat.list" {
            let result = Self.foldedResult(try await runFolded(action, input: call, surface: surface, turn: turn, execution: execution),
                guide: door.receipt["guide"],
                                          browser: action.tool.hasPrefix("browser."), tool: action.tool)
            let folded = Self.actionResult(result, action: action, args: args)
            guard returnsVersion, case .object(let fields) = folded else { return (folded, folded) }
            return (.object(await attachPageVersion(to: fields, scope: scope, surface: surface, turn: turn, execution: execution)), folded)
        }
        let snapshot = execution.notesSnapshot
        let watch = !read
        let notesBefore = if !watch { [(id: String, title: String)]?.none }
            else if let held = snapshot?.notes { held } else { await doorNotes(turn: turn) }
        let knocksBefore: Result<Set<String>, Error> = watch ? await Self.acceptedKnocks(root: root) : .success([])
        let presentation: (result: JSONValue, projected: Bool)
        var ownerAnswer: JSONValue?
        if action.id == AppActions.pageShow.id {
            let landed = Mutex<JSONValue?>(nil)
            do {
                presentation = try await CallBound.withinDoorLimit(deadlines: execution.deadlines) { deadlines in
                    var execution = execution
                    execution.deadlines = deadlines
                    let ownerResult = try await self.runFolded(action, input: call, surface: surface, turn: turn, execution: execution)
                    landed.withLock { $0 = ownerResult }
                    return await self.provePresentation(ownerResult, action: action, surface: surface, turn: turn, execution: execution)
                }
            } catch let ranOut as CallBound.RanOut {
                if case .object(var fields)? = landed.withLock({ $0 }), case .object(var observation)? = fields.removeValue(forKey: "_page_observation") {
                    fields["effects"] = .string("occurred")
                    observation.removeValue(forKey: "matches")
                    observation["reason"] = .string("The page landed; reading its content did not finish within the call's time.")
                    presentation = (Self.projectWorld(.object(fields), action: action, observation: observation), true)
                } else {
                    guard let receipt = Self.endedDispatch(ranOut, name: action.id, tool: "app", input: input)?.objectValue else { throw ranOut }
                    door.receipt.merge(receipt) { _, value in value }
                    return (.object(door.receipt), .object(receipt))
                }
            } catch {
                guard let receipt = Self.endedDispatch(error, name: action.id, tool: "app", input: input)?.objectValue else { throw error }
                door.receipt.merge(receipt) { _, value in value }
                return (.object(door.receipt), .object(receipt))
            }
        } else {
            let ownerResult = action.authored ? try await doorPart(action, call: call, input: input, surface: surface, root: root, turn: turn,
                execution: execution, observeOwnerResult: { ownerAnswer = $0 })
                : try await runFolded(action, input: call, surface: surface, turn: turn, execution: execution)
            presentation = (ownerResult, false)
        }
        var result = Self.actionResult(presentation.result, action: action, args: args)
        let surfacesChanged = if case .object(let fields) = result, case .array(let surfaces)? = fields["surfaces_changed"] {
            !surfaces.isEmpty
        } else { false }
        if execution.undoReceipt == nil, ["layout.write", "agent.recipe_write", "setting.set"].contains(action.id),
           case .object(var fields) = result, fields["changed"] == .bool(true) || surfacesChanged, ChatToolOutcome.outputLooksSuccessful(result),
           let session = turn.verifiedSessionID ?? input["__session_id"]?.scalarText, !session.isEmpty {
            fields["action"] = .string(action.id)
            do {
                try await AgentWorkspaceNavigation.shared.rememberUndo(.object(fields), dataRoot: root, scope: session)
                if fields["undo_unavailable"] == nil || fields["undo_unavailable"] == .null {
                    door.receipt["undo"] = .object(["action": .string("undo")])
                }
            }
            catch {
                fields["undo_unavailable"] = .string(error.localizedDescription)
                result = .object(fields)
            }
        }
        let notesAfter = watch ? await doorNotes(turn: turn) : nil
        if watch { snapshot?.notes = notesAfter }
        let knocksAfter: Result<Set<String>, Error> = watch ? await Self.acceptedKnocks(root: root) : .success([])
        let reply = ToolResult(Self.advisedRefusal(ChatToolOutcome.normalizedFailure(result, tool: action.tool),
            action: action, args: args))
        result = reply.payload
        door.receipt["status"] = .string(ChatToolOutcome.statusWord(reply.payload, verdict: reply.outcome))
        if case .object(let fields) = result {
            for key in ["execution", "changed", "effects", "effect", "read_only", "irreversible", "try_instead", "next_call"] {
                door.receipt[key] = fields[key]
            }
            if case .string(let status)? = fields["status"] { door.receipt["status"] = .string(status) }
            if Self.doorFloorReasons.contains(JSONValue.trimmedScalarTextOrEmpty(fields["reason"])) || fields["status"] == .string("needs_glass") {
                door.receipt[ToolResult.receiptOwner] = .string("person")
            }
        }
        let own = action.isCard ? "action" : "verb"
        if case .object(var fields) = result {
            if fields[own] != nil { fields[own] = .string(String(action.id.split(separator: ".").last ?? Substring(action.id))) }
            if presentation.projected {
                for key in ToolResult.worldReceiptFields { door.receipt[key] = fields.removeValue(forKey: key) }
            }
            door.receipt["result"] = .object(fields)
        } else {
            door.receipt["result"] = result
        }
        if case .object(let fields) = result,
           !ChatToolOutcome.outputLooksSuccessful(reply.payload, verdict: reply.outcome)
                || ChatToolOutcome.isWaitingApproval(reply.payload) || reply.isWaitingInteraction {
            let reason = JSONValue.trimmedScalarTextOrEmpty(fields["reason"])
            door.receipt["message"] = fields["message"]
            let waiting = JSONValue.trimmedScalarTextOrEmpty(fields["not_run_status"])
            if !reason.isEmpty, !reason.contains(" ") { door.receipt["reason"] = .string(reason) }
            if !waiting.isEmpty || Self.doorFloorReasons.contains(reason) {
                door.receipt["effects"] = .string("none")
                door.receipt["remedy"] = reply.remedy ?? .object([
                    "kind": .string(waiting == "approval_filed" ? "wait" : "none"),
                    "instruction": .string(waiting == "approval_filed"
                        ? "The owner has a card for it; it runs if they approve. Don't retry."
                        : "Nothing ran, and retrying changes nothing. Leave it for the user."),
                    "next_call": .null,
                ])
            } else {
                door.receipt["effects"] = fields["effects"] ?? .string(read ? "none" : "unknown")
                door.receipt["remedy"] = reply.remedy
            }
        }
        var raised: JSONValue = .string("unreadable: the inbox did not read before and after")
        if let notesBefore, let notesAfter {
            let seen = Set(notesBefore.map(\.id))
            raised = .array(notesAfter.filter { !seen.contains($0.id) }.map { .string("\($0.id): \($0.title)") })
        }
        if case .object(let fields) = result, fields["execution"] == .string("not_run"), let own = fields["side_effects"] {
            door.receipt[ToolResult.receiptSideEffects] = own
        } else if watch { door.receipt[ToolResult.receiptSideEffects] = .object([
            "notes_raised": raised,
            "knocks_delivered": Self.knocksDelivered(before: knocksBefore, after: knocksAfter),
            "not_observed": .string("A turn a card's answer wakes on its own (one handed back to this call is "
                + "result.continuation), and anything the app does after this call returns."),
        ]) }
        if returnsVersion { door.receipt = await attachPageVersion(to: door.receipt, scope: scope, surface: surface, turn: turn, execution: execution) }

        return (.object(door.receipt), ownerAnswer ?? result)
    }

    @MainActor
    private func attachPageVersion(to receipt: [String: JSONValue], scope: String, surface: String, turn: Turn,
                                   execution: AppActionExecution) async -> [String: JSONValue] {
        var fields = receipt
        do {
            guard let version = try await doorCurrentVersion(scope: scope, surface: surface, turn: turn, execution: execution) else {
                throw ToolFailureError("The page owner returned no current version for \(scope).", effects: .none, code: "page_version_unavailable")
            }
            fields["page_version"] = .string(version)
        } catch {
            fields["readback_failure"] = ChatToolOutcome.failure(error: error, tool: "app", effects: ToolFailureError.Effects.none)
            fields["readback_note"] = .string("""
                The action returned, but its page version could not be read. Read \(scope) to reconcile the result before continuing; do not repeat the \
                action.
                """)
        }
        return fields
    }

    private static func projectWorld(_ result: JSONValue, action: AppAction, observation: [String: JSONValue],
                                     leftBehind: JSONValue = .array([])) -> JSONValue {
        guard let read = action.proves, case .object(var receipt) = result else { return result }
        var observation = observation
        let matches = observation.removeValue(forKey: "matches")
        observation["action"] = .string(action.id)
        observation["read"] = .string(read)
        if ToolResult(result).outcome == .succeeded {
            if receipt["execution"] == nil { receipt["execution"] = .string("executed") }
            if matches != .bool(true) {
                let mismatch = matches == .bool(false)
                observation["owner_status"] = receipt["status"]
                receipt["status"] = .string(mismatch ? "failed" : "outcome_unknown")
                receipt["message"] = observation["reason"] ?? .string(mismatch
                    ? "The owner read showed a different outcome than requested."
                    : "The owner read did not confirm the requested outcome.")
                if mismatch {
                    receipt["failure_code"] = .string("postcondition_mismatch")
                    receipt["reason"] = receipt["message"]
                }
                if MacControlReceiptOutcome.projecting(envelope: result) == .succeeded {
                    observation["owner_verification"] = receipt["verification"]
                    receipt["verification"] = .string(mismatch ? MotorVerificationState.failed.rawValue : MotorVerificationState.unverified.rawValue)
                }
            }
        }
        receipt["world"] = .string(matches == .bool(true) ? "observed" : matches == .bool(false) ? "mismatch" : "unknown")
        receipt["world_evidence"] = .object(observation)
        receipt["left_behind"] = leftBehind
        return .object(receipt)
    }

    static func endedDispatch(_ error: any Error, name: String, tool: String, input: [String: JSONValue],
                              nextCall: JSONValue = .null) -> JSONValue? {
        guard let ended = CallBound.ended(error, name: name, nextCall: nextCall) else { return nil }
        let action = AppActions.pageShow
        guard error is CallBound.RanOut, ToolNameAliases.canonical(tool) == "app",
              JSONValue.trimmedStringOrEmpty(input["action"]).lowercased() == action.id,
              case .object(var fields) = ended else { return ended }
        let reason = "The call reached its deadline before the mounted destination was verified."
        fields["action"] = .string(action.id)
        fields["status"] = .string("outcome_unknown")
        fields["message"] = .string(reason)
        fields.removeValue(forKey: "error")
        fields.removeValue(forKey: "reason")
        return projectWorld(.object(fields), action: action, observation: ["reason": .string(reason)], leftBehind: .null)
    }

    static func proveFolded(_ result: JSONValue, tool: String, turn: Turn, execution: AppActionExecution) async -> JSONValue {
        guard case .object(var fields) = result else { return result }
        let deskOps = fields.removeValue(forKey: "_desk_ops")
        guard deskOps != nil || (tool == "act" && fields["detail"]?.objectValue?["foreground_readback"] != nil) else { return result }
        guard let id = ToolNameAliases.appAction(tool), let actions = try? AppActions.all,
              let action = AppActions.action(id, in: actions), action.tool == tool, action.proves != nil else { return .object(fields) }
        if let deskOps {
            var proofExecution = execution
            proofExecution.handsBack = true
            guard case .array(let ops) = deskOps,
                  let observation = await deskObservation(ops, turn: turn, execution: proofExecution) else { return .object(fields) }
            return projectWorld(.object(fields), action: action, observation: observation)
        }
        guard case .object(var detail)? = fields["detail"],
              case .object(var observation)? = detail.removeValue(forKey: "foreground_readback") else { return result }
        fields["detail"] = .object(detail)
        let residue = observation.removeValue(forKey: "left_behind") ?? .null
        return projectWorld(.object(fields), action: action, observation: observation, leftBehind: residue)
    }

    @MainActor
    func provePresentation(_ result: JSONValue, action: AppAction, surface: String, turn: Turn,
                           execution: AppActionExecution) async -> (result: JSONValue, projected: Bool) {
        guard case .object(var fields) = result,
              case .object(var observation)? = fields.removeValue(forKey: "_page_observation") else { return (result, false) }
        fields["effects"] = .string("occurred")
        if let seen = observation["seen"]?.objectValue, let pageID = seen["page"]?.stringValue {
            let item = seen["item"]?.stringValue ?? ""
            let pageItem = pageID == "chat" ? "" : item
            var input: [String: JSONValue] = ["page": .string(pageID)]
            if !pageItem.isEmpty { input["item"] = .string(pageItem) }
            observation["next_read"] = .object(input)
            if observation["matches"] == .bool(true) {
                observation.removeValue(forKey: "matches")
                guard let page = await doorPage(pageID).page else {
                    observation["reason"] = .string("The mounted page has no available door read.")
                    return (Self.projectWorld(.object(fields), action: action, observation: observation), true)
                }
                var reading = execution
                reading.handsBack = true
                do {
                    let document: DocumentSubject? = if pageID == "memories" {
                        switch MemoriesFaceTarget(row: item) {
                        case .memory(let id)?: .memory(id: id, rejected: false)
                        case .rejected(let id)?: .memory(id: id, rejected: true)
                        default: nil
                        }
                    } else { nil }
                    let read: JSONValue
                    if let document {
                        guard let host = quietHost() else {
                            observation["reason"] = .string("The mounted Memory document has no available owner read.")
                            return (Self.projectWorld(.object(fields), action: action, observation: observation), true)
                        }
                        let text = try await host.readDocument(document, surface: surface)
                        read = .object(["status": .string("ok"), "page": .string(pageID), "item": .string(item), "content": .string(text)])
                    } else {
                        read = try await doorRead(page: page, item: pageItem, surface: surface, turn: turn, execution: reading)
                    }
                    let reply = ToolResult(read)
                    let evidence = read.objectValue
                    let resolved = pageItem.isEmpty ? pageID : pageID + "/" + pageItem
                    if reply.outcome == .succeeded, reply.hasReadEvidence(completeOnly: true), let evidence,
                       let readPage = evidence["page"]?.stringValue, !readPage.isEmpty,
                       ["content", "settings", "guide"].contains(where: { key in
                           evidence[key] != nil && evidence[key] != .null
                       }) {
                        var readback = evidence.filter { ["page", "item", "resolved"].contains($0.key) }
                        if pageID == "chat", let conversation = evidence["content"]?.arrayValue?.first(where: {
                            $0.objectValue?["conversation"] != nil
                        })?.objectValue?["conversation"] {
                            readback["conversation"] = conversation
                            readback["item"] = conversation.objectValue?["id"]
                        }
                        observation["readback"] = .object(readback)
                        if readPage != pageID || evidence["resolved"]?.stringValue.map({ !$0.isEmpty && $0 != resolved }) == true {
                            observation["matches"] = .bool(false)
                        } else if item.isEmpty {
                            observation["matches"] = .bool(true)
                        } else if let readItem = readback["item"]?.stringValue, !readItem.isEmpty {
                            observation["matches"] = .bool(readItem == item)
                        } else {
                            observation["reason"] = .string("The page read did not identify the mounted item.")
                        }
                    } else {
                        let issue = evidence?["content"]?.arrayValue?.first(where: {
                            let part = ToolResult($0)
                            return part.carriesFailureEvidence || part.said("partial")
                        })
                        observation["reason"] = .string(ChatToolOutcome.explanation(read) ?? issue.flatMap(ChatToolOutcome.explanation)
                            ?? "The page read did not confirm the complete mounted destination.")
                    }
                } catch {
                    observation["reason"] = .string(error.localizedDescription)
                }
            }
        }
        return (Self.projectWorld(.object(fields), action: action, observation: observation), true)
    }

    private static let deskReadOps: Set<String> = ["close_item", "set_status", "set_blocked_on", "append_note", "work_log"]

    private static func deskObservation(_ ops: [JSONValue], turn: Turn, execution: AppActionExecution) async -> [String: JSONValue]? {
        guard ops.contains(where: { deskReadOps.contains($0.objectValue?["op"]?.stringValue ?? "") }) else { return nil }
        var rows: [JSONValue] = []
        var matches = true
        var gaps: [String] = []
        var reads: [String: JSONValue] = [:]
        for op in ops {
            guard let fields = op.objectValue, let handle = fields["handle"]?.stringValue, let id = fields["opId"] else {
                gaps.append("The Desk returned an incomplete committed operation identity.")
                continue
            }
            var row: [String: JSONValue] = ["handle": .string(handle), "op_id": id]
            do {
                let result: JSONValue
                if let held = reads[handle] { result = held } else {
                    guard let perform = execution.perform else {
                        gaps.append("The admitted Desk reader is unavailable for " + handle + ".")
                        rows.append(.object(row))
                        continue
                    }
                    result = ToolResult.stepAnswer(try await perform("desk_read", ["handle": .string(handle)], turn, execution))
                    reads[handle] = result
                }
                guard ToolResult(result).hasReadEvidence(), let record = result.objectValue?["record"]?.objectValue,
                      record["handle"] == .string(handle), record["stored_status"]?.stringValue != nil else {
                    gaps.append(ChatToolOutcome.explanation(result) ?? "The Desk did not return the exact record for " + handle + ".")
                    rows.append(.object(row))
                    continue
                }
                let expected: [String: JSONValue]
                switch fields["op"]?.stringValue {
                case "close_item": expected = ["stored_status": fields["status"] ?? .null]
                case "set_status": expected = ["stored_status": fields["status"] ?? .null, "waiting_on": fields["waitingOn"] ?? .null]
                case "add_ref" where fields["step_ref"] != nil: expected = ["step_ref": fields["step_ref"] ?? .null]
                case "set_blocked_on": expected = ["blocked_on": fields["blockedOn"] ?? .null]
                case "append_note", "work_log":
                    let text = (fields["text"] ?? fields["receipt"])?.stringValue
                    let stamped = (result.objectValue?["notes"]?.arrayValue ?? []).compactMap(\.objectValue).filter {
                        $0["timestamp"] == fields["ts"]
                    }
                    let held = stamped.contains { $0["text"]?.stringValue == text && $0["truncated"] != .bool(true) }
                    row["seen"] = .object(["handle": .string(handle), "note": .bool(held)])
                    if text == nil || fields["ts"] == nil { gaps.append("The Desk returned the note operation without its words.") }
                    else if !held, stamped.contains(where: { $0["truncated"] == .bool(true) })
                                || result.objectValue?["notes_has_more"] == .bool(true) {
                        gaps.append("The Desk read clips this note or holds more notes than it returned, so the note is not established.")
                    } else if !held { matches = false }
                    rows.append(.object(row))
                    continue
                default:
                    gaps.append("desk.read shows nothing that establishes a committed " + (fields["op"]?.stringValue ?? "unnamed") + " operation.")
                    rows.append(.object(row))
                    continue
                }
                let seen = Dictionary(uniqueKeysWithValues: expected.keys.map { ($0, record[$0] ?? .null) })
                row["expected"] = .object(expected)
                row["seen"] = .object(seen)
                if expected["blocked_on"] != nil, record["blocked_on"]?.arrayValue == nil {
                    gaps.append("The exact Desk read did not include its blocker list.")
                } else if let waiting = expected["waiting_on"], ToolDispatcher.boundedWorkContextValue(waiting) != waiting {
                    gaps.append("The Desk read clips a waiting party of this length.")
                } else if expected != seen {
                    let released = try await settledDeskBlockers(expected: expected, seen: seen, turn: turn)
                    if released.isEmpty { matches = false }
                    else { row["settled"] = .array(released.map(JSONValue.string)) }
                }
            } catch {
                gaps.append(error.localizedDescription)
            }
            rows.append(.object(row))
        }
        var observation: [String: JSONValue] = ["records": .array(rows)]
        if !matches { observation["matches"] = .bool(false) }
        if !gaps.isEmpty { observation["reason"] = .string(gaps.joined(separator: " ")) }
        else if rows.isEmpty { observation["reason"] = .string("The Desk returned no committed operation identity.") }
        else if matches { observation["matches"] = .bool(true) }
        return observation
    }

    private static func settledDeskBlockers(expected: [String: JSONValue], seen: [String: JSONValue], turn: Turn) async throws -> [String] {
        guard let prior = expected["blocked_on"]?.arrayValue?.compactMap(\.stringValue),
              let current = seen["blocked_on"]?.arrayValue?.compactMap(\.stringValue),
              prior.filter({ current.contains($0) }) == current else { return [] }
        let removed = prior.filter { !current.contains($0) }
        let store = ExperienceStore.at(turn.dataRoot)
        for blocker in removed {
            guard blocker.hasPrefix("exp:") else { return [] }
            let id = String(blocker.dropFirst(4))
            guard let experience = try await store.experience(id) else {
                throw ToolFailureError("The removed Desk blocker has no readable experience: " + id, effects: .none)
            }
            if experience.isOpen { return [] }
        }
        return removed
    }

    static func actionResult(_ result: JSONValue, action: AppAction, args: [String: JSONValue]) -> JSONValue {
        let result = advisedRefusal(result, action: action, args: args)
        let reply = ToolResult(result)
        var fields: [String: JSONValue] = if case .object(let fields) = reply.payload { fields } else { ["result": reply.payload] }
        if action.id == "ability.enable", fields["next_call"] == nil, ChatToolOutcome.outputLooksSuccessful(reply.payload, verdict: reply.outcome),
           !ChatToolOutcome.isWaitingApproval(reply.payload), !reply.isWaitingInteraction, let run = fields["run"]?.scalarText {
            fields["next_call"] = .object(["tool": .string("app"), "input": .object(["action": .string(run), "args": .object([:])])])
        }
        fields.merge(action.effectFields(args: args, result: fields)) { _, value in value }
        let status = JSONValue.trimmedScalarTextOrEmpty(fields["status"])
        let notRun = fields["not_run_status"] != nil || status == "not_run" || ChatToolOutcome.neverRan(result)
            || status == "refused" && fields["effects"] == .string("none")
            || ChatToolOutcome.isWaitingApproval(reply.payload) || reply.isWaitingInteraction
        let answered = reply.outcome == .unknown && reply.payload != .null && !notRun && action.readOnly(args: args)
            && fields["result_class"] != .string(ChatToolOutcome.ExactResultClass.unknown.rawValue)
            && !InlineInteractionNeed.isWaiting(result) && fields["effects_unknown"] != .bool(true)
            && (fields["dry_run"] ?? fields["dryRun"]) != .bool(true) && MacControlReceiptOutcome.projecting(envelope: result) == nil
        if answered { fields["result_class"] = .string(ChatToolOutcome.ExactResultClass.succeeded.rawValue) }
        if fields["execution"] == nil {
            fields["execution"] = .string(notRun ? "not_run" : reply.outcome == .succeeded || answered ? "executed" : "attempted")
        }
        if fields["execution"] == .string("not_run") {
            fields["effect"] = .string("none")
        }
        if action.id == "agent.read", fields["execution"] == .string("executed") {
            fields["effect"] = .string("none")
            fields["effects"] = .string("none")
            return .object(fields)
        }
        guard action.readOnly(args: args), !ChatToolOutcome.outputLooksSuccessful(reply.payload, verdict: reply.outcome),
              !ChatToolOutcome.isWaitingApproval(reply.payload), !reply.isWaitingInteraction, reply.outcome != .cancelled,
              !InlineInteractionNeed.isWaiting(result),
              fields["effects_unknown"] != .bool(true),
              fields["effects"] == nil || fields["effects"] == .string("unknown") || fields["effects"] == .string("none") else { return .object(fields) }
        fields["effects"] = .string("none")
        fields["outcome"] = .string("unmet")
        return .object(fields)
    }
    static func advisedRefusal(_ result: JSONValue, action: AppAction, args: [String: JSONValue]) -> JSONValue {
        let reply = ToolResult(result)
        guard !ChatToolOutcome.outputLooksSuccessful(reply.payload, verdict: reply.outcome),
              case .object(var fields) = reply.payload else { return result }
        if argumentAdmissionRefused(fields) { return result }
        if let advice = reply.remedy?.objectValue?["try_instead"] { fields["try_instead"] = advice }
        let ownedNext = reply.remedy?.objectValue?["next_call"]
        if fields["try_instead"] == nil, let call = ownedNext?.objectValue, call["tool"] == .string("app"),
           let input = call["input"]?.objectValue, input["action"] == .string(action.id) {
            fields["try_instead"] = .object(input)
        }
        if fields["try_instead"] == nil, action.id == "ability.save" { fields["try_instead"] = .null }
        let code = JSONValue.trimmedScalarTextOrEmpty(fields["failure_code"] ?? fields["reason"])
        if fields["try_instead"] == nil,
           fields["argument_path"]?.stringValue != nil || reply.remedy?.objectValue?["kind"] == .string("correct_arguments")
                || ["unknown_arg", "bad_input", "invalid_args", "invalid_arguments", "invalid_input"].contains(code) {
            do {
                let contract = try AppActions.discovery(action).objectValue ?? [:]
                fields["try_instead"] = AppActions.callAdvice(action, input: ["args": .object(args)], discovery: contract, requiresChange: true)
            } catch {
                fields["schema_failure"] = ChatToolOutcome.failure(error: error, tool: "app", effects: ToolFailureError.Effects.none)
            }
        }
        if fields["next_call"] == nil {
            if let ownedNext { fields["next_call"] = ownedNext }
            else if let advice = fields["try_instead"], let call = AppActions.determinedCall(advice) {
                fields["next_call"] = .object(["tool": .string("app"), "input": .object(call)])
            }
        }
        return .object(fields)
    }

    static func argumentAdmissionRefused(_ fields: [String: JSONValue]) -> Bool {
        fields["execution"] == .string("not_run") && fields["argument_path"] != nil && fields["accepted"] != nil
            && ["bad_input", "invalid_args", "unknown_save_argument"].contains(fields["reason"]?.stringValue ?? "")
    }

    static func foldedResult(_ result: JSONValue, guide: JSONValue?, browser: Bool = false, tool: String = "") -> JSONValue {
        if browser, case .string(let page) = result { return .string(browserSteps(page)) }
        let reply = ToolResult(result)
        guard case .object(var fields) = ToolNameAliases.appCallPointers(result) else { return result }
        if browser, case .string(let page)? = fields["page"] { fields["page"] = .string(browserSteps(page)) }
        if browser, case .string(let note)? = fields["readback_note"] { fields["readback_note"] = .string(browserSteps(note)) }
        if case .object(let next)? = fields["next"] { fields["next"] = .object(ToolNameAliases.doorArgs(tool, next)) }
        for key in ToolNameAliases.foldedProseKeys {
            if case .string(let text)? = fields[key], text.contains(" ") {
                fields[key] = .string(ToolNameAliases.foldedProse(text))
            }
        }
        if let guide, !reply.executionUnconfirmed,
           !ChatToolOutcome.outputLooksSuccessful(reply.payload, verdict: reply.outcome),
           !ChatToolOutcome.isWaitingApproval(reply.payload), !reply.isWaitingInteraction,
           !doorFloorReasons.contains(JSONValue.trimmedScalarTextOrEmpty(fields["reason"])) {
            fields["guide"] = guide
        }
        return .object(fields)
    }
    private static let browserTools = ToolNameAliases.foldedTools.filter { $0.key.hasPrefix("browser.") }
        .sorted { $0.key.count > $1.key.count }
    static func browserSteps(_ text: String) -> String {
        browserTools.reduce(text) { $0.replacingOccurrences(of: $1.key, with: "app " + $1.value) }
    }
    private static func acceptedKnocks(root: URL) async -> Result<Set<String>, Error> {
        do {
            return .success(Set(try await ForPerson.at(root).matters().filter { matter in
                matter.owes.contains { $0.key.hasPrefix("deliver:") && $0.value.phase == .accepted }
            }.map(\.id)))
        } catch { return .failure(error) }
    }

    private static func knocksDelivered(before: Result<Set<String>, any Error>,
                                        after: Result<Set<String>, any Error>) -> JSONValue {
        switch (before, after) {
        case (.success(let before), .success(let after)):
            return .int(Int64(after.subtracting(before).count))
        case (.failure(let error), _), (_, .failure(let error)):
            return ownedFailure(error, code: "attention_reading_unavailable", owner: "experiences",
                instruction: "Repair the reading of what is for the user before deciding whether another notification is needed.",
                next: ["page": .string("inbox")], effects: .unknown)
        }
    }
    @MainActor
    private func doorNotes(turn: Turn) async -> [(id: String, title: String)]? {
        guard let host = quietHost(),
              case .object(let list) = await host.inbox(verb: "list", input: [
                "filter": .string("all"), "limit": .int(200),
              ], turn: turn), case .array(let notes)? = list["notes"] else { return nil }
        return notes.compactMap { note in
            guard case .object(let row) = note, case .string(let id)? = row["id"] else { return nil }
            return (id, JSONValue.trimmedScalarTextOrEmpty(row["title"]))
        }
    }
}
