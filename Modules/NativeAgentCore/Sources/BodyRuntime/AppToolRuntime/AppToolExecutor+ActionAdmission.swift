import SenseCore
import MindCore
import MacNerves
import Foundation
import PersistenceCore
import NativeAgentCore
import NativeAgentShared
import DeskCore
// Blueprint: | `AppToolExecutor+ActionAdmission.swift` | Action resolution, binding, ownership and preview |

extension AppToolExecutor {
    @MainActor
    func doorDo(_ id: String, resolved: (action: AppAction, discovery: [String: JSONValue])?, input: [String: JSONValue], surface: String,
        inProcess: Bool, turn: Turn, execution: AppActionExecution) async throws -> JSONValue {
        // Who decided the call is on every receipt the door returns, a read's and a refusal's too: the user when their own act is this exact
        // call, else the agent.
        func stamped(_ result: JSONValue) -> JSONValue {
            guard case .object(var fields) = result, fields["decided_by"] == nil else { return result }
            let decided = PermissionLaw.personDecided(tool: "app", input: ["action": .string(id), "args": input["args"] ?? .object([:])], turn: turn)
            fields["decided_by"] = .string(decided ? "person" : "agent")
            return .object(fields)
        }
        guard let resolved else {
            return stamped(try await doorDoBound(id, resolved: nil, input: input, surface: surface, inProcess: inProcess, turn: turn,
                execution: execution))
        }
        let binding = AppActions.boundArguments(resolved.action, input["args"]?.objectValue ?? [:], schema: resolved.discovery["args_schema"])
        var input = input
        if !binding.understood.isEmpty { input["args"] = .object(binding.args) }
        let result: JSONValue
        if input[Self.doorScriptKey] == .bool(true), let refusal = AppScriptRunner.secretRefusal(resolved.action, binding.args) {
            result = Self.doorRefusal(refusal.reason, refusal.detail, remedy: "correct_route",
                "Pass credentials in a single app action outside a script.")
        } else {
            do {
                result = try await doorDoBound(id, resolved: resolved, input: input, surface: surface, inProcess: inProcess, turn: turn,
                    execution: execution)
            } catch is CancellationError { throw CancellationError() }
            catch {
                // A throw that may have touched state was attempted, never "not run": a retry must read the effects first.
                var failed = ChatToolOutcome.failure(error: error, tool: "app")
                if case .object(var fields) = failed, fields["execution"] == nil, fields["effects"] != .string("none") {
                    fields["execution"] = .string("attempted"); failed = .object(fields)
                }
                result = failed
            }
        }
        let advised = Self.advisedRefusal(result, action: resolved.action, args: binding.args)
        let reply = ToolResult(advised)
        var receipt = advised.objectValue ?? ["result": advised, "action": .string(resolved.action.id),
            "status": .string(ChatToolOutcome.statusWord(advised, verdict: reply.outcome)),
            "execution": .string(reply.outcome == .succeeded ? "executed" : "attempted")]
        if !binding.understood.isEmpty { receipt["understood"] = .string(binding.understood.joined(separator: "; ")) }
        return stamped(.object(receipt))
    }

    @MainActor
    private func doorDoBound(_ id: String, resolved: (action: AppAction, discovery: [String: JSONValue])?, input: [String: JSONValue], surface: String,
        inProcess: Bool, turn: Turn, execution: AppActionExecution) async throws -> JSONValue {
        let root = quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()
        guard let action = resolved?.action else {
            return try await doorUnknownAction(id, input: input, root: root, turn: turn)
        }
        let ownsLever = if action.lever?.asks == true {
            try await SwiftNativeTrustCenter(dataRoot: root).agentOwnsLevers(turn: turn)
        } else { false }
        var receipt: [String: JSONValue] = [
            "action": .string(action.id), "page": .string(action.page), "label": .string(action.label),
            "owner": .string((action.lever?.holds(input["args"]?.objectValue ?? [:]) == true && !ownsLever) || PermissionLaw.personDecided(tool: "app", input: [
                "action": .string(action.id), "args": input["args"] ?? .object([:])], turn: turn) ? "person" : "agent"),
            "execution": .string("not_run"),
        ]
        if !action.partAction, action.page != "*", try AppActions.about(action) != nil {
            receipt["guide"] = .object(["page": .string(action.page), "item": .string("guide:" + action.id)])
        }
        let discovery = resolved?.discovery ?? [:]
        let door = DoorBoundCall(action: action, discovery: discovery, input: input, surface: surface, inProcess: inProcess, turn: turn,
            execution: execution, root: root, ownsLever: ownsLever, receipt: receipt)
        if let refused = try doorAdmitArguments(door) { return refused }
        if let owners = doorOwnersCall(door) { return owners }
        if let early = try await doorBindCall(door) { return early }
        if input["preview"] == .bool(true) { return try await doorPreview(door) }
        return try await doorRun(door)
    }

