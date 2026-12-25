import DeskCore
import Foundation
import Synchronization
import NativeAgentCore
import PersistenceCore
import SenseCore
import MacNerves
import NativeAgentShared
// Blueprint: | `ActionCatalogue.swift` | `ActionCatalogue`: every action, made when an ability or a sense changes and looked up by id, tool or page; the verbs a turn was served are laid over it |

struct ActionCatalogue: Sendable {
    final class Made: Sendable {
        let actions: [AppAction]
        let authored: [AppAction]
        fileprivate let ids: [String: Int]
        fileprivate let tools: [String: AppAction]
        fileprivate let pages: [String: [Int]]
        fileprivate let everywhere: [Int]
        fileprivate let policy: [String: AppActionBinding]

        fileprivate init(actions: [AppAction], authored: [AppAction]) {
            self.actions = actions
            self.authored = authored
            ids = Dictionary(actions.indices.map { (actions[$0].id, $0) }, uniquingKeysWith: { first, _ in first })
            tools = Dictionary(grouping: authored, by: { $0.tool.lowercased() }).compactMapValues(AppActions.strictest)
            pages = Dictionary(uniqueKeysWithValues: Set(actions.map(\.page) + ["tools"]).map { page in
                (page, actions.indices.filter { ActionCatalogue.shows(actions[$0], on: page) })
            })
            everywhere = actions.indices.filter { actions[$0].page == "*" }
            var policy = Dictionary((actions.filter { !$0.authored } + authored).map { ($0.id.lowercased(), $0.binding) },
                                    uniquingKeysWith: { first, _ in first })
            for (tool, action) in tools where policy[tool] == nil { policy[tool] = action.binding }
            self.policy = policy
        }
    }

    private let made: Made
    private let served: [AppAction]
    private let hands: [String: Hand]

    var actions: [AppAction] { served.isEmpty ? made.actions : made.actions + served }
    var authored: [AppAction] { made.authored }

    private static func shows(_ action: AppAction, on page: String) -> Bool {
        action.page == page || action.page == "*" || (action.authored && page == "tools")
    }

    func action(_ id: String) -> AppAction? {
        let key = ToolNameAliases.actionKey(id)
        guard !key.isEmpty else { return nil }
        if let index = made.ids[key] { return made.actions[index] }
        return served.first { $0.id == key } ?? made.tools[key]
    }

    func hand(for verb: String) -> Hand? { hands[ToolNameAliases.actionKey(verb)] }

    func on(page: String) -> [AppAction] {
        let page = AppDoorNames.resolve(page)
        return (made.pages[page] ?? made.everywhere).map { made.actions[$0] } + served.filter { Self.shows($0, on: page) }
    }

    func lookup(_ id: String) -> (registered: AppAction?, checked: AppAction?) {
        let registered = action(id)
        return (registered, registered ?? pagePrefixed(id))
    }

    private func pagePrefixed(_ id: String) -> AppAction? {
        let parts = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().split(separator: ".", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        let page = AppDoorNames.resolve(String(parts[0])), verb = String(parts[1])
        let actions = on(page: page).filter { $0.page != "*" }
        if let action = action(verb), actions.contains(where: { $0.id == action.id }) { return action }
        let family = String(parts[0])
        let matches = actions.filter {
            let own = $0.id.split(separator: ".", maxSplits: 1)
            return own.last.map(String.init) == verb && own.first.map { [family, page].contains(String($0)) } == true
        }
        return matches.count == 1 ? matches[0] : nil
    }

    func scriptActionIDs(space: String) -> [String] {
        let own = actions
        let ids = own.map(\.id).filter { space.isEmpty || $0 == space || $0.hasPrefix(space + ".") }
        let families = space.isEmpty ? Set(own.map(\.page)).union(AppDoorNames.aliases.keys).union(AppDoorNames.aliases.values) : [space]
        var candidates: Set<String> = []
        for family in families where family != "*" {
            for action in on(page: family) where action.page != "*" {
                candidates.insert(family + "." + action.id)
                if action.authored { candidates.insert(family + "." + action.tool.lowercased()) }
                if let verb = action.id.split(separator: ".", maxSplits: 1).last { candidates.insert(family + "." + verb) }
            }
        }
        return ids + candidates.subtracting(ids).filter { pagePrefixed($0) != nil }.sorted()
    }

    var policy: [String: AppActionBinding] {
        made.policy.merging(served.map { ($0.id.lowercased(), $0.binding) }) { first, _ in first }
    }
}

extension ActionCatalogue {
    private struct Held: Sendable {
        let place: [UInt64]
        let isSettled: Bool
        let files: [String]
        let records: [SenseRecord]
        let reads: [AppAction]
        let tools: ToolDispatcher.AuthoredCatalog
        let named: Set<String>
        let agent: Made
        let others: Made
    }
    private static let held = Mutex<[String: Held]>([:])

