import SenseCore
import Foundation
import MacNerves
import NativeAgentCore
import PersistenceCore
import DeskCore
import MindCore
import NativeAgentShared
// Blueprint: | `AppActions.swift` | The agent's actions by id, page and policy, read from the held catalogue |

public enum AppActions {
    public static var all: [AppAction] { get throws { try seedActions } }

    public static func action(_ id: String, dataRoot: URL = PersistenceCore.defaultDataRoot(), turn: Turn?) throws -> AppAction? {
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return try ActionCatalogue.read(dataRoot: dataRoot, turn: turn).action(id)
    }

    static func action(_ id: String, in own: [AppAction]) -> AppAction? {
        let key = ToolNameAliases.actionKey(id)
        guard !key.isEmpty else { return nil }
        if let action = own.first(where: { $0.id == key }) { return action }
        return strictest(own.filter { $0.authored && $0.tool.lowercased() == key })
    }

    static func policyCatalog(dataRoot: URL, turn: Turn?) throws -> [String: AppActionBinding] {
        try ActionCatalogue.read(dataRoot: dataRoot, turn: turn).policy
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
        return try ActionCatalogue.read(dataRoot: dataRoot, turn: turn).lookup(id).checked
    }

    typealias Inventory = (catalogue: ActionCatalogue, actions: [AppAction], authored: [AppAction], disabled: Result<[JSONValue], any Error>)

    @concurrent static func inventory(dataRoot: URL, turn: Turn?, matchingDisabled: [String] = []) async throws -> Inventory {
        try checkedInventory(dataRoot: dataRoot, turn: turn, matchingDisabled: matchingDisabled)
    }

    static func checkedInventory(dataRoot: URL, turn: Turn?, matchingDisabled: [String] = []) throws -> Inventory {
        let abilities = AbilityStore(dataRoot: dataRoot)
        return try abilities.withCatalog { snapshot in
            let catalogue = try ActionCatalogue.read(snapshot, dataRoot: dataRoot, turn: turn)
            let disabled = Result { try disabledTools(matchingDisabled, abilities: abilities, snapshot: snapshot) }
            return (catalogue, catalogue.actions, catalogue.authored, disabled)
        }
    }

    static func answeredVerbLinks(_ verbs: Set<String>, part: String, snapshot: AbilityStore.CatalogSnapshot, dataRoot: URL,
                                 turn: Turn?) throws -> JSONValue {
        let catalogue = try ActionCatalogue.read(snapshot, dataRoot: dataRoot, turn: turn)
        let links = verbs.compactMap { verb -> (String, JSONValue)? in
            guard let action = catalogue.action(verb), action.id == verb, action.authored, action.tool == part,
                  action.input["verb"] == .string(verb) else { return nil }
            return (verb, .object(["tool": .string("app"), "input": .object(["find": .string(action.id)])]))
        }
        return .object(Dictionary(uniqueKeysWithValues: links))
    }

    public static func on(page: String, dataRoot: URL = PersistenceCore.defaultDataRoot(), turn: Turn?) throws -> [AppAction] {
        try ActionCatalogue.read(dataRoot: dataRoot, turn: turn).on(page: page)
    }
}