    @MainActor
    private func doorUnknownAction(_ id: String, input: [String: JSONValue], root: URL, turn: Turn) async throws -> JSONValue {
        if let partID = ToolNameAliases.authoredTool(id), let row = try Parts(root: root).row(partID),
           let status = row["status"]?.scalarText, status != "active" {
            let name = row["name"]?.scalarText ?? partID
            if status == "disabled" {
                do { _ = try CapabilityLifecycle.preservingOwnerOff(row, before: row, ownerAuthorized: true, preview: true, turn: turn) }
                catch { return Self.failure("part_disabled", "\(name) didn't run: \(error.localizedDescription)",
                                            extra: ["requested": .string(id), "id": .string(partID)]) }
            }
            // User-off and unknown-actor records remain the user's decision; only agent-off records are the agent's to restore.
            if status == "disabled", CapabilityLifecycle.requiresOwnerToEnable(isOff: true, disabledBy: row["disabledBy"]?.scalarText) {
                return Self.failure("part_disabled", "\(name) was switched off by the user; nothing ran.",
                    extra: ["remedy": Repair.why(owner: "ability \(partID): switched off by the user",
                                                 tap: "Tools page > \(name) > turn on"),
                            "requested": .string(id), "id": .string(partID)])
            }
            let hasCode = (row["candidateDigest"] ?? row["codeFingerprint"]) != nil
            let nextAction = hasCode ? "ability.read" : status == "disabled" ? "ability.restore" : "ability.enable"
            let reason = status == "disabled" ? "part_disabled" : "not_kept"
            let detail = hasCode ? """
                    \(name) is \(status == "disabled" ? "switched off" : "a draft, not kept yet"); nothing ran. Read its exact version before keeping it.
                    """
                : status == "disabled" ? "\(name) is switched off; nothing ran. ability.restore turns it back on."
                : "\(name) is a draft, not kept yet; nothing ran. ability.enable keeps it."
            let next: [String: JSONValue] = ["action": .string(nextAction), "args": .object(["id": .string(partID)])]
            let extra: [String: JSONValue] = ["requested": .string(id), "id": .string(partID)]
            if status == "unavailable" {
                return Self.doorRefusal(reason, detail, owner: "ability \(partID).status", next: next, extra: extra)
            }
            return Self.doorRefusal(reason, detail, remedy: "inspect", detail, next: next, extra: extra)
        }
        let qualified = JSONValue.trimmedScalarTextOrEmpty(input["page"]) + "." + id
        if let correction = try await Self.doorActionCorrection(qualified, input: input, turn: turn) {
            return correction
        }
        if let correction = try await Self.doorActionCorrection(id, input: input, turn: turn) {
            return correction
        }
        let advice = try await AppActions.callAdvice(id, input: input, pages: doorPageIndex, dataRoot: root,
                                                    memory: await actionIndex, turn: turn)
        return Self.doorRefusal("unknown_action", """
            No action is called \(id). try_instead names current actions and their argument shapes. actions is a top-level array of calls. A home \
            name or ref (desk.4, mail.find, an agent's name) opens with item.
            """,
            remedy: "find", """
                Choose a try_instead action using its schema and your values. Read a page's action list with {page, item:\"actions\"}; batch calls with \
                {actions:[{action,args}]}. Nothing was done.
                """,
            next: AppActions.determinedCall(advice),
            extra: ["requested": .string(id), "try_instead": advice])
    }

