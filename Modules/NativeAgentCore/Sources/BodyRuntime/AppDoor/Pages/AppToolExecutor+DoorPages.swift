import SenseCore
import MindCore
import MacNerves
import Foundation
import PersistenceCore
import NativeAgentCore
import NativeAgentShared
import DeskCore
// Blueprint: | `AppToolExecutor+DoorPages.swift` | Resolve the current sidebar page, page and item lookup, access and versions |

extension AppToolExecutor {
    @MainActor var doorPages: [QuietToolPage] { get async throws { [Self.doorInbox] + (try await presentation.pages) } }
    @MainActor var doorPageIndex: [String: QuietToolPage] { get async throws { try await Dictionary(doorPages.map { ($0.id, $0) }, uniquingKeysWith: { first,
        _ in first }) } }
    @MainActor func doorPage(_ raw: String) async -> (page: QuietToolPage?, pages: [QuietToolPage], failure: ToolFailureError?) {
        let key = AppDoorNames.resolve(raw)
        if key.isEmpty { return (nil, [], nil) }
        if key == "inbox" { return (Self.doorInbox, [], nil) }
        if key == "current", let page = presentation.currentPage { return (page, [], nil) }
        if let page = QuietToolPage.unindexed.first(where: { $0.id == key }) { return (page, [], nil) }
        let lookup = await presentation.page(named: key)
        return (key == "current" ? nil : lookup.page, [Self.doorInbox] + lookup.pages, lookup.failure)
    }

    static func doorItemRead(_ result: JSONValue, page: QuietToolPage, item: String) -> JSONValue {
        guard !item.isEmpty, case .object(let fields) = result, fields["status"] == .string("not_found") else { return result }
        if page.id == "chat" {
            return failure("unknown_item", "The Chat page found no conversation named \(item): it reads one by its id, archived and agent "
                + "conversations included, or by a title exactly one active conversation has. To read conversation \(item): app {action:\"chat.search\", "
                + "args:{session_id:\"\(item)\", sort:\"newest\", limit:12}}; to put it on screen: page.show {page:\"chat\", item:\"\(item)\"}.",
                extra: ["remedy": .object(["kind": .string("read_conversation"), "instruction": .string("Read that conversation; nothing was done."),
                    "next_call": .object(["tool": .string("app"), "input": .object(["action": .string("chat.search"), "args": .object([
                        "session_id": .string(item), "sort": .string("newest"), "limit": .int(12)])])])])])
        }
        return failure("unknown_item", "Nothing named \(item) is on the \(page.title) page now; app {page:\"\(page.id)\"} lists what is.",
            extra: ["remedy": .object(["kind": .string("read_page"), "instruction": .string("Read the page without item; nothing was done."),
                "next_call": .object(["tool": .string("app"), "input": .object(["page": .string(page.id)])])])])
    }

