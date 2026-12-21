import SenseCore
import Foundation
import Synchronization
import MacNerves
import NativeAgentCore
import PersistenceCore
import DeskCore
import MindCore
import NativeAgentShared
// Blueprint: | `AppActions.swift` | One native/authored/sense inventory and policy bindings |

public enum AppActions {
    public static var all: [AppAction] { get throws { try seedActions } }

    public static func action(_ id: String, dataRoot: URL = PersistenceCore.defaultDataRoot(), turn: Turn?) throws -> AppAction? {
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return try action(id, in: checkedInventory(dataRoot: dataRoot, turn: turn).actions)
    }

    static func action(_ id: String, in own: [AppAction]) -> AppAction? {
        let key = ToolNameAliases.currentAction(id)
        guard !key.isEmpty else { return nil }
        if let action = own.first(where: { $0.id == key }) { return action }
        return strictest(own.filter { $0.authored && $0.tool.lowercased() == key })
    }

    static func policyCatalog(dataRoot: URL, turn: Turn?) throws -> [String: AppActionBinding] {
        let inventory = try checkedInventory(dataRoot: dataRoot, turn: turn)
        let actions = inventory.authored
        let base = inventory.actions.filter { !$0.authored }
        var bindings = Dictionary((base + actions).map { ($0.id.lowercased(), $0.binding) }, uniquingKeysWith: { first, _ in first })
        for (tool, owned) in Dictionary(grouping: actions, by: { $0.tool.lowercased() }) where bindings[tool] == nil {
            bindings[tool] = strictest(owned)?.binding
        }
        return bindings
    }

    static func strictest(_ actions: [AppAction]) -> AppAction? {
        actions.max { ($0.toolClass, $0.irreversible ? 1 : 0) < ($1.toolClass, $1.irreversible ? 1 : 0) }
    }

    typealias Resolution = (action: AppAction, schema: JSONValue)

    @concurrent static func resolvedAction(_ id: String, dataRoot: URL, turn: Turn?) async throws -> Resolution? {
        guard let action = try action(id, dataRoot: dataRoot, turn: turn) else { return nil }
        return (action, try action.arguments.projection(action).schema)
    }

    static func namedAction(_ id: String, dataRoot: URL, turn: Turn?) throws -> AppAction? {
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return try actionLookup(id, in: checkedInventory(dataRoot: dataRoot, turn: turn).actions).checked
    }

    static func actionLookup(_ id: String, in own: [AppAction]) -> (registered: AppAction?, checked: AppAction?) {
        let registered = action(id, in: own)
        return (registered, registered ?? pagePrefixedAction(id, in: own))
    }