    @MainActor
    private func doorAdmitArguments(_ door: DoorBoundCall) throws -> JSONValue? {
        let action = door.action, discovery = door.discovery, input = door.input, execution = door.execution
        let properties = discovery["args_schema"]?.objectValue?["properties"]?.objectValue ?? [:]
        var acceptedNames: String { properties.isEmpty ? "no arguments" : properties.keys.sorted().joined(separator: ", ") }
        func badArgs(_ reason: String, _ detail: String, _ path: String, accepted: String) -> JSONValue {
            return ChatToolOutcome.refusedBeforeRunning(code: reason, detail: detail, extra: [
                "argument_path": .string(path), "accepted": .string(accepted),
            ])
        }
        let args: [String: JSONValue]
        switch input["args"] {
        case .object(let given)?:
            args = try Self.resolvingConversationPrefix(Self.normalizedCallArguments(action,
                properties["why"] == nil ? given.filter { $0.key != "why" } : given,
                schema: discovery["args_schema"], recordShims: door.turn.doorPreview == nil), dataRoot: door.turn.dataRoot)
        case nil, .null?: args = [:]
        default:
            return badArgs("invalid_args", "Pass args as an object. Nothing ran.", "args", accepted: acceptedNames)
        }
        let read = action.readOnly(args: args)
        let validationArgs = Self.doorValidationArgs(action, args)
        // Wake arguments live in input.wake; required call arguments must not refuse a wake.
        let woken = action.authored && execution.wake != nil
        guard let schema = discovery["args_schema"] else {
            throw ToolFailureError("\(action.id)'s input schema is unavailable. Nothing ran.", effects: .none,
                owner: "Tool catalog", code: "tool_schema_unavailable",
                instruction: "Repair this action's registered schema before calling it again.", recovery: .repair)
        }
        if !woken {
            do throws(DoorAdmissionError) {
                if execution.argumentPreflightOnly, action.isFold || read,
                   let (key, values) = Self.doorPlural(action, args, discovery: discovery) {
                    for value in values {
                        let scalar = Self.normalizedCallArguments(action, args.merging([key: value]) { $1 },
                            schema: schema, recordShims: false)
                        try DoorDecoder.check(Self.doorValidationArgs(action, scalar), schema: schema, path: "args")
                    }
                } else { try DoorDecoder.check(validationArgs, schema: schema, path: "args") }
            } catch {
                switch error {
                case .schemaUnavailable(let failure): throw failure
                case .badArguments(let problem):
                    if schema.objectValue?["additionalProperties"] == .bool(false),
                       let name = validationArgs.keys.filter({ properties[$0] == nil }).min() {
                        let path = "args." + name
                        let code = action.id == "ability.save" ? "unknown_save_argument" : "bad_input"
                        return badArgs(code, "\(path) is not accepted. Nothing ran.", path, accepted: acceptedNames)
                    }
                    let takes = problem.expected.trimmingCharacters(in: .whitespacesAndNewlines)
                    return badArgs("bad_input", "Correct \(problem.path)\(takes.isEmpty ? "" : ": it takes " + takes). Nothing ran.",
                                   problem.path, accepted: problem.expected)
                }
            }
        }
        if execution.argumentPreflightOnly {
            door.receipt["status"] = .string("preview")
            door.receipt["effects"] = .string("none")
            door.receipt["preview_scope"] = .string("public_arguments")
            return .object(door.receipt)
        }
        door.args = args
        door.read = read
        return nil
    }