    @MainActor
    func doorRoutePage(_ route: AppDoorRoute) async throws -> JSONValue {
        let input = route.input, workspace = route.workspace, root = route.root, scope = route.scope
        let surface = route.surface, inProcess = route.inProcess, turn = route.turn, execution = route.execution
        let find = JSONValue.trimmedScalarTextOrEmpty(input["find"])
        let page = JSONValue.trimmedScalarTextOrEmpty(input["page"])
        var item = JSONValue.trimmedScalarTextOrEmpty(input["item"])
        let pageLookup = await doorPage(page)
        let pageOwner = pageLookup.page
        if !page.isEmpty, item.isEmpty, pageOwner == nil,
           let correction = try await Self.doorActionCorrection(page, input: input, root: root, turn: turn) {
            return correction
        }
        if item.hasPrefix("guide:"), page.isEmpty || pageOwner == nil,
           let named = (try await AppActions.resolvedAction(String(item.dropFirst("guide:".count)), dataRoot: root, turn: turn))?.action, named.page != "*" {
            var call = input
            call["page"] = .string(named.page)
            call["item"] = .string("guide:" + named.id)
            return try await runAppDoor(input: call, surface: surface, inProcess: inProcess, turn: turn, execution: execution)
        }
        if page.isEmpty, !item.isEmpty, let correction = try await Self.doorActionCorrection(item, input: input, root: root, turn: turn) {
            return correction
        }
        let homeItem = Self.opensHomeItem(input)
        if input[Self.doorScriptKey] == .bool(true), input["item"].map({ $0 != .null }) == true,
           homeItem || pageOwner == nil {
            return Self.doorRefusal("action_required",
                "A script opens an item only on a real page; a home item can send or change something. Nothing was read or done.",
                remedy: "none", "Call the item's named action through app instead.")
        }
        if homeItem, input["preview"] == .bool(true) || !JSONValue.trimmedScalarTextOrEmpty(input["expected_version"]).isEmpty {
            if item.lowercased().hasSuffix(".say") {
                var args: [String: JSONValue]
                switch input["args"] {
                case .object(let supplied)?: args = supplied
                case nil, .null?: args = [:]
                default:
                    return Self.doorRefusal("invalid_args", "Message arguments must be an object. Nothing was sent.",
                        remedy: "correct_arguments", "Use agent.message with its named arguments and preview:true.")
                }
                args["agent"] = .string(String(item.dropLast(4)))
                return Self.doorRefusal("item_not_previewable",
                    "Use agent.message to preview an agent message. Nothing was sent.",
                    remedy: "correct_route", "Make next_call with the message text and preview:true.",
                    next: ["action": .string("agent.message"), "args": .object(args), "preview": .bool(true)])
            }
            return Self.doorRefusal("item_not_previewable",
                "A home item opens or does what its name says at once; it takes no preview or expected_version. Nothing was read or done.",
                remedy: "correct_arguments",
                "Call app {item} again without preview or expected_version; open its room first to see what it does.")
        }
        if !find.isEmpty { return try await doorFind(find, turn: turn, execution: execution, scope: scope) }
        if turn.doorPreview != nil, page.isEmpty || page.lowercased() == "home" || SenseCorner(key: page) != nil {
            return Self.previewPage(page, item: item)
        }
        if homeItem || page.lowercased() == "home" {
            var call: [String: JSONValue] = [:]
            if !item.isEmpty { call["action"] = .string(item) }
            if case .object(let args)? = input["args"] {
                if let stray = args.keys.sorted().first(where: { !["text", "fields", "conversation", "expects_reply"].contains($0) }) {
                    return Self.failure("unknown_arg",
                        "A home item takes text, or an agent conversation label and expects_reply in args, not \(stray). Nothing was read or done.",
                        extra: ["argument_path": .string("args.\(stray)"), "remedy": .object(["kind": .string("correct_arguments"), "instruction": .string("""
                            Call app again with args {text, conversation?, expects_reply?} for an agent message, or none. Use an app action for named fields.
                            """), "next_call": .null])])
                }
                for (key, value) in args where value != .null { call[key] = value }
            }
            if input[Self.doorScriptKey] != .bool(true), !scope.isEmpty {
                try await AgentWorkspaceNavigation.shared.rememberDoorPage(nil, dataRoot: root, scope: scope)
            }
            return await doorHome(call, turn: turn, execution: execution)
        }
        if page.isEmpty {
            if input[Self.doorScriptKey] != .bool(true), !scope.isEmpty {
                try await AgentWorkspaceNavigation.shared.rememberDoorPage(nil, dataRoot: root, scope: scope)
            }
            return try await doorIndex(turn: turn, execution: execution)
        }
        if let corner = SenseCorner(key: page), let result = try await doorSenseRead(corner: corner, item: item, input: input, turn: turn,
            execution: execution) {
            return result
        }
        if pageOwner == nil {
            let root = quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()
            let scope = input["__session_id"]?.scalarText ?? turn.verifiedSessionID ?? ""
            let kind = await AgentScreen.classify(workspace: workspace, page, dataRoot: root, scope: scope)
            if kind != .unknown {
                let name = item.isEmpty ? page : item
                let itemKind = item.isEmpty ? kind : await AgentScreen.classify(workspace: workspace, item,
                    dataRoot: root, scope: scope)
                if kind == .read, itemKind == .read {
                    var call = input
                    call["page"] = .string("home")
                    call["item"] = .string(name)
                    return AgentWorkspace.resolvedRead(try await runAppDoor(input: call, surface: surface, inProcess: inProcess, turn: turn,
                        execution: execution),
                                             as: "home." + name)
                }
                return Self.doorRefusal("item_action", "That home name acts; a page only reads.", remedy: "open_item",
                    "Use item to invoke it explicitly.", next: ["item": .string(name)])
            }
        }
        if let failure = pageLookup.failure { throw failure }
        guard let resolved = pageOwner else {
            if item.isEmpty,
               let shown = try await doorShownName(page, input: input, surface: surface, inProcess: inProcess, turn: turn, execution: execution) {
                return shown
            }
            return Self.doorRefusal("unknown_page", "No page is called that, and no page shows a row by that name.", remedy: "select_page",
                "Choose a listed page. Open a row with app {page:\"<page>\", item:\"<row>\"}.",
                extra: ["requested": .string(page), "pages": .array(pageLookup.pages.map { .string($0.id) })])
        }
        if let refused = Self.doorPageArgsRefusal(input, resolved: resolved, item: item) { return refused }
        return try await doorRoutePageRead(route, page: page, item: item, resolved: resolved)
    }
    @MainActor
    private static func doorPageArgsRefusal(_ input: [String: JSONValue], resolved: QuietToolPage, item: String) -> JSONValue? {
        switch input["args"] {
        case .object(let args)?:
            let acceptsLimit = resolved.id == "chat" && !item.isEmpty && item != "actions" && !item.hasPrefix("guide:")
            let acceptsOffset = (resolved.id == "tools" || resolved.id == "make" && item.isEmpty)
                && item != "census" && item != "actions" && !item.hasPrefix("guide:")
            let allowed = Set((acceptsLimit ? ["limit"] : []) + (acceptsOffset ? ["offset"] : []))
            if let stray = args.keys.sorted().first(where: { !allowed.contains($0) }) {
                let subject = ["context": "conversation id", "agent_view": "room"][resolved.id]
                let named: String = { if case .string(let v)? = args[stray] { return v }; return item }()
                return Self.doorRefusal("unknown_arg", "A \(resolved.id) page read does not accept args.\(stray). Nothing was read.",
                    remedy: "correct_arguments", acceptsOffset ? "Pass args.offset (a nonnegative integer) to continue this \(resolved.title) read."
                        : acceptsLimit ? "Remove that argument; this conversation read accepts only args.limit (integer)."
                        : subject.map { "Name the \($0) as item: {page: \"\(resolved.id)\", item: \"<\($0)>\"}; without item it reads the one on screen." }
                        ?? "Read the page without args. Use find for action arguments.",
                    next: ["page": .string(resolved.id), "item": .string(subject == nil ? item : named),
                           "args": .object(args.filter { allowed.contains($0.key) })],
                    extra: ["argument_path": .string("args.\(stray)")])
            }
            if let offset = args["offset"] {
                guard case .int(let n) = offset, n >= 0 else {
                    return Self.doorRefusal("bad_input", "args.offset must be a nonnegative integer. Nothing was read.",
                        remedy: "correct_arguments", "Pass the next_offset from this \(resolved.title) read.", extra: ["argument_path": .string("args.offset")])
                }
            }
            if let limit = args["limit"], limit != .null,
               let problem = limit.schemaProblem(schema: .object(["type": .string("integer")]), path: "args.limit") {
                return Self.doorRefusal("bad_input", "\(problem.words). Nothing was read.",
                    remedy: "correct_arguments", "Pass an integer limit for this conversation read.",
                    extra: ["argument_path": .string(problem.path)])
            }
        case nil, .null?: break
        default:
            return Self.doorRefusal("invalid_args", "Page args must be an object. Nothing was read.",
                remedy: "correct_arguments", "Omit args, or pass only arguments this page read accepts.",
                extra: ["argument_path": .string("args")])
        }
        return nil
    }
    @MainActor
    private func doorRoutePageRead(_ route: AppDoorRoute, page: String, item: String, resolved: QuietToolPage) async throws -> JSONValue {
        let input = route.input, root = route.root, scope = route.scope
        let surface = route.surface, turn = route.turn, execution = route.execution
        if item == "actions" { return try await doorReadActionCatalog(resolved, asked: page, root: root, turn: turn) }
        let offset: Int64 = if case .int(let value)? = input["args"]?.objectValue?["offset"] { value } else { 0 }
        let result = Self.doorItemRead(try await doorRead(page: resolved, item: item, offset: Int(offset), surface: surface,
            turn: turn, execution: execution), page: resolved, item: item)
        guard case .object(var read) = result, read["status"] == .string("ok") || read["status"] == .string("partial") else { return result }
        if resolved.id == "tools", item != "census" {
            read["stopped_run_ids"] = .array(try await Self.doorStoreRead { try PartRunStore.waitingIDs(root: root).map(JSONValue.string) })
            read["resume_note"] = .string("""
                stopped_run_ids are saved targets for ability.resume; an empty list means none. Resume rechecks the seal, the ability and replayed reads.
                """)
        }
        if turn.doorPreview == nil, input[Self.doorScriptKey] != .bool(true), !scope.isEmpty {
            try await AgentWorkspaceNavigation.shared.rememberDoorPage(resolved.id, dataRoot: root, scope: scope)
        }
        read["version"] = try read["version"] ?? .string(Self.doorVersion(asked: resolved.id, item: item, read))
        if page != resolved.id, read["resolved"] == nil { read["resolved"] = .string(resolved.id) }
        if item.isEmpty, let items = Self.doorItemReads[resolved.id] {
            read["item_reads"] = .array(items.sorted { $0.key < $1.key }.map { .string("\($0.key): \($0.value)") })
        }
        if resolved.id == "chat", case .object(let composer)? = read["item"],
           let id = composer["conversation"]?.scalarText {
            let args: [String: JSONValue] = if case .object(let given)? = input["args"] { given } else { [:] }
            read["conversation"] = await ConversationReader.open(turn: turn, id: id,
                limit: args["limit"]?.scalarText.flatMap { Int($0) },
                dataRoot: quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot())
        }
        if resolved.id == "chat", item.isEmpty, let asking = turn.verifiedSessionID, !asking.isEmpty {
            let onScreen: String? = if case .object(let composer)? = read["item"] { composer["conversation"]?.scalarText } else { nil }
            if onScreen != asking {
                read["this_conversation"] = .object(["session_id": .string(asking),
                    "note": .string("""
                        The conversation this request came from. \"This chat\" means this one; omit session_id or pass this id. Other conversations here are \
                        what the user has on screen.
                        """)])
            }
        }
        let hasSettings = if case .array(let rows)? = read["settings"] { !rows.isEmpty } else { false }
        let actions = try await Self.doorPageActions(resolved.id, hasSettings: hasSettings, dataRoot: root, turn: turn)
        if !actions.isEmpty {
            let allAbilities = resolved.id == "tools"
            read["page_actions"] = .object([
                "ids": .array(actions.compactMap { $0.hasDeclaredPage || allAbilities ? .string($0.id) : nil }),
                "read": .object(["page": .string(resolved.id), "item": .string("actions")]),
            ])
        }
        Self.addDoorPageGuides(actions, page: resolved.id, to: &read)
        return Self.pageReadResult(page: resolved.id, fields: read)
    }

