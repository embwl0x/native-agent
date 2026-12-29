import SenseCore
import MindCore
import MacNerves
import CryptoKit
import Foundation
import PersistenceCore
import ProviderRouting
import NativeAgentCore
import NativeAgentShared
import DeskCore
// Blueprint: | `AppToolExecutor+DoorReading.swift` | Home, page destinations, item reads, versions and find answers |
extension AppToolExecutor {
    @concurrent static func doorStoreRead<Value: Sendable>(_ read: @Sendable () throws -> Value) async rethrows -> Value {
        try read()
    }
    @concurrent static func doorPageActions(_ page: String, hasSettings: Bool, dataRoot: URL, turn: Turn?) async throws
        -> (actions: [AppAction], catalogue: ActionCatalogue) {
        let catalogue = try ActionCatalogue.read(dataRoot: dataRoot, turn: turn)
        let actions = catalogue.on(page: page).filter { $0.page != "*" || ($0.id == "setting.set" && hasSettings) }
        return (actions, catalogue)
    }
    @MainActor
    func doorIndex(turn: Turn, execution: AppActionExecution) async throws -> JSONValue {
        let posture = await Self.freshQuietPosture()
        let root = quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()
        let everyPage = try AppActions.all.filter { $0.page == "*" }.map(\.id)
        let actions = try await AppActions.inventory(dataRoot: root, turn: turn).actions
        let lines = try await doorPages.map { page in
            let title = page.title.lowercased() == page.id.lowercased() ? "" : "\(page.title). "
            return "\(page.id): \(title)\(page.summary)"
        }
        let home = await doorHome([:], turn: turn, execution: execution)
        guard ChatToolOutcome.outputLooksSuccessful(home) else { return home }
        let version = await Self.doorStoreRead {
            let shape = actions.map { $0.page + "/" + $0.id + "/" + $0.scope }.sorted() + lines
            return SHA256Hex.encode(SHA256.hash(data: Data(shape.joined(separator: "\n").utf8)).prefix(6))
        }
        return .object([
            "home": home,
            "status": .string("ok"),
            "pages": .array(lines.map(JSONValue.string)),
            "pages_version": .string(version),
            "on_every_page": .string(everyPage.joined(separator: ", ")),
            "trust_mode": .string(posture?.name ?? "unreadable"),
            "note": .string("item:\"actions\" gives signatures. Find by id for schema and examples. "
                + (posture?.name == Self.fullMacModeName
                    ? "Under Full Mac, user actions are yours too; the user sees each run. In-person controls still need them. "
                    : "User actions refuse with their cause and control. ")
                + "preview:true checks changes and runs eligible reads. Batch in order with actions:[{action,args},{page},{item}] "
                + "or a list for one scalar argument."),
        ])
    }
    @MainActor
    func doorHome(_ call: [String: JSONValue], turn: Turn, execution: AppActionExecution) async -> JSONValue {
        guard let door = execution.invocation.appDoor else {
            return Self.failure("door_unavailable",
                "Home reads only from inside a chat turn. Nothing was read.",
                extra: ["remedy": .object(["kind": .string("correct_arguments"),
                    "instruction": .string("Call app from inside a chat turn; this caller cannot bind a chat by supplying a session id."), "next_call": .null])])
        }
        do { return Self.foldedResult(try await door.perform(nil, call, turn, execution.toolInvocation), guide: nil) }
        catch { return ChatToolOutcome.failure(error: error, tool: "app") }
    }
    static func previewPage(_ page: String, item: String) -> JSONValue {
        .object(["status": .string("preview"), "execution": .string("preview"), "effects": .string("none"),
            "page": .string(page), "item": .string(item), "detail": .string("Opening this page can refresh or retain state.")])
    }

    struct OpenedPage {
        let page: QuietToolPage
        let item: String
        let result: JSONValue

        var address: String { item.isEmpty ? page.id : page.id + "/" + item }

        func version(_ fields: [String: JSONValue]) throws -> JSONValue {
            try fields["version"] ?? .string(AppToolExecutor.doorVersion(page: page.id, item: item, fields))
        }
    }

