import SenseCore
import MacNerves
import Foundation
import PersistenceCore
import NativeAgentCore
import NativeAgentShared
import DeskCore
// Blueprint: | `AppToolExecutor+AppDoor.swift` | Resolve mounted visible input and route admitted calls, deeds, actions and undo replay, an undo's ending written on the change it took back before it runs and as it ends (`UndoEndings`) |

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
    static func doorRetired(_ keys: [String]) -> JSONValue? {
        guard !keys.isEmpty else { return nil }
        return doorRefusal("retired_batch_keys", ToolNameAliases.scriptInstead(of: keys) + " Nothing was run.",
            remedy: "correct_arguments", "Send a script.", extra: ["unrecognised": .array(keys.map(JSONValue.string))])
    }
    static func doorBatchCorrection(_ entries: JSONValue, input: [String: JSONValue]) -> [String: JSONValue]? {
        let list: [JSONValue]
        switch entries {
        case .array(let calls): list = calls
        case .object: list = [entries]
        default: return nil
        }
        guard !list.isEmpty else { return nil }
        let shared = input.filter {
            !$0.key.hasPrefix("__") && !["actions", "preview", "expected_version", "say"].contains($0.key) && $0.value != .null
        }
        var calls: [JSONValue] = []
        for entry in list {
            guard case .object(let given) = entry else { return nil }
            var call = ToolNameAliases.doorCall("app", given)
            guard call.keys.allSatisfy({ ToolNameAliases.appDoorKeys.contains($0) || $0.hasPrefix("__") }),
                  shared.allSatisfy({ call[$0.key] == nil || call[$0.key] == .null || call[$0.key] == $0.value }) else {
                return nil
            }
            call.merge(shared) { current, supplied in current == .null ? supplied : current }
            if call["args"] != nil, call["args"] != .null,
               !["action", "page", "item", "find", "script"].contains(where: { !JSONValue.trimmedScalarTextOrEmpty(call[$0]).isEmpty }) {
                return nil
            }
            calls.append(.object(call))
        }
        var call: [String: JSONValue] = ["actions": .array(calls)]
        for key in ["preview", "expected_version", "say"] { call[key] = input[key] }
        return call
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

    private static func itemCorrection(_ item: AppAction) -> JSONValue {
        doorRefusal("item_route", "\(item.id) is a page item. Nothing ran.",
            remedy: "correct_route", "Read it with page and item.", next: item.input)
    }

    @concurrent static func doorActionCorrection(_ name: String, input: [String: JSONValue], root: URL, turn: Turn) async throws -> JSONValue? {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let item = AppActions.discoveryItem(key) {
            return itemCorrection(item)
        }
        let defaultRoot = PersistenceCore.defaultDataRoot()
        let isDefaultRoot = root == defaultRoot
        guard let action = try AppActions.namedAction(key, dataRoot: root, turn: turn) else {
            guard !isDefaultRoot, try AppActions.namedAction(key, dataRoot: defaultRoot, turn: turn) != nil else { return nil }
            return doorRefusal("action_route", "That action name is unavailable in this data root. Nothing ran.",
                remedy: "find", "Use find to read the active action catalog.")
        }
        let args = if case .object(let args)? = input["args"] { args } else { [String: JSONValue]() }
        var call = ["action": JSONValue.string(action.id), "args": input["args"] ?? .object(args)]
        if action.argSpecs.contains(where: { $0.names.contains("query") }) {
            if call["args"] == .object([:]), case .string(let words)? = input["find"], !words.trimmingCharacters(in: .whitespaces).isEmpty {
                call["args"] = .object(["query": .string(words)])
            }
            if case .string(let words)? = call["args"] { call["args"] = .object(["query": .string(words)]) }
        }
        for key in ["preview", "expected_version"] { if let value = input[key] { call[key] = value } }
        TurnTraceBus.fireFromContext(kind: "shim.fired", payload: .object(["id": .string("T16"), "site": .string(
            "AppToolExecutor+AppDoor.swift:doorActionCorrection")]), turn: turn)
        let advice = try AppActions.callAdvice(action, input: call)
        let instruction = isDefaultRoot ? "Make next_call instead." : "Review try_instead and call the action explicitly."
        return doorRefusal("action_route", "\(action.id) is an action, called as app {action, args}. Nothing ran.",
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
            guard let text = button.stringValue else { return nil }
            let parts = text.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard let id = parts.first, !id.isEmpty else { return nil }
            return noteButton(id: id, label: parts.count > 1 && !parts[1].isEmpty ? parts[1] : id).map(JSONValue.string)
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
        guard var input = Self.doorVisibleInput(ToolNameAliases.withoutEmptyScript(rawInput), visible: presentation.visiblePageInput) else { return Self.unattachedFailure() }
        if turn.doorPreview != nil { input["preview"] = .bool(true) }
        let root = quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()
        let resolved = try await AppActions.resolvedAction(JSONValue.trimmedScalarTextOrEmpty(input["action"]), dataRoot: root, turn: turn)
        if rawInput["preview"] == nil, let bound = execution.invocation[BoundDoorAction.self],
           let admitted = bound.previewRead, bound.requested == input["action"]?.stringValue,
           let action = resolved?.action, admitted.id == action.id, admitted.tool == action.tool,
           action.runsInPreview(args: input["args"]?.objectValue ?? [:]) {
            input.removeValue(forKey: "preview")
        }
        if resolved == nil, let name = input["action"]?.trimmedString, let item = AppActions.discoveryItem(name.lowercased()) {
            return Self.itemCorrection(item)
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
    private func runAppDoorCall(input rawInput: [String: JSONValue], resolvedAction: AppActions.Resolution?,
        surface: String, inProcess: Bool, turn: Turn, execution: AppActionExecution) async throws -> JSONValue {
        var input = rawInput
        let workspace = ChatWorkspaceBinding.operation(turn: turn.unseeing, invocation: execution.invocation, jobs: agentJobs.store)
        if let saved = input.removeValue(forKey: "__undo_receipt") {
            return try await doorUndoReplay(saved, input: input, surface: surface, inProcess: inProcess, turn: turn, execution: execution)
        }
        if case .string? = input["item"], JSONValue.trimmedScalarTextOrEmpty(input["item"]).isEmpty { input.removeValue(forKey: "item") }
        let action = JSONValue.trimmedScalarTextOrEmpty(input["action"])
        if let resolvedAction, !JSONValue.trimmedScalarTextOrEmpty(input["item"]).isEmpty {
            return Self.doorRefusal("beside_action",
                "\(resolvedAction.action.id) is what runs, and a field beside it is not one of its arguments. Nothing was read or done.",
                remedy: "correct_arguments", "Put the action's own arguments inside args, as its args_schema names them.",
                extra: ["args_schema": resolvedAction.schema])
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
    private func doorRouteByName(_ route: AppDoorRoute) async throws -> JSONValue? {
        var input = route.input
        let action = route.action, workspace = route.workspace, root = route.root, scope = route.scope
        let surface = route.surface, inProcess = route.inProcess, turn = route.turn, execution = route.execution
        if action.isEmpty, JSONValue.trimmedScalarTextOrEmpty(input["page"]).isEmpty, !JSONValue.trimmedScalarTextOrEmpty(input["item"]).isEmpty,
           input[Self.doorScriptKey] != .bool(true), !scope.isEmpty,
           let page = await AgentWorkspaceNavigation.shared.lastDoorPage(dataRoot: root, scope: scope),
           page == "tools" {
            let item = JSONValue.trimmedScalarTextOrEmpty(input["item"])
            if try await Self.storedItem(item, root: root) != nil || item.lowercased() == "census" || item.hasPrefix("repairs:") { input["page"] = .string(page) }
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
                $0.value[itemName] != nil && AppActions.canOpenBare(page: $0.key, item: itemName)
            }.map { ($0.key, itemName) })
            var inboxPrefix: JSONValue?
            if let host = quietHost() {
                if let refusal = await host.inboxFence(verb: "read", input: ["id": .string(named)], turn: turn) {
                    guard case .object(let fields) = refusal else { return refusal }
                    if fields["reason"] == .string("ambiguous_id") { inboxPrefix = refusal }
                    else if fields["reason"] != .string("unknown_id") { return refusal }
                } else { owners["inbox"] = named }
            }
            if let desk = try await DeskStore(dataRoot: root).liveState().matching(named).first {
                owners["desk"] = desk.handle
            }
            let conversations = try await Self.doorStoreRead { try HumanConversationIndex.rows(dataRoot: root) }
            let ids = conversations.filter { $0["id"]?.stringValue.flatMap({ $0.isEmpty ? nil : $0 })?.caseInsensitiveCompare(named) == .orderedSame }
            var matches = ids.isEmpty ? SessionConversation.titled(named, in: conversations) : ids
            var conversationID = !ids.isEmpty
            if !conversationID, !matches.isEmpty,
               let exact = try await Self.doorStoreRead({ try SessionConversation.checkedRow(named, dataRoot: root) }) {
                matches = [exact]
                conversationID = true
            }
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
            if let inboxPrefix { return inboxPrefix }
            if !(await AgentWorkspaceNavigation.shared.issued(named, dataRoot: root, scope: scope)),
               await AgentScreen.classify(workspace: workspace, named, dataRoot: root, scope: scope) == .unknown,
               let shown = try await doorShownName(named, input: input, surface: surface, inProcess: inProcess, turn: turn, execution: execution) {
                return shown
            }
        }
        route.input = input
        return nil
    }
    @concurrent private static func storedItem(_ name: String, root: URL) async throws -> String? {
        try Parts(root: root).row(name, kind: nil)?["id"]?.stringValue
    }
    @MainActor
    private func doorRouteDeed(_ route: AppDoorRoute) async throws -> JSONValue? {
        var input = route.input
        let action = route.action, surface = route.surface, turn = route.turn, execution = route.execution
        for key in ToolNameAliases.retiredAppKeys where input[key] == .null { input.removeValue(forKey: key) }
        if let refused = Self.doorRetired(ToolNameAliases.retiredKeys(in: input)) { return refused }
        if case .array(let steps)? = input["actions"], let found = input["find"], found != .null {
            input["actions"] = .array(steps + [.object(["find": found])])
            input.removeValue(forKey: "find")
        }
        let valid = ToolNameAliases.appDoorKeys
        let stray = input.keys.filter { !valid.contains($0) && !$0.hasPrefix("__") }.sorted()
        if !stray.isEmpty {
            if stray.count == 1, action.isEmpty, let key = stray.first, let value = input[key],
               let correction = try await Self.doorActionCorrection(key, input: input.merging(["args": value]) { _, value in value },
                                                                   root: route.root, turn: turn) {
                return correction
            }
            return Self.doorRefusal("unknown_key",
                "app takes no \(stray.joined(separator: ", ")). Nothing was read or done.",
                remedy: "correct_arguments", "Use only the keys in valid; an action's own arguments go inside args.",
                extra: ["unrecognised": .array(stray.map(JSONValue.string)), "valid": .array(valid.sorted().map(JSONValue.string))])
        }
        if let entries = input["actions"], entries != .null {
            let beside = input.filter { !["actions", "say"].contains($0.key) && $0.value != .null }
            guard case .array(let list) = entries,
                  beside.keys.allSatisfy({ $0.hasPrefix("__") || ["preview", "expected_version", "because", "step"].contains($0) }) else {
                let corrected = Self.doorBatchCorrection(entries, input: input).map {
                    MacInjectionArgRedaction.redacted(tool: "app", input: $0, turn: turn)
                }
                return Self.doorRefusal("invalid_actions",
                    "actions is a list of app calls ({action, args}, {page[, item]} or {item}, each may add step and say) "
                    + "and takes only preview, expected_version, because, step and say beside it. Nothing was run.",
                    remedy: "correct_arguments", corrected == nil ? "Send the batch again in that form." : "Make next_call instead.",
                    next: corrected)
            }
            return try await doorMany(list, base: beside, turn: turn, execution: execution)
        }
        if let value = input["script"] {
            guard action.isEmpty else {
                return Self.doorRefusal("action_and_script",
                    "app takes an action or a script, not both. Nothing was run.", remedy: "correct_arguments",
                    "Call app again with only the action and its args, or only the script.")
            }
            guard case .string(let script) = value else {
                return Self.doorRefusal("invalid_script", "script must be a JavaScript function body. Nothing was run.",
                    remedy: "correct_arguments", "Use script:\"return [app.files.list({path:'docs'}), app.desk.read({})];\".")
            }
            return Self.previewApproval(await doorScript(script, input: input, surface: surface, turn: turn, execution: execution),
                                        preview: input["preview"] == .bool(true))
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
        if let (target, schema) = resolvedAction, let bound = execution.invocation[BoundDoorAction.self],
           bound.requested == input["action"]?.stringValue, let (key, values) = bound.plural, case .object(let args)? = input["args"],
           target.isFold || target.readOnly(args: args),
           let current = Self.doorPlural(target, args, schema: schema), current.0 == key, current.1 == values {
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
            result = try await runAppDoor(input: preview, surface: "chat", inProcess: true, turn: turn.unseeing, execution: preflight)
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