    @MainActor
    private func doorOwnersCall(_ door: DoorBoundCall) -> JSONValue? {
        let action = door.action, args = door.args, input = door.input, turn = door.turn, ownsLever = door.ownsLever
        // Validate before a user-only preview can claim a callable target.
        let ownerRemedy: JSONValue = {
            let target = JSONValue.trimmedScalarTextOrEmpty(args["id"] ?? args["provider"])
            let tap: String
            switch action.id {
            case "inbox.open_on_mac": tap = "Inbox → \(target) → Open on Mac"
            case "inbox.approve": tap = "Today → \(target) → Approve"
            case "inbox.deny": tap = "Today → \(target) → Decline"
            case "provider.sign_in": tap = "Mac → Providers → Accounts → Add key or Sign in → protected entry"
            case "provider.disconnect": tap = "Providers → Accounts → \(target) → Disconnect"
            case "connector.on": tap = target.lowercased() == "telegram"
                ? "Connectors → Telegram → Enable Telegram" : "iPhone → Connectors → \(target) → Enabled"
            case "connector.disconnect": tap = "iPhone → Connectors → \(target) → Disconnect"
            case "telegram.disconnect": tap = "Connectors → Telegram → Disconnect Telegram"
            case "pairing.remove": tap = "Connectors → iPhone → \(target) → Remove"
            case "backup.restore": tap = "Trust → Advanced → Backups → \(target) → Restore"
            default: return .null // Actions owned by the agent never use this remedy.
            }
            return Repair.why(owner: action.id, tap: tap)
        }()
        let decided = PermissionLaw.personDecided(tool: "app", input: ["action": .string(action.id), "args": input["args"] ?? .object([:])],
            turn: turn)
        let ownersOnly = action.lever.map { $0.holds(input["args"]?.objectValue ?? [:]) && !decided && !$0.asks } ?? false
        if let lever = action.lever, lever.holds(input["args"]?.objectValue ?? [:]), !decided, !ownsLever, input["preview"] != .bool(true) {
            let why = lever.why
            door.receipt["owner"] = .string("person")
            door.receipt["why"] = .string(why)
            door.receipt["remedy"] = ownerRemedy
            func alternative(_ instruction: String, _ id: String, _ args: [String: JSONValue]) -> JSONValue {
                .object(["instruction": .string(instruction), "next_call": .object([
                    "tool": .string("app"), "input": .object(["action": .string(id), "args": .object(args)])])])
            }
            switch action.id {
            case "inbox.open_on_mac":
                door.receipt["alternatives"] = .array([
                    alternative("If you mean to decline the card, use inbox.not_now.", "inbox.not_now", args),
                    alternative("If the card is stale, archive it.", "inbox.archive", args)])
            case "connector.disconnect":
                door.receipt["alternatives"] = .array([alternative("To stop the connector without disconnecting it, turn it off.", "connector.off", args)])
            case "telegram.disconnect":
                door.receipt["alternatives"] = .array([alternative("To stop Telegram without removing its token, turn it off.", "setting.set",
                    ["setting": .string("telegram.enabled"), "value": .bool(false)])])
            default: break
            }
            let named = lever.name.isEmpty ? action.id : "\(lever.name) (\(action.id))"
            if lever.asks {
                // The agent's call of a lever a card can carry is the user's ask, never a bare refusal: this answer is the one a setting's
                // raise gives (`needs_person`), and the gate that admitted the call files the user's card for this exact call from it.
                // Their Approve replays it as their decision (`personDecided` above); their Decline leaves everything as it was.
                var ask = door.receipt
                ask["status"] = .string("needs_person")
                ask["reason"] = .string("owners_call")
                ask["effects"] = .string("none")
                ask["execution"] = .string("not_run")
                ask["detail"] = .string("\(named) is the user's to decide: \(why). Only their yes on a card for this exact call runs it; "
                    + "nothing was done.")
                return .object(ask)
            }
            let place = ownerRemedy.objectValue?["tap"]?.stringValue.map { " (\($0))" } ?? ""
            return Self.failure("owners_call", "\(named) is the user's own to do: \(why)\(place). No card can carry it, so nothing was "
                + "done; tell the user where they do it, and do not call it again.", extra: door.receipt)
        }
        door.ownerRemedy = ownerRemedy
        door.ownersOnly = ownersOnly
        return nil
    }

    /// The receipt names the call; it does not carry it again. An argument over 2 KB shows its head and size, so a call sent with a long
    /// list costs its result, its saved copy and the disk the list once, in the call itself.
    private static func receiptEcho(_ value: JSONValue) -> JSONValue {
        guard let text = try? value.serialize(pretty: false), text.utf8.count > 2048 else { return value }
        return .string(String(text.prefix(512)) + "… [\(text.utf8.count) bytes, as sent]")
    }