    @MainActor
    func doorRead(page: QuietToolPage, item requested: String, offset: Int = 0, surface: String, turn: Turn, execution: AppActionExecution,
                  following: Bool = false, opening: Bool = false) async throws -> OpenedPage {
        let root = quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()
        let finding = page.id == "diagnostics" && requested.lowercased().hasPrefix("doctor:")
        var target = requested
        var inboxFailure: (any Error)?
        var shown: (id: String, open: String?)?
        if !following, !requested.isEmpty, !finding {
            if page.id == "desk" {
                shown = try await deskTarget(requested, root: root)
            }
            if shown == nil, ["today", "inbox", "desk"].contains(page.id) {
                let card: InboxItemRecord?
                do { card = try await ForPerson.at(root).inboxCard(requested) }
                catch { inboxFailure = error; card = nil }
                if let card {
                    target = card.id
                    if page.id != "inbox" {
                        return try await doorRead(page: Self.doorInbox, item: card.id, offset: offset, surface: surface,
                                                  turn: turn, execution: execution, following: true)
                    }
                }
            }
            if page.id != "desk" { shown = await quietHost()?.pageItem(page: page.id, named: target) }
            target = shown?.id ?? target
            let named = page.id + "/" + target.lowercased()
            if AppDoorNames.aliases[named] != nil {
                let place = AppDoorNames.place(page: named, item: "")
                if place.page != page.id, let next = await doorPage(place.page).page {
                    return try await doorRead(page: next, item: place.item, offset: offset, surface: surface,
                                              turn: turn, execution: execution, following: true)
                }
            }
        }
        let item = target
        func opened(_ result: JSONValue) -> OpenedPage { OpenedPage(page: page, item: item, result: result) }
        do {
            if let read = try await doorContent(page, item: item, offset: offset, root: root, surface: surface,
                                                turn: turn, execution: execution, opening: opening) {
                return opened(read)
            }
            let missing = opened(ChatToolOutcome.refusedBeforeRunning(.object(["status": .string("not_found")])))
            if let link = shown?.open, case .page(let to, item: let toItem)? = FaceLink(link) {
                let place = AppDoorNames.place(page: to + (toItem.map { "/" + $0 } ?? ""), item: "")
                guard place.page != page.id || place.item != item else { return missing }
                let lookup = await doorPage(place.page)
                if let failure = lookup.failure { throw failure }
                guard let next = lookup.page else { return missing }
                return try await doorRead(page: next, item: place.item, offset: offset, surface: surface,
                                          turn: turn, execution: execution, following: true)
            }
            if let words = await quietHost()?.pageItemText(page: page.id, item: item, rows: true, turn: turn) {
                return opened(.object(["status": .string("ok"), "page": .string(page.id), "item": .string(item), "content": .string(words)]))
            }
            if let inboxFailure {
                throw ToolFailureError("The Inbox could not be read: \(inboxFailure.localizedDescription)", effects: .none,
                                       owner: "inbox", code: "inbox_unreadable")
            }
            return missing
        } catch {
            return opened(ChatToolOutcome.failure(error: error, tool: "app", effects: ToolFailureError.Effects.none))
        }
    }

    @MainActor
    private func deskTarget(_ item: String, root: URL) async throws -> (id: String, open: String?)? {
        if item == PageFaceKey.madeList || PageFaceKey.madeRef(item) != nil || item.hasPrefix(NativeAgentEngine.workItem)
            || item.hasPrefix("execution:") { return (item, nil) }
        let shown = await quietHost()?.pageItem(page: "desk", named: item)
        if shown?.id == item { return shown }
        if let match = try await DeskStore(dataRoot: root).liveState().matching(item, field: "item").first {
            return (match.handle, nil)
        }
        return shown
    }