    @MainActor
    private func doorReadActionCatalog(_ page: QuietToolPage, asked: String, root: URL, turn: Turn) async throws -> JSONValue {
        var read: [String: JSONValue] = ["status": .string("ok"), "title": .string(page.title), "item": .string("actions")]
        if asked != page.id { read["resolved"] = .string(page.id) }
        let hasSettings: Bool
        do {
            hasSettings = try !SettingsActions.settings(forPage: page.id, host: quietHost()).isEmpty
        } catch {
            hasSettings = false
            read["status"] = .string("partial")
            read["settings_catalog"] = ChatToolOutcome.failure(error: error, tool: "app", effects: ToolFailureError.Effects.none)
        }
        let actions = try await Self.doorPageActions(page.id, hasSettings: hasSettings, dataRoot: root, turn: turn)
        read["actions"] = .array(actions.map { .string($0.line) })
        read["preview_examples"] = .array(try actions.filter { $0.irreversible && $0.page != "*" }.prefix(1).compactMap {
            if case .object(let discovery) = try AppActions.discovery($0) { discovery["example"] } else { nil }
        })
        Self.addDoorPageGuides(actions, page: page.id, to: &read)
        return Self.pageReadResult(page: page.id, fields: read)
    }

    private static func addDoorPageGuides(_ actions: [AppAction], page: String, to read: inout [String: JSONValue]) {
        let guides = actions.filter { $0.id == "mac.act" }
        if !guides.isEmpty {
            read["guide_reads"] = .object(Dictionary(uniqueKeysWithValues: guides.map {
                ($0.id, .object(["page": .string(page), "item": .string("guide:" + $0.id)]))
            }))
            read["guide_note"] = .string(guides.map {
                """
                    Only before \($0.id) actions, read app {page:\"\(page)\", item:\"guide:\($0.id)\"}. Plain reads (mac.look, mac.system_info, \
                    mac.volume with no args) need no guide.
                    """
            }.joined(separator: " "))
        }
    }
}