    @MainActor
    private func doorBindCall(_ door: DoorBoundCall) async throws -> JSONValue? {
        let action = door.action, args = door.args, read = door.read, input = door.input, surface = door.surface
        let inProcess = door.inProcess, turn = door.turn, execution = door.execution, root = door.root
        // Archive reasons must not use reason, which runners classify as the machine refusal code.
        if let reason = args["reason"]?.scalarText { door.receipt["reason_given"] = .string(String(reason.prefix(280))) }
        var call = action.binding.arguments(args)
        // The user's quoted request beside the call reaches an action that reads one (setting.set) when its args carry none; as a door key it
        // is no argument of the call, so the user's decision of the call still names it exactly.
        if action.binding.declaredArguments.contains("because"), args["because"] == nil, let because = input["because"] {
            call["__because"] = because
        }
        if input[Self.doorScriptKey] == .bool(true), call["structured"] == nil,
           action.argSpecs.flatMap(\.names).contains("structured") { call["structured"] = .bool(true) }
        if action.id == "mac.look", args["__sense_screen_frame"] != nil {
            let cursor = args.filter { ["app", "__sense_screen_frame", "__sense_text_offset"].contains($0.key) }
            call["__sense_address"] = .string(try JSONValue.object(cursor).serialize(pretty: false))
        }
        var shown = MacInjectionArgRedaction.redacted(tool: action.tool, input: call, turn: turn)
        for name in action.secretArgs where shown[action.rename[name] ?? name] != nil {
            shown[action.rename[name] ?? name] = .string("[redacted]")
        }
        door.receipt["underlying_call"] = .object(["input": .object(shown.mapValues(Self.receiptEcho))])
        let expected = JSONValue.trimmedScalarTextOrEmpty(input["expected_version"])
        let scope = expected.split(separator: "@", maxSplits: 1).first.map(String.init) ?? action.page
        let returnsVersion = !read && (!expected.isEmpty || action.page == "chat")
        if !expected.isEmpty {
            let scopeName = scope.split(separator: "/", maxSplits: 1).first.map(String.init)
            let scopePage: String? = if let scopeName { await doorPage(scopeName)?.id } else { nil }
            guard action.page == "*" || scopePage == action.page
                || (action.tool == "sense_lifecycle" && scope == "senses/" + JSONValue.trimmedScalarTextOrEmpty(args["sense_id"])) else {
                door.receipt["expected_version"] = .string(expected)
                return Self.doorRefusal("wrong_page_version",
                    "That version is from \(scopePage ?? scope), and \(action.id) is on \(action.page). Nothing was done.",
                    remedy: "reread", "Read \(action.id)'s current requirements before choosing its version.",
                    next: ["find": .string(action.id)], extra: door.receipt)
            }
            let current = try await doorCurrentVersion(scope: scope, surface: surface, turn: turn, execution: execution)
            guard current == expected else {
                door.receipt["expected_version"] = .string(expected)
                door.receipt["current_version"] = current.map(JSONValue.string) ?? .null
                let parts = scope.split(separator: "/", maxSplits: 1).map { JSONValue.string(String($0)) }
                var read: [String: JSONValue] = ["page": parts.first ?? .string(action.page)]
                if parts.count > 1 { read["item"] = parts[1] }
                if parts.first == .string("senses"), parts.count == 2 {
                    read = ["action": .string("sense.versions"), "args": .object(["sense_id": parts[1]])]
                }
                return Self.doorRefusal("stale_version", current == nil
                    ? "That version names nothing that reads now. Nothing was done."
                    : "\(scope) changed since that read. Nothing was done.",
                    remedy: "reread", "Read it again, check the action still fits, then pass the new version.",
                    next: current == nil ? ["find": .string(action.id)] : read, extra: door.receipt)
            }
        }
        if let session = input["__session_id"] { call["__session_id"] = session }
        if let address = input["__sense_address"] { call["__sense_address"] = address }
        if action.id == "ability.resume" {
            return Self.actionResult(await doorPartResume(args, preview: input["preview"] == .bool(true),
                surface: surface, root: root, turn: turn, execution: execution), action: action, args: args)
        }
        if action.authored, input["preview"] == .bool(true) {
            return Self.actionResult(await doorPartPreview(action, args: call.filter { !$0.key.hasPrefix("__") }, input: input,
                surface: surface, root: root, turn: turn, execution: execution), action: action, args: args)
        }
        guard execution.perform != nil || inProcess else {
            return Self.doorRefusal("door_unavailable",
                "This call did not come from inside a chat turn, so it has no gate to pass. Nothing was read or done.",
                remedy: "correct_arguments", "Call app from inside a chat turn; this caller cannot bind a chat by supplying a session id.")
        }
        door.call = call
        door.scope = scope
        door.returnsVersion = returnsVersion
        return nil
    }