    @MainActor
    private func doorContent(_ page: QuietToolPage, item: String, offset: Int, root: URL, surface: String,
                             turn: Turn, execution: AppActionExecution, opening: Bool) async throws -> JSONValue? {
        if page.id == "diagnostics", item.lowercased().hasPrefix("doctor:") {
            let selector = item.dropFirst("doctor:".count).trimmingCharacters(in: .whitespacesAndNewlines)
            guard offset == 0, !selector.isEmpty, selector.rangeOfCharacter(from: .controlCharacters) == nil else {
                return Self.doorRefusal("bad_input", "A saved Doctor finding takes a check ID or title and no cursor. Nothing was read.",
                    remedy: "correct_arguments", "Use item doctor:<check ID or exact title> on the diagnostics page.")
            }
            if turn.doorPreview != nil { return Self.previewPage(page.id, item: item) }
            let result = try await doctorStatusProvider(nil, selector, turn)
            guard case .object(let read) = result, case .object? = read["check"], let status = read["status"] else { return result }
            return .object(["status": status, "page": .string(page.id), "item": result])
        }
        if opening, page.id == "providers", turn.doorPreview == nil, turn.canReadAccountBalance, item == "accounts" || item.isEmpty {
            await ProvidersFacade.readPlans(at: root)
        }
        if page.id == "memories", case .memory(let id)? = MemoriesFaceTarget(row: item), PresentationChoice.isMemory(id) {
            if turn.doorPreview != nil { return Self.previewPage(page.id, item: item) }
            guard let host = quietHost() else { return Self.unattachedFailure() }
            let text = try await host.readDocument(.memory(id: id, rejected: false), surface: surface)
            return .object(["status": .string("ok"), "page": .string(page.id), "item": .string(item), "content": .string(text)])
        }
        if !item.isEmpty, offset == 0, let host = quietHost(), let words = await host.pageItemText(page: page.id, item: item, rows: false, turn: turn) {
            var read: [String: JSONValue] = ["status": .string("ok"), "page": .string(page.id), "item": .string(item), "content": .string(words)]
            if page.id == "diagnostics", item == "doctor", turn.doorPreview == nil {
                read["backup_now"] = .object(try await OffDiskBackupRunner.currentReading(dataRoot: root).fields())
                let items = host.doctorItemReads
                if !items.isEmpty { read["item_reads"] = .array(items.map(JSONValue.string)) }
            }
            return .object(read)
        }
        if turn.doorPreview != nil, Self.doorItemReads[page.id]?[item.lowercased()] == nil,
           !item.hasPrefix("guide:"), !(page.id == "inbox" && !item.isEmpty && item != "earlier"),
           !["tools", "make"].contains(page.id) {
            return Self.previewPage(page.id, item: item)
        }
        if page.id == "pairing", item == "phone-senses" {
            return try await Self.doorStoreRead { try PhoneSensesGuide.read(dataRoot: root) }
        }
        if let request = AppActions.guideItem(item),
           let action = try await Self.doorStoreRead({
               try AppActions.on(page: page.id, dataRoot: root, turn: turn).first { $0.page != "*" && $0.id == request.id }
           }) {
            let guide = try AppActions.about(action, topic: request.topic)
            return .object(["status": .string("ok"), "page": .string(page.id), "item": .string(item),
                            "guide": .object([action.id: .string(guide)])])
        }
        if page.id == "make" {
            let read = await readMake(ref: item.isEmpty ? nil : item, offset: offset)
            guard !item.isEmpty, read.objectValue?["status"] == .string("ok") else { return read }
            return .object(["status": .string("ok"), "page": .string(page.id), "item": read])
        }
        if !item.isEmpty, let host = quietHost(), let body = try await host.pageBody(page: page.id, item: item, offset: offset, turn: turn) {
            return .object(["status": .string("ok"), "page": .string(page.id), "item": .string(item), "content": .string(body)])
        }
        if page.id == "tools" {
            return try await Self.toolsPage(page, item: item, offset: offset, root: root, jobStore: agentJobs.store,
                                            surface: surface, turn: turn, execution: execution)
        }
        if page.id == "inbox", !item.isEmpty { return try await inboxItem(page, item: item, turn: turn) }
        if ["diagnostics", "telegram"].contains(page.id), Self.doorItemReads[page.id]?[item.lowercased()] != nil {
            let result = page.id == "diagnostics" ? try await doctorStatusProvider(nil, nil, turn) : try await telegramStatusProvider()
            guard ChatToolOutcome.outputLooksSuccessful(result) else { return result }
            return .object(["status": .string("ok"), "page": .string(page.id), "item": result])
        }
        if page.id == "bots", !item.isEmpty {
            guard let perform = execution.perform else {
                return Self.doorRefusal("door_unavailable", "A helper reads only from inside a chat turn. Nothing was read.",
                    remedy: "correct_arguments", "Call app from inside a chat turn; this caller cannot bind a chat by supplying a session id.")
            }
            let result = Self.foldedResult(try await perform("bot_list", ["id": .string(item)], turn, execution), guide: nil, tool: "bot_list")
            guard case .object(let list) = result, list["status"] == .string("ok"),
                  case .array(let rows)? = list["bots"], let row = rows.first else { return result }
            return .object(["status": .string("ok"), "page": .string("bots"), "item": row])
        }
        if page.id == "context" {
            return await presentation.contextReceiptRead(input: item.isEmpty ? [:] : ["session_id": .string(item)])
        }
        if page.id == "agent_view" { return await presentation.agentViewRead(input: ["room": .string(item)]) }
        switch (page.id, item.isEmpty) {
        case ("chat", false):
            return try await chatItem(item, root: root, turn: turn)
        case ("providers", false) where PlanUse.providers.contains(item):
            guard let host = quietHost() else { return Self.unattachedFailure() }
            if opening, turn.canReadAccountBalance {
                _ = try await PlanUse.ask(ProviderInfo.accountRoute(item), root: root, codex: CodexSessions.rateLimits)
            }
            let list = try await host.provider(verb: "list", input: [:], turn: turn)
            guard ChatToolOutcome.outputLooksSuccessful(list) else { return list }
            guard let account = list.objectValue?["accounts"]?.arrayValue?.first(where: { $0.objectValue?["id"] == .string(item) }) else {
                return .object(["status": .string("not_found")])
            }
            var read: [String: JSONValue] = ["status": .string("ok"), "page": .string(page.id), "item": .string(item), "account": account]
            let route = ProviderInfo.accountRoute(item)
            let words = await host.pageItemText(page: page.id, item: route, rows: true, turn: turn)
            let balance = turn.canReadAccountBalance ? PlanUse.standing(at: root).first { $0.provider == route }?.balance : nil
            read["content"] = .string([words, balance].compactMap { $0 }.joined(separator: "\n"))
            return .object(read)
        case (_, false):
            guard let host = quietHost() else { return Self.unattachedFailure() }
            let rows = try await pageSettingRows(page: page, host: host, turn: turn, only: item)
            guard !rows.isEmpty else { return nil }
            return .object(["status": .string("ok"), "page": .string(page.id), "item": .string(item), "settings": .array(rows)])
        default:
            return try await pageOverview(page, turn: turn)
        }
    }

