import SenseCore
import MacNerves
import Foundation
import PersistenceCore
import NativeAgentCore
import NativeAgentShared
import DeskCore
// Blueprint: | `AppToolExecutor+AppDoor.swift` | Resolve mounted visible input and route admitted calls, deeds, actions and undo replay |

extension AppToolExecutor {
    public static let doorToolNames = ToolDispatcher.alwaysOnCoreNames.sorted()
    static let doorInbox = QuietToolPage.inbox

    public static let doorDoctor = "Doctor (app {page:\"diagnostics\", item:\"doctor\"})"
    static func opensHomeItem(_ input: [String: JSONValue]) -> Bool {
        guard !JSONValue.trimmedScalarTextOrEmpty(input["item"]).isEmpty else { return false }
        let page = JSONValue.trimmedScalarTextOrEmpty(input["page"]).lowercased()
        return page.isEmpty || page == "home"
    }
    static let doorScriptKey = "__script"
    static func doorBatchAdvice(_ entries: JSONValue, input: [String: JSONValue]) throws -> JSONValue {
        func shape() throws -> JSONValue {
            guard let schema = appToolSchemas().first(where: { $0.name == "app" }) else {
                throw ToolFailureError("The app input schema is unavailable; repair the door declaration.", effects: .none)
            }
            return .array([.object(["input_schema": try JSONValue.parse(schema.parametersJSON),
                "supplied_input": .object(input.filter { !$0.key.hasPrefix("__") })])])
        }
        let list: [JSONValue]
        switch entries {
        case .array(let calls): list = calls
        case .object: list = [entries]
        default: return try shape()
        }
        guard (1...AppScriptRunner.actionLimit).contains(list.count) else { return try shape() }
        let shared = input.filter {
            !$0.key.hasPrefix("__") && !["actions", "preview", "expected_version"].contains($0.key) && !ToolNameAliases.appDeedKeys.contains($0.key)
                && $0.value != .null
        }
        var calls: [JSONValue] = []
        for entry in list {
            guard case .object(let given) = entry else { return try shape() }
            var call = ToolNameAliases.doorCall("app", given)
            guard call.keys.allSatisfy({ ToolNameAliases.appDoorKeys.contains($0) || ToolNameAliases.appStepKeys.contains($0) || $0.hasPrefix("__") }),
                  shared.allSatisfy({ call[$0.key] == nil || call[$0.key] == .null || call[$0.key] == $0.value }) else {
                return try shape()
            }
            call.merge(shared) { current, supplied in current == .null ? supplied : current }
            if call["args"] != nil, call["args"] != .null,
               !["action", "page", "item", "find", "script"].contains(where: { !JSONValue.trimmedScalarTextOrEmpty(call[$0]).isEmpty }) {
                return try shape()
            }
            calls.append(.object(call))
        }
        var call: [String: JSONValue] = ["actions": .array(calls)]
        for key in ["preview", "expected_version", "then_say", "with"] { call[key] = input[key] }
        return .object(call)
    }
    static func doorRefusal(_ reason: String, _ detail: String, remedy kind: String, _ instruction: String,
                            next: [String: JSONValue]? = nil, extra: [String: JSONValue] = [:]) -> JSONValue {
        var extra = extra
        if extra["try_instead"] == nil, ["correct_arguments", "correct_route"].contains(kind), let next {
            extra["try_instead"] = .object(next)
        }
        extra["remedy"] = .object([
            "kind": .string(kind), "instruction": .string(instruction),
            "next_call": next.map { .object(["tool": .string("app"), "input": .object($0)]) } ?? .null,
        ])
        return ChatToolOutcome.refusedBeforeRunning(code: reason, detail: detail, extra: extra)
    }
    static func ownedFailure(_ error: Error, code: String, owner: String, instruction: String,
                             next: [String: JSONValue], effects: ToolFailureError.Effects) -> JSONValue {
        if error is CancellationError { return ChatToolOutcome.failure(error: error, tool: "app", effects: effects) }
        let producer = ChatToolOutcome.failure(error: ToolFailureError(error.localizedDescription, effects: effects,
            owner: owner, nextCall: ToolFailureError.call("app", next), code: code, instruction: instruction,
            recovery: effects == .unknown ? .reconcile : .inspect), tool: "app")
        if error is ToolFailureError || error is SenseFailure {
            var failure = ChatToolOutcome.failure(error: error, tool: "app", effects: effects).objectValue ?? [:]
            if failure["status"] != .string("cancelled"), failure["remedy"] == nil || failure["remedy"] == .null {
                failure["remedy"] = producer.objectValue?["remedy"]
            }
            return .object(failure)
        }
        return producer
    }
    static func doorRefusal(_ reason: String, _ detail: String, owner: String, next: [String: JSONValue]? = nil,
                            tap: String? = nil, extra: [String: JSONValue] = [:]) -> JSONValue {
        var extra = extra
        extra["remedy"] = Repair.remedy(owner: owner,
            nextCall: next.map { .object(["tool": .string("app"), "input": .object($0)]) }, tap: tap)
        return failure(reason, detail, extra: extra)
    }