    @MainActor
    private func doorPreview(_ door: DoorBoundCall) async throws -> JSONValue {
        let action = door.action, args = door.args, input = door.input, surface = door.surface, turn = door.turn
        let execution = door.execution, ownerRemedy = door.ownerRemedy, ownersOnly = door.ownersOnly
        var call = door.call
        if !execution.argumentPreflightOnly, action.tool == "mind_run",
           let verb = call["verb"]?.stringValue,
           verb == "dream" || MindClockVerb(rawValue: verb) != nil {
            call["preview"] = .bool(true)
            return try await runFolded(action, input: call, surface: surface, turn: turn, execution: execution)
        }
        door.receipt["status"] = .string("preview")
        door.receipt["checks_not_run"] = .array([
            "Live target existence, identity and eligibility unless explicitly checked below",
            "Connector authentication and macOS permission prompts",
            "File contents and sense views unless explicitly checked below",
            "Action-internal approval, execution, delivery and effect verification",
        ].map(JSONValue.string))
        door.receipt["preview_scope"] = .string(action.id == "backup.restore"
            ? "public_arguments_policy_and_backup_target" : ["read_file", "list_dir", "file_excerpt"].contains(action.tool)
                ? "public_arguments_policy_and_local_file_target" : "public_arguments_and_available_policy_checks")
        var refusal: JSONValue?
        var delegated: ContextExpandRoute.Target?
        if action.isFold, action.tool == "context_expand", ContextExpandRoute.hasDelegatedPrefix(in: call) {
            do {
                let admitted = try ToolArguments.admitted(call, tool: action.tool,
                    schema: AppActionBinding.declaredSchema(action.tool) ?? action.schema, wake: execution.wake, recordShims: false)
                if case .delegated(let target) = try ContextExpandRoute.translate(input: admitted) {
                    delegated = target
                    refusal = await execution.validate?(target.tool, target.input, turn)
                }
            } catch {
                refusal = ChatToolOutcome.failure(error: error, tool: action.tool)
            }
        } else {
            refusal = await foldedRefusal(action, input: call, surface: surface, turn: turn, execution: execution)
        }
        if let refused = refusal {
            let tool = delegated?.tool ?? action.tool
            refusal = Self.advisedRefusal(Self.foldedResult(ChatToolOutcome.normalizedFailure(refused, tool: tool),
                guide: nil, tool: tool), action: action, args: args)
        }
        if refusal == nil, ownersOnly, let why = action.lever?.why {
            door.receipt["owner"] = .string("person")
            door.receipt["why"] = .string(why)
            door.receipt["remedy"] = ownerRemedy
            door.receipt["would_refuse"] = .string("owners_call")
            door.receipt["detail"] = .string("Would refuse: that's the user's, \(why). Nothing was done.")
            return .object(door.receipt)
        }
        guard case .object(let refused)? = refusal, refused["status"] != .string("would") else {
            door.receipt["would_card"] = .bool(try await doorWouldCard(action, call: call, input: input, surface: surface, turn: turn,
                execution: execution, delegated: delegated))
            door.receipt["detail"] = .string("""
                Arguments and available preflight checks passed. See checks_not_run; this does not prove the action can run. Nothing was done.
                """)
            if case .object(let would)? = refusal {
                door.receipt.merge(would.filter { !["status", "detail"].contains($0.key) }) { $1 }
                door.receipt["detail"] = .string(JSONValue.trimmedScalarTextOrEmpty(would["detail"]) + " Nothing was done.")
            }
            return .object(door.receipt)
        }
        let glass = refused["status"] == .string("needs_glass")
        let failureCode = JSONValue.trimmedScalarTextOrEmpty(refused["failure_code"])
        let code = glass ? "needs_glass" : failureCode.isEmpty ? JSONValue.trimmedScalarTextOrEmpty(refused["reason"]) : failureCode
        let why = glass ? JSONValue.trimmedScalarTextOrEmpty(refused["reason"]) : ["detail", "message", "reason"]
            .map { JSONValue.trimmedScalarTextOrEmpty(refused[$0]) }.first { !$0.isEmpty } ?? ""
        // A change that is the user's to decide is not refused: the real call asks them on a card, and the preview says so.
        if refused["status"] == .string("needs_person") || (action.id == "setting.set" && code == "owners_call") {
            door.receipt["would_card"] = .bool(true)
            door.receipt["detail"] = .string("Would ask the user on a card. \(why) Nothing was done.")
            return .object(door.receipt)
        }
        door.receipt["would_refuse"] = .string(code)
        for (key, value) in refused where key.hasPrefix("would_") || ["versions", "tools", "argument_path", "backups", "remedy", "try_instead",
            "accepted", "ids", "providers"].contains(key) { door.receipt[key] = value }
        if glass || Self.doorFloorReasons.contains(code) {
            door.receipt["owner"] = .string("person")
            door.receipt["why"] = .string(why)
        }
        door.receipt["detail"] = .string("Would refuse: \(code). \(why) Nothing was done.")
        return .object(door.receipt)
    }
}