    @MainActor
    private func inboxItem(_ page: QuietToolPage, item: String, turn: Turn) async throws -> JSONValue {
        guard let host = quietHost() else { return Self.unattachedFailure() }
        if item.lowercased() == "all" {
            let result = try await host.inbox(verb: "list", input: ["filter": .string("all"), "limit": .int(200)], turn: turn)
            guard case .object(let list) = result, list["status"] == .string("ok") else { return result }
            let notes: [JSONValue] = if case .array(let notes)? = list["notes"] { notes } else { [] }
            return .object(["status": .string("ok"), "page": .string("inbox"), "title": .string(page.title),
                            "about": .string(page.summary), "count": list["count"] ?? .null, "shown": list["shown"] ?? .null,
                            "items": .array(notes.map { note in
                                guard case .object(let row) = note else { return note }
                                let title = String(JSONValue.trimmedScalarTextOrEmpty(row["title"])
                                    .split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(120))
                                let id = JSONValue.trimmedScalarTextOrEmpty(row["id"])
                                let source = JSONValue.trimmedScalarTextOrEmpty(row["source"])
                                return .string("\(id) | kind=\(source) | \(title) | "
                                    + "unread=\(row["status"] == .string("unread"))")
                            })])
        }
        let result = try await host.inbox(verb: "read", input: ["id": .string(item)], turn: turn)
        guard ChatToolOutcome.outputLooksSuccessful(result) else { return result }
        guard case .object(let read) = result, case .array(let notes)? = read["notes"],
              let note = notes.first else { return result }
        return .object(["status": .string("ok"), "page": .string("inbox"), "item": Self.doorButtons(note)])
    }

    @MainActor
    private func chatItem(_ item: String, root: URL, turn: Turn) async throws -> JSONValue {
        let owner = try await Self.doorStoreRead { [item] in
            try AgentConversationStore(dataRoot: root).resolveConversation(item, scope: turn.verifiedSessionID, matchingTitle: true)
        }
        guard let owner else {
            return ChatToolOutcome.refusedBeforeRunning(.object(["status": .string("not_found")]))
        }
        switch owner {
        case .session(let row):
            guard let id = row["id"]?.stringValue else { throw CocoaError(.fileReadCorruptFile) }
            if row["archived"] == .bool(true) {
                return .object(["status": .string("ok"), "page": .string("chat"), "item": .object(["conversation": .string(id)])])
            }
            let result = try await composerRead(sessionId: id, turn: turn)
            guard case .object(var state) = result else { throw CocoaError(.fileReadCorruptFile) }
            state["session_id"] = nil
            state["conversation"] = .string(id)
            return .object(["status": .string("ok"), "page": .string("chat"), "item": .object(state)])
        case .agent(let row):
            return .object(["status": .string("ok"), "page": .string("chat"), "item": .object(["conversation": .string(row.id)])])
        }
    }