    private static func pagePrefixedAction(_ id: String, in own: [AppAction]) -> AppAction? {
        let parts = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().split(separator: ".", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        let page = AppDoorNames.resolve(String(parts[0])), verb = String(parts[1])
        let actions = on(page: page, in: own).filter { $0.page != "*" }
        if let action = action(verb, in: own), actions.contains(where: { $0.id == action.id }) { return action }
        let family = String(parts[0])
        let matches = actions.filter {
            let own = $0.id.split(separator: ".", maxSplits: 1)
            return own.last.map(String.init) == verb && own.first.map { [family, page].contains(String($0)) } == true
        }
        return matches.count == 1 ? matches[0] : nil
    }

    static func scriptActionIDs(in own: [AppAction], space: String) -> [String] {
        let retired = ToolNameAliases.retiredActions.filter { _, current in own.contains { $0.id == current } }.keys.sorted()
        let ids = (own.map(\.id) + retired).filter { space.isEmpty || $0 == space || $0.hasPrefix(space + ".") }
        let families = space.isEmpty ? Set(own.map(\.page)).union(AppDoorNames.aliases.keys).union(AppDoorNames.aliases.values) : [space]
        var candidates: Set<String> = []
        for family in families where family != "*" {
            for action in on(page: AppDoorNames.resolve(family), in: own) where action.page != "*" {
                candidates.insert(family + "." + action.id)
                if action.authored { candidates.insert(family + "." + action.tool.lowercased()) }
                if let verb = action.id.split(separator: ".", maxSplits: 1).last { candidates.insert(family + "." + verb) }
            }
        }
        return ids + candidates.subtracting(ids).filter { pagePrefixedAction($0, in: own) != nil }.sorted()
    }

    typealias Inventory = (actions: [AppAction], authored: [AppAction], disabled: Result<[JSONValue], any Error>)

    @concurrent static func inventory(dataRoot: URL, turn: Turn?, matchingDisabled: [String] = []) async throws -> Inventory {
        try checkedInventory(dataRoot: dataRoot, turn: turn, matchingDisabled: matchingDisabled)
    }

    static func checkedInventory(dataRoot: URL, turn: Turn?, matchingDisabled: [String] = []) throws -> Inventory {
        let abilities = AbilityStore(dataRoot: dataRoot)
        return try abilities.withCatalog { snapshot in
            let built = try actions(snapshot, dataRoot: dataRoot, turn: turn)
            let disabled = Result { try disabledTools(matchingDisabled, abilities: abilities, snapshot: snapshot) }
            return (built.actions, built.authored, disabled)
        }
    }
    private struct SenseActionSignature: Equatable, Sendable {
        let id: String
        let read: Bool
        let irreversible: Bool
        let screen: Bool
        let toolClass: ToolClass
        let reaches: ToolClass
        let reach: ToolReach
        let authored: Bool
        let isFold: Bool
        let tool: String
    }

    private struct AuthoredActionsCacheKey: Equatable, Sendable {
        let root: String
        let revision: [String]
        let senses: [SenseActionSignature]
    }

    private static let authoredActionsMemo = Mutex<[String: (key: AuthoredActionsCacheKey, actions: [AppAction])]>([:])

    static func answeredVerbLinks(_ verbs: Set<String>, part: String, snapshot: AbilityStore.CatalogSnapshot, dataRoot: URL,
                                 turn: Turn?) throws -> JSONValue {
        let catalog = try actions(snapshot, dataRoot: dataRoot, turn: turn).actions
        let links = verbs.compactMap { verb -> (String, JSONValue)? in
            guard let action = catalog.first(where: { $0.id == verb }), action.authored, action.tool == part,
                  action.input["verb"] == .string(verb) else { return nil }
            return (verb, .object(["tool": .string("app"), "input": .object(["find": .string(action.id)])]))
        }
        return .object(Dictionary(uniqueKeysWithValues: links))
    }

    private static func actions(_ snapshot: AbilityStore.CatalogSnapshot, dataRoot: URL, turn: Turn?) throws -> (actions: [AppAction], authored: [AppAction]) {
        let records = try FileSenseRegistry(dataRoot: dataRoot).presentationRecords(snapshot)
        let own = try seedActions
        let sense = try senses(records: records, catalog: own, servedViews: SenseDoorViews.shared.latest, turn: turn)
        let rootKey = dataRoot.standardizedFileURL.path
        let revision = try snapshot.filesRevisionKeys()
        let senseKey = sense.map {
            SenseActionSignature(
                id: $0.id, read: $0.read, irreversible: $0.irreversible, screen: $0.screen,
                toolClass: $0.toolClass, reaches: $0.reaches, reach: $0.reach, authored: $0.authored, isFold: $0.isFold, tool: $0.tool
            )
        }
        let cacheKey = AuthoredActionsCacheKey(root: rootKey, revision: revision, senses: senseKey)
        let authored: [AppAction]
        if snapshot.isClean, let cached = authoredActionsMemo.withLock({ $0[rootKey] }), cached.key == cacheKey {
            authored = cached.actions
        } else {
            let built = try self.authored(
                catalog: own + sense,
                snapshot: try ToolDispatcher.checkedAuthoredCatalog(dataRoot: dataRoot, snapshot: snapshot).get()
            )
            if snapshot.isClean {
                try AbilityStore(dataRoot: dataRoot).publishCatalogProjection(revision: revision, snapshot: snapshot) {
                    authoredActionsMemo.withLock { entries in
                        if entries.count >= 16, entries[rootKey] == nil { entries.removeAll(keepingCapacity: true) }
                        entries[rootKey] = (cacheKey, built)
                    }
                }
            }
            authored = built
        }
        let discoveryOnlyItem = cognitionCapsuleRead?.id
        let items = AppDoorNames.items.sorted { $0.key < $1.key }.flatMap { page, items in
            items.sorted { $0.key < $1.key }.filter {
                !$0.key.contains("<") && page + "/" + $0.key != discoveryOnlyItem
            }.map { item, title in
                AppAction(page + "/" + item, page, title,
                    tool: "app_page_read", input: ["page": .string(page), "item": .string(item)], read: true)
            }
        }
        let visible = turn.map(TurnAssembly.isAgentItself) != true ? own.filter { $0.id != TurnAssembly.action } : own
        return (items + visible + authored + sense, authored)
    }

    public static func on(page: String, dataRoot: URL = PersistenceCore.defaultDataRoot(), turn: Turn?) throws -> [AppAction] {
        try on(page: page, in: checkedInventory(dataRoot: dataRoot, turn: turn).actions)
    }

    private static func on(page: String, in actions: [AppAction]) -> [AppAction] {
        let page = AppDoorNames.resolve(page)
        return actions.filter { $0.page == page || $0.page == "*" || ($0.authored && page == "tools") }
    }
}