    static func read(dataRoot: URL, turn: Turn?) throws -> ActionCatalogue {
        try AbilityStore(dataRoot: dataRoot).withCatalog { try read($0, dataRoot: dataRoot, turn: turn) }
    }

    static func read(_ snapshot: AbilityStore.CatalogSnapshot, dataRoot: URL, turn: Turn?) throws -> ActionCatalogue {
        let current = try current(snapshot, dataRoot: dataRoot)
        let isAgent = turn.map(TurnAssembly.isAgentItself) == true
        let served = AppActions.servedVerbs(records: current.records, servedViews: SenseDoorViews.shared.latest, turn: turn)
        guard served.contains(where: { current.named.contains($0.id.lowercased()) }) else {
            return ActionCatalogue(made: isAgent ? current.agent : current.others, served: served, hands: current.tools.hands)
        }
        let authored = try AppActions.authored(catalog: AppActions.seedActions + current.reads + served, snapshot: current.tools)
        return ActionCatalogue(made: try make(authored: authored, reads: current.reads, isAgent: isAgent), served: served, hands: current.tools.hands)
    }

    private static func current(_ snapshot: AbilityStore.CatalogSnapshot, dataRoot: URL) throws -> Held {
        let root = dataRoot.standardizedFileURL.path
        let known = held.withLock { $0[root] }
        if let known, known.isSettled, known.place == snapshot.place { return known }
        let files = try snapshot.filesRevisionKeys()
        let records = try FileSenseRegistry(dataRoot: dataRoot).presentationRecords(snapshot).map { record in
            var record = record
            record.uses = min(record.uses, 1)
            record.corrections = 0
            record.lastUsedAt = nil
            return record
        }
        let isSettled = snapshot.isSettled && !records.contains { $0.status == .unavailable }
        let next: Held
        if snapshot.isSettled, let known, known.files == files, known.records == records {
            next = Held(place: snapshot.place, isSettled: isSettled, files: files, records: records, reads: known.reads,
                tools: known.tools, named: known.named, agent: known.agent, others: known.others)
        } else {
            let own = try AppActions.seedActions
            let reads = try AppActions.senseReads(records: records, catalog: own)
            let tools = try ToolDispatcher.checkedAuthoredCatalog(dataRoot: dataRoot, snapshot: snapshot).get()
            let authored = try AppActions.authored(catalog: own + reads, snapshot: tools)
            let named = tools.tools.flatMap { tool in
                (tool.actions + [tool.action, tool.schema.name].compactMap { $0 }).map {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                }
            }
            next = Held(place: snapshot.place, isSettled: isSettled, files: files, records: records, reads: reads, tools: tools,
                named: Set(named), agent: try make(authored: authored, reads: reads, isAgent: true),
                others: try make(authored: authored, reads: reads, isAgent: false))
        }
        if snapshot.isSettled {
            held.withLock { held in
                if let newer = held[root], zip(newer.place, next.place).contains(where: { $0 > $1 }) { return }
                held[root] = next
            }
        }
        return next
    }

    private static func make(authored: [AppAction], reads: [AppAction], isAgent: Bool) throws -> Made {
        let discoveryOnlyItem = AppActions.cognitionCapsuleRead?.id
        let items = AppDoorNames.items.sorted { $0.key < $1.key }.flatMap { page, items in
            items.sorted { $0.key < $1.key }.filter {
                !$0.key.contains("<") && page + "/" + $0.key != discoveryOnlyItem
            }.map { item, title in
                AppAction(page + "/" + item, page, title, answers: OpenAnswer.self,
                    tool: "app_page_read", input: ["page": .string(page), "item": .string(item)], read: true)
            }
        }
        let own = try AppActions.seedActions.filter { isAgent || $0.id != TurnAssembly.action }
        return Made(actions: items + own + authored + reads, authored: authored)
    }
}