    @concurrent static func doorActionCorrection(_ name: String, input: [String: JSONValue], root: URL, turn: Turn) async throws -> JSONValue? {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let defaultRoot = PersistenceCore.defaultDataRoot()
        let isDefaultRoot = root == defaultRoot
        func candidate(in dataRoot: URL) throws -> AppAction? {
            try AppActions.action(key, dataRoot: dataRoot, turn: turn) ?? AppActions.pagePrefixedAction(key, dataRoot: dataRoot, turn: turn)
        }
        guard let action = try candidate(in: root) else {
            guard !isDefaultRoot, try candidate(in: defaultRoot) != nil else { return nil }
            return doorRefusal("action_route", "That action name is unavailable in this data root. Nothing ran.",
                remedy: "find", "Use find to read the active action catalog.")
        }
        let args = if case .object(let args)? = input["args"] { args } else { [String: JSONValue]() }
        var call = ["action": JSONValue.string(action.id), "args": input["args"] ?? .object(args)]
        if action.argSpecs.flatMap(\.names).contains("query") {
            if call["args"] == .object([:]), case .string(let words)? = input["find"], !words.trimmingCharacters(in: .whitespaces).isEmpty {
                call["args"] = .object(["query": .string(words)])
            }
            if case .string(let words)? = call["args"] { call["args"] = .object(["query": .string(words)]) }
        }
        for key in ["preview", "expected_version"] { if let value = input[key] { call[key] = value } }
        TurnTraceBus.fireFromContext(kind: "shim.fired", payload: .object(["id": .string("T16"), "site": .string(
            "AppToolExecutor+AppDoor.swift:doorActionCorrection")]), turn: turn)
        let advice = try AppActions.callAdvice(action, input: call,
            discovery: AppActions.discovery(action).objectValue ?? [:])
        let instruction = isDefaultRoot ? "Make next_call instead." : "Review try_instead and call the action explicitly."
        return doorRefusal("action_route", "Use try_instead's app call or declared argument shape. Nothing ran.",
            remedy: "correct_route", instruction, next: isDefaultRoot ? call : nil,
            extra: ["resolved": call["action"] ?? .null, "try_instead": advice])
    }
    static let doorFloorReasons: Set<String> = [
        "owners_call", "owner_only", "trust_mode_read_only", "trust_mode_unreadable", "owners_screen", "owner_is_in_it",
        "opens_for_owner", "owners_ears", "owners_draft",
        "not_yours_to_answer", "origin_unverifiable",
        "needs_person",
    ]
    static let doorItemReads = AppDoorNames.items

    static func doorButtons(_ note: JSONValue) -> JSONValue {
        guard case .object(var row) = note, case .array(let buttons)? = row["actions"] else { return note }
        row["actions"] = .array(buttons.compactMap { button -> JSONValue? in
            let text = button.scalarText ?? ""
            let parts = text.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            return noteButton(id: parts[0], label: parts.count > 1 ? parts[1] : parts[0]).map(JSONValue.string)
        })
        return .object(row)
    }
    public static func noteButton(id raw: String, label: String) -> String? {
        let id = InboxActionVocabulary.normalizedAction(raw.lowercased())
        guard !["view", "read", "reply"].contains(id) else { return nil }
        let seeds: [AppAction]
        do { seeds = try AppActions.seedActions }
        catch { return label + " · action catalog unavailable: " + error.localizedDescription + "; repair the catalog before using this button" }
        let action = seeds.first { $0.page == "inbox" && $0.label.caseInsensitiveCompare(label) == .orderedSame }
            ?? (["archive", "dismiss", "repair"].contains(id) ? seeds.first { $0.id == "inbox." + id } : nil)
        guard let action else { return "inbox.act(action: \"\(id)\") \(label)" }
        return action.id + (action.isPersonOwned ? " · the user's" : "")
    }

