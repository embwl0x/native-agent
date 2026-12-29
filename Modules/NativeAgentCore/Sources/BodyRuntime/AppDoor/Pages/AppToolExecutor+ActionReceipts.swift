import SenseCore
import MacNerves
import Foundation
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
        if action.isFold && !action.authored || action.id == "chat.list" {
            let result = Self.foldedResult(try await runFolded(action, input: call, surface: surface, turn: turn, execution: execution),
                guide: door.receipt["guide"],
                                          browser: action.tool.hasPrefix("browser."), tool: action.tool)
            var folded = Self.actionResult(result, action: action, args: args)
            if action.id == "files.trash", execution.undoReceipt == nil,
               let undo = UndoEndings.remember(&folded, action: action.id, session: turn.verifiedSessionID ?? input["__session_id"]?.scalarText, root: root, turn: turn),
               case .object(var fields) = folded {
                fields["undo"] = undo
                folded = .object(fields)
            }
            guard returnsVersion, case .object(let fields) = folded else { return (folded, folded) }
            return (.object(await attachPageVersion(to: fields, scope: scope, surface: surface, turn: turn, execution: execution)), folded)
        }
        let snapshot = execution.notesSnapshot
        let watch = !read
        let notesBefore = if !watch { [(id: String, title: String)]?.none }
            else if let held = snapshot?.notes { held } else { await Self.doorNotes(root: root) }
        let knocksBefore: Result<Set<String>, Error> = watch ? await Self.acceptedKnocks(root: root) : .success([])
        let presentation: (result: JSONValue, projected: Bool)
        var ownerAnswer: JSONValue?
        let ownerResult = action.authored ? try await doorPart(action, call: call, input: input, surface: surface, root: root, turn: turn,
            execution: execution, observeOwnerResult: { ownerAnswer = $0 })
            : try await runFolded(action, input: call, surface: surface, turn: turn, execution: execution)
        if action.id == AppActions.pageShow.id {
            presentation = await provePresentation(ownerResult, action: action, surface: surface, turn: turn, execution: execution)
        } else {
            presentation = (ownerResult, false)
        }
        var result = Self.actionResult(presentation.result, action: action, args: args)
        if ["layout.write", "agent.recipe_write", "setting.set", "make.remove"].contains(action.id) {
            let session = execution.undoReceipt == nil ? turn.verifiedSessionID ?? input["__session_id"]?.scalarText : nil
            door.receipt["undo"] = UndoEndings.remember(&result, action: action.id, session: session, root: root, turn: turn)
        }
        let notesAfter = watch ? await Self.doorNotes(root: root) : nil
        if watch { snapshot?.notes = notesAfter }
        let knocksAfter: Result<Set<String>, Error> = watch ? await Self.acceptedKnocks(root: root) : .success([])
        let reply = ToolResult(Self.advisedRefusal(ChatToolOutcome.normalizedFailure(result, tool: action.tool), action: action))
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
            let new = notesAfter.filter { !seen.contains($0.id) }
            if !new.isEmpty { await WaitingList.at(root).refresh().face.mark(new.map(\.id), turn: turn, dataRoot: root) }
            raised = .array(new.map { .string("\($0.id): \($0.title)") })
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

    static func proveFolded(_ result: JSONValue, tool: String, surface: String, turn: Turn, execution: AppActionExecution) async -> JSONValue {
        guard case .object(var fields) = result else { return result }
        guard let deskOps = fields.removeValue(forKey: "_desk_ops") else { return result }
        guard let id = ToolNameAliases.appAction(tool), let actions = try? AppActions.all,
              let action = AppActions.action(id, in: actions), action.tool == tool, action.proves != nil else { return .object(fields) }
        guard case .array(let ops) = deskOps,
              let observation = await deskObservation(ops, receipt: &fields, surface: surface, turn: turn.unseeing, execution: execution) else { return .object(fields) }
        return projectWorld(.object(fields), action: action, observation: observation)
    }

    @MainActor
    func provePresentation(_ result: JSONValue, action: AppAction, surface: String, turn: Turn,
                           execution: AppActionExecution) async -> (result: JSONValue, projected: Bool) {
        guard case .object(var fields) = result,
              case .object(var observation)? = fields.removeValue(forKey: "_page_observation") else { return (result, false) }
        fields["effects"] = .string("occurred")
        let landed = JSONValue.object(fields)
        func projected(_ evidence: [String: JSONValue]) -> (JSONValue, Bool) {
            (Self.projectWorld(landed, action: action, observation: evidence), true)
        }
        guard let seen = observation["seen"]?.objectValue, let pageID = seen["page"]?.stringValue else { return projected(observation) }
        let item = seen["item"]?.stringValue ?? ""
        var input: [String: JSONValue] = ["page": .string(pageID)]
        if pageID != "chat", !item.isEmpty { input["item"] = .string(item) }
        observation["next_read"] = .object(input)
        guard observation["matches"] == .bool(true) else { return projected(observation) }
        if item.isEmpty {
            observation["readback"] = .object(input)
            return projected(observation)
        }
        observation["matches"] = nil
        do {
            guard let host = quietHost() else { throw FaceWireError.disconnected }
            if pageID == "chat" {
                let engine = NativeAgentEngine.forRoot(host.dataRootOverride ?? PersistenceCore.defaultDataRoot())
                guard let session = try await engine.transcripts.readSessionIdentity(item) else {
                    observation["reason"] = .string("I couldn't find the mounted conversation in the conversation index.")
                    return projected(observation)
                }
                let conversation: JSONValue = .object(["id": .string(session.id), "title": .string(session.title)])
                observation["readback"] = .object(["page": .string(pageID), "item": .string(session.id), "conversation": conversation])
                observation["matches"] = .bool(session.id == item)
                return projected(observation)
            }
            guard let page = await doorPage(pageID).page else {
                observation["reason"] = .string("The mounted page has no available door read.")
                return projected(observation)
            }
            let document: DocumentSubject? = if pageID == "memories" {
                switch MemoriesFaceTarget(row: item) {
                case .memory(let id)?: .memory(id: id, rejected: false)
                case .rejected(let id)?: .memory(id: id, rejected: true)
                case .proposal(let id)?: .proposal(id)
                default: nil
                }
            } else { nil }
            let read: JSONValue
            if let document {
                let text = try await host.readDocument(document, surface: surface)
                read = .object(["status": .string("ok"), "page": .string(pageID), "item": .string(item), "content": .string(text)])
            } else {
                var reading = execution
                reading.handsBack = true
                let opened = try await doorRead(page: page, item: item, surface: surface, turn: turn.unseeing, execution: reading)
                read = opened.page.id == pageID && opened.item == item ? opened.result
                    : AgentWorkspace.resolvedRead(opened.result, as: opened.address)
            }
            let reply = ToolResult(read)
            let evidence = read.objectValue
            let resolved = pageID + "/" + item
            if reply.outcome == .succeeded, reply.hasReadEvidence(completeOnly: true), let evidence,
               let readPage = evidence["page"]?.stringValue, !readPage.isEmpty,
               ["content", "settings", "guide"].contains(where: { key in
                   evidence[key] != nil && evidence[key] != .null
               }) {
                let readback = evidence.filter { ["page", "item", "resolved"].contains($0.key) }
                observation["readback"] = .object(readback)
                if readPage != pageID || evidence["resolved"]?.stringValue.map({ !$0.isEmpty && $0 != resolved }) == true {
                    observation["matches"] = .bool(false)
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
        return projected(observation)
    }

    private static let deskReadOps: Set<String> = ["close_item", "set_status", "set_blocked_on", "append_note", "work_log"]

    private static func deskObservation(_ ops: [JSONValue], receipt: inout [String: JSONValue],
                                        surface: String, turn: Turn, execution: AppActionExecution) async -> [String: JSONValue]? {
        guard ops.contains(where: { deskReadOps.contains($0.objectValue?["op"]?.stringValue ?? "") }) else { return nil }
        var rows: [JSONValue] = []
        var matches = true
        var gaps: [String] = []
        var invocation = execution.invocation
        guard let door = invocation[AdmittingDoor.self] else { return ["reason": .string("The admitted Desk reader is unavailable.")] }
        invocation[BoundDoorAction.self] = nil
        invocation[ActionDescriptor.Bound.self] = nil
        invocation[ChatToolDispatchTracer.CheckedRisk.self] = nil
        let work = ChatTurnWork(handsBack: true, admissionOnly: true, toolInvocation: invocation)
        var allowed = Set<String>()
        for handle in Set(ops.compactMap({ $0.objectValue?["handle"]?.stringValue })) {
            do {
                let check = try await door.judgeCall(tool: "desk_read", input: ["handle": .string(handle)],
                                                              surface: surface, turn: turn, work: work)
                if check.objectValue?["status"] == .string("admitted") { allowed.insert(handle) }
                else { gaps.append(ChatToolOutcome.explanation(check) ?? "I could not read the Desk record for " + handle + ".") }
            } catch { gaps.append(error.localizedDescription) }
        }
        guard !allowed.isEmpty else { return ["reason": .string(gaps.isEmpty ? "No committed Desk handle." : gaps.joined(separator: " "))] }
        let state: DeskState
        do { state = try await DeskStore(dataRoot: door.dataRoot).liveState() }
        catch { return ["reason": .string(error.localizedDescription)] }
        let records = state.items.filter { allowed.contains($0.handle) }
        for op in ops {
            guard let fields = op.objectValue, let handle = fields["handle"]?.stringValue, let id = fields["opId"] else {
                gaps.append("The Desk returned an incomplete committed operation identity.")
                continue
            }
            var row: [String: JSONValue] = ["handle": .string(handle), "op_id": id]
            do {
                guard let item = records.first(where: { $0.handle == handle }) else {
                    if allowed.contains(handle) { gaps.append("I could not read the exact Desk record for " + handle + ".") }
                    rows.append(.object(row))
                    continue
                }
                if receipt["handle"] == .string(handle), receipt["alias"] == nil,
                   fields["op"] == .string("close_item") || receipt["note_at"] != nil {
                    receipt["alias"] = .string(item.alias)
                    receipt["project"] = .string(item.project)
                }
                let expected: [String: JSONValue], seen: [String: JSONValue]
                let status = JSONValue.string(item.status.rawValue)
                switch fields["op"]?.stringValue {
                case "close_item":
                    expected = ["stored_status": fields["status"] ?? .null]
                    seen = ["stored_status": status]
                case "set_status":
                    expected = ["stored_status": fields["status"] ?? .null, "waiting_on": fields["waitingOn"] ?? .null]
                    seen = ["stored_status": status, "waiting_on": item.waitingOn.map(JSONValue.string) ?? .null]
                case "add_ref" where fields["step_ref"] != nil:
                    expected = ["step_ref": fields["step_ref"] ?? .null]
                    let step = item.currentRefs.last { $0.kind.token == "step" }
                    seen = ["step_ref": step.map { .string($0.refId) } ?? .null]
                case "set_blocked_on":
                    expected = ["blocked_on": fields["blockedOn"] ?? .null]
                    seen = ["blocked_on": .array(item.blockedOn.map(JSONValue.string))]
                case "append_note", "work_log":
                    guard let text = (fields["text"] ?? fields["receipt"])?.stringValue, let stamp = fields["ts"]?.stringValue else {
                        gaps.append("The committed Desk note has no words or timestamp.")
                        rows.append(.object(row))
                        continue
                    }
                    let held = item.notes.contains { $0.ts == stamp && $0.text == text }
                    row["seen"] = .object(["handle": .string(handle), "note": .bool(held)])
                    if !held { matches = false }
                    rows.append(.object(row))
                    continue
                default:
                    gaps.append("desk.read shows nothing that establishes a committed " + (fields["op"]?.stringValue ?? "unnamed") + " operation.")
                    rows.append(.object(row))
                    continue
                }
                row["expected"] = .object(expected)
                row["seen"] = .object(seen)
                if expected != seen {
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
        let result = advisedRefusal(result, action: action)
        let reply = ToolResult(result)
        var fields: [String: JSONValue] = if case .object(let fields) = reply.payload { fields } else { ["result": reply.payload] }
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
    static func advisedRefusal(_ result: JSONValue, action: AppAction) -> JSONValue {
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

    private static func doorNotes(root: URL) async -> [(id: String, title: String)]? {
        (try? await ForPerson.at(root).inbox())?.map { ($0.id, $0.title) }
    }
}