    @MainActor
    private func pageOverview(_ page: QuietToolPage, turn: Turn) async throws -> JSONValue {
        let result = await runAppPageRead(page, turn: turn)
        guard case .object(var read) = result, read["status"] == .string("ok") || read["status"] == .string("partial"),
              let host = quietHost() else { return result }
        if page.id == "chat",
           case .object(let list) = try await host.runChatSession(verb: "list", input: [:], reachesUser: false, turn: turn) {
            guard ChatToolOutcome.outputLooksSuccessful(.object(list)) else { return .object(list) }
            read["conversations"] = list["conversations"]
            read["conversations_next_offset"] = list["next_offset"]
        }
        if page.id == "providers",
           case .object(let list) = try await host.provider(verb: "list", input: [:], turn: turn) {
            guard ChatToolOutcome.outputLooksSuccessful(.object(list)) else { return .object(list) }
            read["accounts"] = list["accounts"]
        }
        return .object(read)
    }

    @MainActor
    func doorShownPlaces(_ name: String) async throws -> [(page: String, item: String)] {
        let words = name.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
        guard !words.isEmpty, !words.contains("/") else { return [] }
        var places: [(page: String, item: String)] = AppDoorNames.aliases.keys.sorted().compactMap { key in
            let parts = key.split(separator: "/", maxSplits: 1).map(String.init)
            return parts.count == 2 && parts[1] == words ? (page: parts[0], item: parts[1]) : nil
        }
        guard let host = quietHost() else { return places }
        for page in try await doorPages {
            guard let shown = await host.pageItem(page: page.id, named: words),
                  AppActions.canOpenBare(page: page.id, item: shown.id),
                  !places.contains(where: { $0.page == page.id && $0.item.lowercased() == shown.id.lowercased() }) else { continue }
            places.append((page: page.id, item: page.id == "desk" ? name : shown.id))
        }
        return places
    }
    @MainActor
    func doorShownName(_ name: String, input: [String: JSONValue], surface: String, inProcess: Bool, turn: Turn,
                       execution: AppActionExecution) async throws -> JSONValue? {
        let places = try await doorShownPlaces(name)
        guard let place = places.first else { return nil }
        guard places.count == 1 else {
            return Self.doorRefusal("ambiguous_item", "More than one page shows \(name). Nothing was read.",
                remedy: "choose_page", "Read one of the listed places: app {page:\"<page>\", item:\"<item>\"}.",
                extra: ["places": .array(places.map { .object(["page": .string($0.page), "item": .string($0.item)]) })])
        }
        var call = input
        call["page"] = .string(place.page)
        call["item"] = .string(place.item)
        return AgentWorkspace.resolvedRead(try await runAppDoor(input: call, surface: surface, inProcess: inProcess, turn: turn,
                                                                execution: execution), as: place.page + "." + place.item)
    }
    static func doorVersion(page: String, item: String, _ read: [String: JSONValue]) throws -> String {
        var fields = read.filter { ["content", "settings", "items", "item", "count", "entries", "complete", "blocked"].contains($0.key) }
        if page == "providers" { fields["account"] = read["account"] }
        if page == "chat", !item.isEmpty, case .object(let composer)? = fields["item"] {
            fields["item"] = .object(composer.filter { ["conversation", "draft", "attachments", "provider", "model", "think", "fast", "persona"].contains(
                $0.key) })
        }
        if page == "tools", case .object(var ability)? = fields["item"], let version = ability["source"]?.objectValue?["version"] {
            ability["source"] = .object(["version": version])
            fields["item"] = .object(ability)
        }
        let digest = try JSONValue.object(fields).serializedSHA256()
        return (item.isEmpty ? page : page + "/" + item) + "@" + digest.prefix(12)
    }
    @MainActor
    func doorCurrentVersion(scope: String, surface: String, turn: Turn, execution: AppActionExecution) async throws -> String? {
        let parts = scope.split(separator: "/", maxSplits: 1).map(String.init)
        if parts.first == "senses", parts.count == 2 {
            return try await SensesHub.shared.registry?.lifecycleRead(id: parts[1]).version
        }
        guard let name = parts.first, let page = await doorPage(name).page else { return nil }
        let item = parts.count > 1 ? parts[1] : ""
        let opened = try await doorRead(page: page, item: item, surface: surface, turn: turn.unseeing, execution: execution)
        guard case .object(let read) = opened.result else { return nil }
        if read["execution"] == .string("preview") {
            throw ToolFailureError("Opening \(scope) in this preview could retain state. Its current version was not checked.",
                effects: .none, owner: scope, code: "preview_version_unavailable")
        }
        guard read["status"] == .string("ok") || read["status"] == .string("partial") else { return nil }
        return try opened.version(read).scalarText
    }
    private func homeReadLocator(_ name: String, catalogue: ActionCatalogue, workspace: WorkspaceOperation,
                                 root: URL, scope: String, browserPages: [AgentWorkspaceLocation]) async throws -> JSONValue? {
        let tool: String, input: [String: JSONValue]
        switch await AgentScreen.resolve(workspace: workspace, name, dataRoot: root, scope: scope, browserPages: browserPages, locating: true) {
        case .action(.open(.record("chat_conversations", let args, _))) where args.count == 1 && args["conversation_session_id"]?.stringValue != nil:
            guard let id = args["conversation_session_id"], await doorPage("chat").page != nil else { return nil }
            return .object(["page": .string("chat"), "item": id])
        case .action(.open(.record(let reader, let args, _))), .action(.perform(let reader, let args, _, nil, false)):
            tool = reader
            input = args
        case .action(.open(.browserBookmark(let url, _, let tab))):
            let reader = AgentWorkspaceEnvironment.browserBookmarkReader(url: url, tab: tab)
            tool = reader.tool
            input = reader.input
        default:
            return nil
        }
        guard let (action, args) = try Self.homeReader(tool, input: input, catalogue: catalogue) else { return nil }
        return .object(["action": .string(action.id), "args": args, "returns": .string(ActionAnswers.whole(action)),
                        "description": .string(action.label)])
    }