    @MainActor
    public func runSelfAppRoute(input: [String: JSONValue], surface: String, turn: Turn, execution: AppActionExecution) async -> JSONValue {
        do { return try await runAppDoor(input: input, surface: surface, inProcess: true, turn: turn, execution: execution) }
        catch { return ChatToolOutcome.failure(error: error, tool: "app") }
    }
    static func doorVisibleInput(_ input: [String: JSONValue], visible: [String: JSONValue]?) -> [String: JSONValue]? {
        if AppDoorNames.resolve(JSONValue.trimmedScalarTextOrEmpty(input["page"])) == "visible", input["action"] == nil {
            return visible.map { input.merging($0) { _, mounted in mounted } }
        }
        return input
    }

    @MainActor
    func runAppDoor(input rawInput: [String: JSONValue], surface: String, inProcess: Bool = false, turn: Turn,
        execution: AppActionExecution) async throws -> JSONValue {
        guard var input = Self.doorVisibleInput(rawInput, visible: presentation.visiblePageInput) else { return Self.unattachedFailure() }
        if turn.doorPreview != nil { input["preview"] = .bool(true) }
        let root = quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()
        let resolved = try await AppActions.resolvedAction(JSONValue.trimmedScalarTextOrEmpty(input["action"]), dataRoot: root, turn: turn)
        if rawInput["preview"] == nil, let bound = execution.invocation[BoundDoorAction.self],
           let admitted = bound.previewRead, bound.requested == input["action"]?.stringValue,
           let action = resolved?.action, admitted.id == action.id, admitted.tool == action.tool,
           action.runsInPreview(args: input["args"]?.objectValue ?? [:]) {
            input.removeValue(forKey: "preview")
        }
        let form: String?
        if let resolved {
            form = try resolved.action.arguments.projection(resolved.action).form.get()
        } else { form = nil }
        let result: JSONValue
        do {
            if execution.argumentPreflightOnly {
                guard let resolved else {
                    return Self.doorRefusal("unknown_action", "No action is called \(JSONValue.trimmedScalarTextOrEmpty(input["action"])). Nothing ran.",
                        remedy: "find", "Find the action's current name and argument schema before calling it.",
                        next: ["find": input["action"] ?? .string("")])
                }
                result = try await doorDo(resolved.action.id, resolved: resolved, input: input, surface: surface,
                    inProcess: inProcess, turn: turn, execution: execution)
            } else {
                result = try await runAppDoorCall(input: input, resolvedAction: resolved, surface: surface, inProcess: inProcess,
                    turn: turn, execution: execution)
            }
        } catch is CancellationError { throw CancellationError() }
        catch { result = ChatToolOutcome.failure(error: error, tool: "app") }
        guard let resolved, let form else { return result }
        let reply = ToolResult(result)
        var receipt = result.objectValue ?? ["result": result,
            "status": .string(ChatToolOutcome.statusWord(result, verdict: reply.outcome)),
            "execution": .string(reply.outcome == .succeeded ? "executed" : "attempted")]
        receipt["action"] = receipt["action"] ?? .string(resolved.action.id)
        receipt["argument_form"] = .string(form)
        if let bound = execution.invocation[BoundDoorAction.self], bound.requested == input["action"]?.stringValue, !bound.understood.isEmpty {
            receipt["understood"] = .string(bound.understood.joined(separator: "; "))
        }
        return .object(receipt)
    }
    @MainActor
    private func runAppDoorCall(input rawInput: [String: JSONValue], resolvedAction: (action: AppAction, discovery: [String: JSONValue])?,
        surface: String, inProcess: Bool, turn: Turn, execution: AppActionExecution) async throws -> JSONValue {
        var input = rawInput
        let workspace = ChatWorkspaceBinding.operation(turn: turn, invocation: execution.invocation, jobs: agentJobs.store)
        if let saved = input.removeValue(forKey: "__undo_receipt") {
            return try await doorUndoReplay(saved, input: input, surface: surface, inProcess: inProcess, turn: turn, execution: execution)
        }
        if case .string? = input["item"], JSONValue.trimmedScalarTextOrEmpty(input["item"]).isEmpty { input.removeValue(forKey: "item") }
        let action = JSONValue.trimmedScalarTextOrEmpty(input["action"])
        if let resolvedAction, !JSONValue.trimmedScalarTextOrEmpty(input["item"]).isEmpty {
            return Self.doorRefusal("beside_action",
                "\(resolvedAction.action.id) is what runs, and a field beside it is not one of its arguments. Nothing was read or done.",
                remedy: "correct_arguments", "Put the action's own arguments inside args, as its args_schema names them.",
                extra: resolvedAction.discovery.filter { $0.key == "args_schema" })
        }
        let root = quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()
        let scope = input["__session_id"]?.scalarText ?? turn.verifiedSessionID ?? ""
        let route = AppDoorRoute(input: input, action: action, resolvedAction: resolvedAction, workspace: workspace, root: root, scope: scope,
            surface: surface, inProcess: inProcess, turn: turn, execution: execution)
        if let routed = try await doorRouteByName(route) { return routed }
        if let routed = try await doorRouteDeed(route) { return routed }
        if let routed = try await doorRouteAction(route) { return routed }
        let result = try await doorRoutePage(route)
        guard case .program = turn.doorPreview, case .object(var read) = result,
              read["execution"] == nil, read["status"] == .string("ok") || read["status"] == .string("partial") else { return result }
        read["execution"] = .string("executed")
        read["effects"] = .string("none")
        return .object(read)
    }
    @MainActor
    private func doorUndoReplay(_ saved: JSONValue, input: [String: JSONValue], surface: String, inProcess: Bool, turn: Turn,
        execution: AppActionExecution) async throws -> JSONValue {
        let root = quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()
        let session = turn.verifiedSessionID ?? input["__session_id"]?.scalarText ?? ""
        guard !session.isEmpty, case .object(let receipt) = saved, receipt["action"] == input["action"],
              saved == (await AgentWorkspaceNavigation.shared.undoReceipt(dataRoot: root, scope: session)) else {
            return Self.failure("stale_undo", "That undo receipt is no longer this conversation's last change. Nothing was written.")
        }
        var undoExecution = execution
        undoExecution.undoReceipt = saved
        let result = try await runAppDoor(input: input, surface: surface, inProcess: inProcess, turn: turn, execution: undoExecution)
        if input["preview"] != .bool(true), ChatToolOutcome.outputLooksSuccessful(result), !ChatToolOutcome.isWaitingOnPerson(result) {
            await AgentWorkspaceNavigation.shared.clearUndo(saved, dataRoot: root, scope: session)
        }
        return result
    }
    @MainActor
    private func doorRouteByName(_ route: AppDoorRoute) async throws -> JSONValue? {
        var input = route.input
        let action = route.action, workspace = route.workspace, root = route.root, scope = route.scope
        let surface = route.surface, inProcess = route.inProcess, turn = route.turn, execution = route.execution
        if action.isEmpty, JSONValue.trimmedScalarTextOrEmpty(input["page"]).isEmpty, !JSONValue.trimmedScalarTextOrEmpty(input["item"]).isEmpty,
           input[Self.doorScriptKey] != .bool(true), !scope.isEmpty,
           let page = await AgentWorkspaceNavigation.shared.lastDoorPage(dataRoot: root, scope: scope),
           ["tools", "skills"].contains(page) {
            let item = JSONValue.trimmedScalarTextOrEmpty(input["item"])
            if try await Self.storedItem(item, page: page, root: root) != nil || item.lowercased() == "census" { input["page"] = .string(page) }
        }
        if let step = AppDoorNames.step(page: JSONValue.trimmedScalarTextOrEmpty(input["page"]), item: JSONValue.trimmedScalarTextOrEmpty(input["item"]),
                                        action: !JSONValue.trimmedScalarTextOrEmpty(input["action"]).isEmpty) {
            if step.page.isEmpty { input.removeValue(forKey: "page") } else { input["page"] = .string(step.page) }
            if let item = step.item { input["item"] = .string(item) }
            let result = try await runAppDoor(input: input, surface: surface, inProcess: inProcess, turn: turn, execution: execution)
            return AgentWorkspace.resolvedRead(result, as: step.label)
        }
        if action.isEmpty, JSONValue.trimmedScalarTextOrEmpty(input["page"]).isEmpty,
           case .string? = input["item"], !JSONValue.trimmedScalarTextOrEmpty(input["item"]).isEmpty {
            let named = JSONValue.trimmedScalarTextOrEmpty(input["item"])
            let itemName = named.lowercased()
            var owners = Dictionary(uniqueKeysWithValues: Self.doorItemReads.filter {
                $0.value[itemName] != nil && $0.key + "/" + itemName != AppActions.cognitionCapsuleRead?.id
            }.map { ($0.key, itemName) })
            let skillName = named.hasPrefix("skill:") ? String(named.dropFirst(6)).trimmingCharacters(in: .whitespaces) : named
            if let skill = try await Self.storedItem(skillName, page: "skills", root: root) { owners["skills"] = skill }
            if let host = quietHost() {
                if let refusal = await host.inboxFence(verb: "read", input: ["id": .string(named)], turn: turn) {
                    guard case .object(let fields) = refusal, fields["reason"] == .string("unknown_id") else { return refusal }
                } else { owners["inbox"] = named }
            }
            if let desk = try await DeskStore(dataRoot: root).liveState().matching(named).first {
                owners["desk"] = desk.handle
            }
            let conversations = try await Self.doorStoreRead { try HumanConversationIndex.rows(dataRoot: root) }
            let ids = conversations.filter { $0["id"]?.stringValue.flatMap({ $0.isEmpty ? nil : $0 })?.caseInsensitiveCompare(named) == .orderedSame }
            let conversationID = !ids.isEmpty
            let matches = conversationID ? ids : conversations.filter { $0["title"]?.stringValue.flatMap({ $0.isEmpty ? nil : $0 })?.caseInsensitiveCompare(
                named) == .orderedSame }
            guard matches.count <= 1 else {
                return Self.doorRefusal("ambiguous_item", "More than one conversation has that name.",
                    remedy: "choose_item", "Read chat.list, then use an exact conversation id.", next: ["action": .string("chat.list")])
            }
            if let row = matches.first { owners["chat"] = row["id"]?.stringValue.flatMap({ $0.isEmpty ? nil : $0 }) }
            if !owners.isEmpty, !conversationID, !(owners["desk"] != nil && named.lowercased().hasPrefix("desk.")),
               await AgentScreen.classify(workspace: workspace, named, dataRoot: root, scope: scope) != .unknown {
                owners["home"] = named
            }
            if owners.count > 1 {
                return Self.doorRefusal("ambiguous_item", "More than one page owns that item.",
                    remedy: "choose_page", "Read it with one of the listed pages and the same item.",
                    extra: ["pages": .array(owners.keys.sorted().map(JSONValue.string))])
            }
            if owners.count == 1, let (page, item) = owners.first {
                input["page"] = .string(page)
                input["item"] = .string(item)
                return AgentWorkspace.resolvedRead(try await runAppDoor(input: input, surface: surface, inProcess: inProcess, turn: turn, execution: execution),
                                         as: page + "." + item)
            }
            if let page = await doorPage(named).page {
                input["page"] = .string(page.id)
                input.removeValue(forKey: "item")
                return AgentWorkspace.resolvedRead(try await runAppDoor(input: input, surface: surface, inProcess: inProcess, turn: turn,
                    execution: execution), as: page.id)
            }
            if !(await AgentWorkspaceNavigation.shared.issued(named, dataRoot: root, scope: scope)),
               await AgentScreen.classify(workspace: workspace, named, dataRoot: root, scope: scope) == .unknown,
               let shown = try await doorShownName(named, input: input, surface: surface, inProcess: inProcess, turn: turn, execution: execution) {
                return shown
            }
        }
        route.input = input
        return nil
    }
    @concurrent private static func storedItem(_ name: String, page: String, root: URL) async throws -> String? {
        if page == "tools" { return try Parts(root: root).row(name, kind: nil)?["id"]?.stringValue }
        return try InstalledSkillInventory.match(name, in: InstalledSkillInventory.entries(dataRoot: root, includingSource: false))?.id
    }
    @MainActor
    private func doorRouteDeed(_ route: AppDoorRoute) async throws -> JSONValue? {
        var input = route.input
        let action = route.action, surface = route.surface, turn = route.turn, execution = route.execution
        for key in ToolNameAliases.appDeedKeys where input[key] == .null { input.removeValue(forKey: key) }
        if input["actions"] == nil || input["actions"] == .null, !action.isEmpty,
           ToolNameAliases.appDeedKeys.contains(where: { input[$0] != nil }) {
            var step: [String: JSONValue] = [:]
            for key in ["action", "args", "page", "item", "expect"] {
                if let value = input.removeValue(forKey: key), key == "expect" || value != .null { step[key] = value }
            }
            input["actions"] = .array([.object(step)])
        }
        if input["expect"] == .null || input["actions"] == nil || input["actions"] == .null { input.removeValue(forKey: "expect") }
        if case .array(let steps)? = input["actions"], let found = input["find"], found != .null {
            input["actions"] = .array(steps + [.object(["find": found])])
            input.removeValue(forKey: "find")
        }
        let deed = input["actions"] != nil && input["actions"] != .null
        let scripted = input["script"].map { $0 != .null && $0 != .string("") } ?? false
        let valid = deed || scripted ? ToolNameAliases.appDoorKeys.union(ToolNameAliases.appDeedKeys) : ToolNameAliases.appDoorKeys
        let stray = input.keys.filter { !valid.contains($0) && !$0.hasPrefix("__") }.sorted()
        if !stray.isEmpty {
            if stray.count == 1, action.isEmpty, let key = stray.first, let value = input[key],
               let correction = try await Self.doorActionCorrection(key, input: input.merging(["args": value]) { _, value in value },
                                                                   root: route.root, turn: turn) {
                return correction
            }
            return Self.doorRefusal("unknown_key",
                "app takes no \(stray.joined(separator: ", ")). Its keys are page, item, action, args, actions, preview, "
                + "expected_version, because, find, script and step. then_say and with go beside actions, a script, or an action with its expect; "
                + "expect goes beside that action or on a step inside actions. "
                + "For batch closing words, only a read used in a later step's argument or address may omit expect. An action's own arguments go inside args, "
                + "or beside action when the call has no args. Nothing was read or done.",
                remedy: "correct_arguments", "Use the keys listed in valid.",
                extra: ["unrecognised": .array(stray.map(JSONValue.string)), "valid": .array(valid.sorted().map(JSONValue.string))])
        }
        if let named = input["step"], named != .null, ToolNameAliases.stepWords("app", input: .object(input)) == nil,
           ToolNameAliases.doorCall("app", input)["step"] != nil {
            return Self.doorRefusal("bad_step",
                "step names this step in your own words, as the user sees it in your steps: one line of at most "
                + "\(ToolNameAliases.stepLimit) characters. Nothing was read or done.",
                remedy: "correct_arguments", "Give step a short line, or leave it out.",
                extra: ["argument_path": .string("step"), "given": .string(String((named.stringValue ?? "").prefix(ToolNameAliases.stepLimit)))])
        }
        if let entries = input["actions"], entries != .null {
            let beside = input.filter { $0.key != "actions" && $0.value != .null }
            guard case .array(let list) = entries,
                  beside.keys.allSatisfy({ $0.hasPrefix("__") || ["preview", "expected_version", "because", "step"].contains($0)
                      || ToolNameAliases.appDeedKeys.contains($0) }) else {
                let found = try Self.doorBatchAdvice(entries, input: input)
                let advice = found.objectValue.map { JSONValue.object(MacInjectionArgRedaction.redacted(tool: "app", input: $0, turn: turn)) } ?? found
                return Self.doorRefusal("invalid_actions",
                    "actions is a list of app calls ({action, args}, {page[, item]} or {item}, each may add expect, as, cleanup and step) "
                    + "and takes only preview, expected_version, because, step, then_say and with beside it. Nothing was run.",
                    remedy: "correct_arguments", "Use try_instead's actions call, or its declared shape with your supplied values.",
                    next: advice.objectValue, extra: ["try_instead": advice])
            }
            return try await doorMany(list, base: beside, turn: turn, execution: execution)
        }
        if let value = input["script"], value != .null, value != .string("") {
            guard action.isEmpty else {
                return Self.doorRefusal("action_and_script",
                    "app takes an action or a script, not both. Nothing was run.", remedy: "correct_arguments",
                    "Call app again with only the action and its args, or only the script.")
            }
            guard case .string(let script) = value else {
                return Self.doorRefusal("invalid_script", "script must be a JavaScript function body. Nothing was run.",
                    remedy: "correct_arguments", "Use script:\"return [app.files.list({path:'docs'}), app.desk.read({})];\".")
            }
            return await doorScriptClosing(script, input: input, surface: surface, turn: turn, execution: execution)
        }
        route.input = input
        return nil
    }
    @MainActor
    private func doorRouteAction(_ route: AppDoorRoute) async throws -> JSONValue? {
        let input = route.input, action = route.action, resolvedAction = route.resolvedAction, workspace = route.workspace
        let root = route.root, scope = route.scope, surface = route.surface, inProcess = route.inProcess, turn = route.turn
        let execution = route.execution
        if !action.isEmpty, resolvedAction == nil,
           input[Self.doorScriptKey] != .bool(true),
           await AgentScreen.classify(workspace: workspace, action, dataRoot: root, scope: scope) != .unknown {
            var item = input.filter { !["action", "page", "item"].contains($0.key) }
            item["item"] = .string(action)
            return try await runAppDoor(input: item, surface: surface, inProcess: inProcess, turn: turn, execution: execution)
        }
        if let target = resolvedAction?.action, let bound = execution.invocation[BoundDoorAction.self],
           bound.requested == input["action"]?.stringValue, let (key, values) = bound.plural, case .object(let args)? = input["args"],
           target.isFold || target.readOnly(args: args),
           let current = Self.doorPlural(target, args, discovery: resolvedAction?.discovery ?? [:]), current.0 == key, current.1 == values {
            TurnTraceBus.fireFromContext(kind: "shim.fired", payload: .object(["id": .string("T17"), "site": .string(
                "AppToolExecutor+AppDoor.swift:runAppDoor")]), turn: turn)
            return try await doorMany(values.map { .object(["args": .object(args.merging([key: $0]) { $1 })]) },
                                      base: input.filter { $0.key != "args" }, turn: turn, execution: execution)
        }
        if !action.isEmpty {
            var value = try await doorDo(action, resolved: resolvedAction, input: input, surface: surface, inProcess: inProcess, turn: turn,
                execution: execution)
            if let action = resolvedAction?.action, case .object(var fields) = value {
                if fields["execution"] == nil { fields["execution"] = .string("not_run") }
                var metadata = action.effectFields(args: input["args"]?.objectValue ?? [:], result: fields)
                if fields["execution"] == .string("not_run") { metadata["effect"] = .string("none") }
                fields.merge(metadata) { current, _ in current }
                value = .object(fields)
            }
            return Self.previewApproval(value, preview: input["preview"] == .bool(true))
        }
        return nil
    }

}

