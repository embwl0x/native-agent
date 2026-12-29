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
        let name = AppDoorNames.resolve(raw)
        let key = name == "current" ? presentation.currentPage?.id ?? "" : name
        if key.isEmpty { return (nil, [], nil) }
        if key == "inbox" { return (Self.doorInbox, [], nil) }
        if let page = QuietToolPage.unindexed.first(where: { $0.id == key }) { return (page, [], nil) }
        let lookup = await presentation.page(named: key)
        return (lookup.page, [Self.doorInbox] + lookup.pages, lookup.failure)
    }

    static func doorItemRead(_ result: JSONValue, page: QuietToolPage, item: String) -> JSONValue {
        guard !item.isEmpty, case .object(let fields) = result, fields["status"] == .string("not_found") else { return result }
        func missing(_ detail: String, _ instruction: String, _ next: [String: JSONValue], kind: String = "read_page") -> JSONValue {
            failure("unknown_item", detail, extra: ["remedy": .object(["kind": .string(kind), "instruction": .string(instruction),
                "next_call": .object(["tool": .string("app"), "input": .object(next)])])])
        }
        if page.id == "chat" {
            return missing("I found no conversation named \(item). Chat takes an id (including archived and agent chats) or a unique active title.",
                "Search by id, or use page.show with page chat and the id as item to put it on screen.",
                ["action": .string("chat.search"), "args": .object(["session_id": .string(item), "sort": .string("newest"), "limit": .int(12)])],
                kind: "read_conversation")
        }
        let room = AppDoorNames.resolve(item)
        if AgentScreen.views[room] != nil {
            return missing("I can open \(room) from Home. It isn’t on \(page.title).",
                "Open the Home room outside a script.", ["page": .string("home"), "item": .string(room)])
        }
        return missing("I found no \(item) on \(page.title).", "Read the page without item to see what’s there.", ["page": .string(page.id)])
    }

    @MainActor
    func doorRoutePage(_ route: AppDoorRoute) async throws -> JSONValue {
        var input = route.input
        let workspace = route.workspace, root = route.root, scope = route.scope
        let surface = route.surface, inProcess = route.inProcess, turn = route.turn, execution = route.execution
        let find = JSONValue.trimmedScalarTextOrEmpty(input["find"])
        var page = JSONValue.trimmedScalarTextOrEmpty(input["page"])
        var item = JSONValue.trimmedScalarTextOrEmpty(input["item"])
        var pageLookup = await doorPage(page)
        if let pageOwner = pageLookup.page { item = PageAddress.item(item, on: pageOwner.id) }
        if !page.isEmpty, item.isEmpty, pageLookup.page == nil,
           let correction = try await Self.doorActionCorrection(page, input: input, root: root, turn: turn) {
            return correction
        }
        if let guide = AppActions.guideItem(item),
           let named = (try await AppActions.resolvedAction(guide.id, dataRoot: root, turn: turn))?.action, named.page != "*" {
            if pageLookup.page?.id != named.page {
                page = named.page
                input["page"] = .string(page)
                pageLookup = await doorPage(page)
                if let failure = pageLookup.failure { throw failure }
                guard pageLookup.page != nil else { return Self.unknownPageFailure(page, pages: pageLookup.pages.map(\.id)) }
            }
            item = "guide:" + named.id + (guide.topic.isEmpty ? "" : ":" + guide.topic)
        }
        let pageOwner = pageLookup.page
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
                remedy: "correct_route",
                "Use the named action behind it, which takes both, or read its room to see what it does.", next: ["find": .string(item)])
        }
        if !find.isEmpty { return try await doorFind(find, turn: turn, execution: execution, scope: scope) }
        if turn.doorPreview != nil, page.isEmpty || page.lowercased() == "home" || SenseCorner(key: page) != nil {
            return Self.previewPage(page, item: item)
        }
        if homeItem || page.lowercased() == "home" {
            var call: [String: JSONValue] = [:]
            if !item.isEmpty { call["action"] = .string(item) }
            if case .object(let args)? = input["args"] {
                let taken = AgentWorkspace.homeArguments
                if let stray = args.keys.sorted().first(where: { !taken.contains($0) && !($0 == "fields" && args[$0] == .null) }) {
                    return Self.failure("unknown_arg",
                        "A home item's args are \(taken.joined(separator: ", ")), not \(stray). Nothing was read or done.",
                        extra: ["argument_path": .string("args.\(stray)"), "remedy": .object(["kind": .string("correct_arguments"), "instruction": .string(
                            "Call app again with only those, or use the named action."), "next_call": .null])])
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
        if page.lowercased() == "current", pageOwner == nil, pageLookup.failure == nil {
            return Self.doorRefusal("app_window_unavailable", "I have no page in view.",
                remedy: "select_page", "Read the page index and name a page.", next: [:])
        }
        if pageOwner == nil {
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
                && item != "census" && !item.hasPrefix("repairs:") && item != "actions" && !item.hasPrefix("guide:")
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
    private func doorRoutePageRead(_ route: AppDoorRoute, page: String, item requestedItem: String, resolved source: QuietToolPage) async throws -> JSONValue {
        let input = route.input, root = route.root, scope = route.scope
        let surface = route.surface, turn = route.turn, execution = route.execution
        if requestedItem == "actions" { return try await doorReadActionCatalog(source, asked: page, root: root, turn: turn) }
        let offset: Int64 = if case .int(let value)? = input["args"]?.objectValue?["offset"] { value } else { 0 }
        let opened = try await doorRead(page: source, item: requestedItem, offset: Int(offset), surface: surface,
                                        turn: turn, execution: execution, opening: true)
        let resolved = opened.page, item = opened.item
        let result = Self.doorItemRead(opened.result, page: resolved, item: item)
        guard case .object(var read) = result, read["status"] == .string("ok") || read["status"] == .string("partial") else { return result }
        if resolved.id == "tools", item != "census", !item.hasPrefix("repairs:") {
            read["stopped_run_ids"] = .array(try await Self.doorStoreRead { try PartRunStore.waitingIDs(root: root).map(JSONValue.string) })
            read["resume_note"] = .string("""
                stopped_run_ids are saved targets for ability.resume; an empty list means none. Resume rechecks the seal, the ability and replayed reads.
                """)
        }
        if turn.doorPreview == nil, input[Self.doorScriptKey] != .bool(true), !scope.isEmpty {
            try await AgentWorkspaceNavigation.shared.rememberDoorPage(resolved.id, dataRoot: root, scope: scope)
        }
        read["version"] = try opened.version(read)
        let overview = resolved.id == "providers" && item.isEmpty && !turn.reach.isCode
        if let accounts = read["accounts"]?.arrayValue, let settings = read["settings"]?.arrayValue {
            read["settings"] = .array(settings.map { setting in
                guard case .object(var row) = setting, case .array(let choices)? = row["choices"], !choices.isEmpty else { return setting }
                let account = accounts.first(where: { $0.objectValue?["models"] == .array(choices) })
                if let id = account?.objectValue?["id"]?.stringValue {
                    row["choices_from_account"] = .string(id)
                } else if overview, row["id"]?.stringValue?.hasSuffix("_model") == true {
                    row["choice_count"] = .int(Int64(choices.count))
                } else { return setting }
                row["choices"] = nil
                return .object(row)
            })
        }
        if overview, let accounts = read["accounts"]?.arrayValue {
            read["accounts"] = .array(accounts.map { entry in
                guard case .object(var row) = entry, let models = row.removeValue(forKey: "models")?.arrayValue else { return entry }
                row["model_count"] = .int(Int64(models.count))
                return .object(row)
            })
            read["models_read"] = .string("Open providers with item <account id> for account.models and usage, or <setting id> for choices.")
        }
        if page != resolved.id || requestedItem != item { read["resolved"] = .string(opened.address) }
        if item.isEmpty, let items = Self.doorItemReads[resolved.id] {
            read["item_reads"] = .array(items.sorted { $0.key < $1.key }.map { .string("\($0.key): \($0.value)") })
        }
        if resolved.id == "chat", case .object(let composer)? = read["item"],
           let id = composer["conversation"]?.scalarText {
            let args: [String: JSONValue] = if case .object(let given)? = input["args"] { given } else { [:] }
            read["conversation"] = await ConversationReader.open(turn: turn, id: id,
                limit: args["limit"]?.scalarText.flatMap { Int($0) },
                dataRoot: root)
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
        let (actions, _) = try await Self.doorPageActions(resolved.id, hasSettings: hasSettings, dataRoot: root, turn: turn)
        if !actions.isEmpty {
            let allAbilities = resolved.id == "tools"
            read["page_actions"] = .object([
                "ids": .array(actions.compactMap { $0.hasDeclaredPage || allAbilities ? .string($0.id) : nil }),
                "read": .object(["page": .string(resolved.id), "item": .string("actions")]),
            ])
        }
        Self.addDoorPageGuides(actions, page: resolved.id, to: &read)
        if resolved.id == "make" { Self.sawMake(read["item"], turn: turn) }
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
        let (actions, catalogue) = try await Self.doorPageActions(page.id, hasSettings: hasSettings, dataRoot: root, turn: turn)
        read["actions"] = .array(actions.map { .string($0.line) })
        let availability = try await AppActions.Availability(actions, root: root)
        if let failure = availability.failure {
            read["status"] = .string("partial")
            read["readiness"] = failure
        }
        var blocked: [String: [JSONValue]] = [:]
        for action in actions {
            if let reason = availability.blocker(action) { blocked[reason, default: []].append(.string(action.id)) }
        }
        if !blocked.isEmpty {
            read["blockers"] = .array(blocked.sorted { $0.key < $1.key }.map { reason, ids in
                .object(["ids": .array(ids), "blocker": .string(reason)])
            })
        }
        let hands = actions.compactMap { action in catalogue.hand(for: action.id).map { (action.id, $0.standing) } }
        if !hands.isEmpty { read["hands"] = .object(Dictionary(hands, uniquingKeysWith: { first, _ in first })) }
        let preview = try actions.first { $0.irreversible && $0.page != "*" }.map { try $0.arguments.projection($0).example }
        read["preview_examples"] = .array(preview.map { [$0] } ?? [])
        Self.addDoorPageGuides(actions, page: page.id, to: &read)
        return Self.pageReadResult(page: page.id, fields: read)
    }

    private static func addDoorPageGuides(_ actions: [AppAction], page: String, to read: inout [String: JSONValue]) {
        if page == "browser", BrowserConnectionMirror.connected == false {
            read["guide_note"] = .string(BrowserConnectionMirror.guidance)
        }
        guard let guide = actions.first(where: { $0.id == "mac.act" }) else { return }
        let item = "guide:" + guide.id
        read["guide_reads"] = .object([guide.id: .object(["page": .string(page), "item": .string(item)])])
        read["guide_note"] = .string("""
            Only before \(guide.id) actions, read app {page:\"\(page)\", item:\"\(item)\"}. Plain reads (mac.look, mac.system_info, \
            mac.volume with no args) need no guide.
            """)
    }
}