    static func homeReader(_ tool: String, input: [String: JSONValue], catalogue: ActionCatalogue) throws -> (AppAction, JSONValue)? {
        let id = ToolNameAliases.appAction(tool, input: input) ?? tool
        guard let action = catalogue.action(id), action.id == id, action.read,
              action.tool == tool || action.id == tool else { return nil }
        var hostArgs = input
        for (key, fixed) in action.input {
            guard let supplied = hostArgs.removeValue(forKey: key) else { continue }
            guard supplied == fixed else { return nil }
        }
        let args = JSONValue.object(ToolNameAliases.doorArgs(action.tool, hostArgs))
        guard args.schemaProblem(schema: try action.arguments.projection(action).schema) == nil else { return nil }
        return (action, args)
    }

    @concurrent
    func doorFind(_ query: String, turn: Turn, execution: AppActionExecution, scope: String?) async throws -> JSONValue {
        let asked = AppActions.intentWords(query)
        let root = await MainActor.run { quietHost()?.dataRootOverride } ?? PersistenceCore.defaultDataRoot()
        let inventory = try await AppActions.inventory(dataRoot: root, turn: turn, matchingDisabled: asked)
        let key = query.lowercased()
        let candidate = inventory.catalogue.action(query) ?? AppActions.discoveryItem(key)
        let exactAction = candidate.flatMap { $0.id.lowercased() == key ? $0 : nil }
        let availability = try await AppActions.Availability(exactAction.map { [$0] } ?? inventory.actions, root: root)
        var schemaGaps: [JSONValue] = []
        if let failure = availability.failure { schemaGaps.append(.object(["readiness": failure])) }
        let status = availability.failure == nil ? "ok" : "partial"
        var explainedTabs = false
        func discover(_ action: AppAction, named: Bool = true, first: Bool = false) -> JSONValue? {
            do {
                let projection = try action.arguments.projection(action)
                var fields: [String: JSONValue] = named || first
                    ? AppActions.discovery(action, projection: projection, full: named || turn.reach.isCode)
                    : ["action": .string(action.briefLine)]
                if let blocker = availability.blocker(action) {
                    fields["availability"] = .string("unavailable")
                    if !explainedTabs || blocker != availability.chromeBlocker { fields["blocker"] = .string(blocker) }
                    if blocker == availability.chromeBlocker { explainedTabs = true }
                }
                fields["hand"] = inventory.catalogue.hand(for: action.id)?.standing
                return .object(fields)
            }
            catch {
                schemaGaps.append(.object(["action": .string(action.id),
                    "failure": ChatToolOutcome.failure(error: error, tool: "app", effects: ToolFailureError.Effects.none)]))
                return nil
            }
        }
        func readNext(_ action: AppAction) -> JSONValue {
            var fields = action.input
            fields["description"] = .string(action.label)
            fields["returns"] = .string(ActionAnswers.whole(action))
            return .object(fields)
        }
        func exact(_ actions: [JSONValue] = [], matched: Int = 0, readNext: [JSONValue] = [], unknown: String? = nil) throws -> JSONValue {
            try FindAnswer(find: query, actions: actions, readNext: readNext, matchedActions: matched, shownActions: actions.count,
                           schemaGaps: schemaGaps, message: unknown).answer(status: unknown == nil ? status : "unknown", ["effects": .string("none")])
        }
        if let action = exactAction {
            if action.isItemRead {
                return try exact(readNext: [readNext(action)])
            }
            var actions: [JSONValue] = []
            if let contract = discover(action) { actions.append(contract) }
            return try exact(actions, matched: 1)
        }
        let workspace = ChatWorkspaceBinding.operation(turn: turn.unseeing, invocation: execution.invocation, jobs: agentJobs.store)
        let scope = scope ?? turn.verifiedSessionID ?? ""
        let browserAlias = AgentScreen.browserBookmarkNumber(query) != nil
        let browserPages = browserAlias
            ? await AgentWorkspaceNavigation.shared.browserPages(key: root.standardizedFileURL.path + "\u{0}" + scope) : []
        if let locator = try await homeReadLocator(query, catalogue: inventory.catalogue, workspace: workspace, root: root,
                                                   scope: scope, browserPages: browserPages) {
            return try exact(readNext: [locator])
        }
        if browserAlias {
            return try exact(unknown: "The saved Home name could not be bound to a current browser bookmark and reader in this conversation.")
        }
        let named = AppActions.named(query)
        let usage = turn.doorPreview == nil ? ProvidersFacade.usageQuestion(query, named: named) : nil
        if let usage, usage.only, !named.contains(where: { inventory.catalogue.action($0)?.id == $0 }) {
            let answer = try await ProvidersFacade.usageAnswer(usage.provider, turn: turn, root: root)
            return try FindAnswer(find: query, message: answer).answer(status: "ok", ["effects": .string("none")])
        }
        let pageIndex = try await doorPageIndex
        let ranking = try await AppActions.ranked(query, pages: pageIndex, dataRoot: root, memory: await actionIndex,
            inventory: inventory, purpose: .find(availability.permissions), turn: turn)
        let ranked = ranking.actions
        let pages = ranking.pages.prefix(3)
        let disabled = try inventory.disabled.get().prefix(2)
        var shown: [JSONValue] = [], items: [JSONValue] = []
        var matched = 0
        for (index, action) in ranked.enumerated() {
            if !action.isItemRead { matched += 1 }
            let explicit = named.contains(action.id.lowercased())
            guard index < 5 || explicit else { continue }
            if action.isItemRead { items.append(readNext(action)) }
            else if let contract = discover(action, named: explicit, first: shown.isEmpty) {
                shown.append(contract)
            }
        }
        var found = FindAnswer(find: query, actions: shown, pages: pages.map { "\($0.id): \($0.title). \($0.summary)" }, readNext: items,
            note: shown.isEmpty ? nil : "Find by id for schema and returns. Fill <placeholders>.",
            matchedActions: matched, shownActions: shown.count, schemaGaps: schemaGaps)
        if ranking.nearest {
            found.matchedActions = 0
            found.reason = "no_match"
            found.note = "I found no close match. Nearest only."
        } else if ranked.isEmpty && pages.isEmpty && disabled.isEmpty {
            found.reason = "no_match"
            found.message = "Nothing matches \"\(query)\": no action, page or item."
        }
        if let usage {
            let answer = try await ProvidersFacade.usageAnswer(usage.provider, turn: turn, root: root)
            found.message = [answer, found.message].compactMap { $0 }.joined(separator: "\n")
        }
        if !disabled.isEmpty { found.disabled = Array(disabled) }
        return try found.answer(status: status, ["effects": .string("none")])
    }
}