extension AppToolExecutor {
    func argumentRefusal(tool: String, input: [String: JSONValue], turn: Turn, execution: AppActionExecution) async -> JSONValue? {
        guard tool == "app", input["preview"] != .bool(true), input["action"] != nil else { return nil }
        var preview = input
        preview["preview"] = .bool(true)
        let result: JSONValue
        do {
            var preflight = execution
            preflight.argumentPreflightOnly = true
            result = try await runAppDoor(input: preview, surface: "chat", inProcess: true, turn: turn, execution: preflight)
        } catch { return ChatToolOutcome.failure(error: error, tool: "app", effects: ToolFailureError.Effects.none) }
        let reply = ToolResult(result)
        guard case .object(var fields) = reply.payload else {
            return ChatToolOutcome.failure(error: ToolFailureError("""
                Argument preflight returned no structured result. Repair the action contract before running it.
                """, effects: .none, code: "argument_preflight_failed"), tool: "app")
        }
        if case .string(let code)? = fields["would_refuse"] {
            fields["reason"] = .string(code)
            var words = JSONValue.trimmedScalarTextOrEmpty(fields["detail"])
            for prefix in ["Would refuse: \(code). ", "Would refuse: "] where words.hasPrefix(prefix) {
                words.removeFirst(prefix.count)
                break
            }
            if words.hasSuffix(" Nothing was done.") { words.removeLast(" Nothing was done.".count) }
            if !words.isEmpty { fields["detail"] = .string(words) }
            return Self.liveRefusal(fields)
        }
        return reply.outcome == .refused || fields["status"] == .string("failed")
            ? Self.liveRefusal(fields) : nil
    }

    private static func liveRefusal(_ preview: [String: JSONValue]) -> JSONValue {
        ChatToolOutcome.refusedBeforeRunning(owner: .object(preview.filter {
            !$0.key.hasPrefix("would_") && !["preview_scope", "checks_not_run", "approver"].contains($0.key)
        }))
    }
}
