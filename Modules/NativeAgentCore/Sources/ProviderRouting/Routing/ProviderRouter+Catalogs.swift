import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ProviderRouter+Catalogs.swift` | One checked list per route in a snapshot, including hidden releases and evidence of completeness |

extension ProviderFailure {
    static func unverifiedCatalog(_ note: String) -> Diagnostic {
        let safe = ContextSecretContentPolicy.redactedFragment(note)
        return Diagnostic(cause: .routingUnavailable, detail: safe, repair: ToolFailureError(safe, effects: .none,
            code: "provider_routing_unavailable", recovery: .inspect))
    }
}

extension ProviderRouter {
    struct Catalog: Sendable {
        let route: String
        let rows: [ProviderModelInfo]
        var fault: String?
        var complete: Bool?
        var list: FirstPartyModelDiscovery.RouteList?
        var note: String?

        var canRetirePick: Bool {
            fault == nil && list?.isLive != false
                && (CodexAccountModelCatalog.isAccountBackedProvider(route) || FirstPartyModelCatalog.hasCatalog(route))
        }

        func lookup(_ model: String) -> OpenRouterModelCatalog.Lookup {
            OpenRouterModelCatalog.lookup(model, rows: rows, complete: complete, failure: fault)
        }

        func row(_ model: String) -> ProviderModelInfo? {
            if route == "openrouter" {
                if case .available(let row) = lookup(model) { return row }
                return nil
            }
            let id = route == "deepseek" ? FirstPartyModelCatalog.deepSeekModelID(model) : model
            return FirstPartyModelDiscovery.match(id, in: rows, id: \.id, live: list?.isLive == true)
        }

        func require(_ model: String) throws -> ProviderModelInfo {
            if route == "openrouter" { return try lookup(model).require(model) }
            _ = try checkedRows()
            guard let row = row(model) else { throw LLMError.modelUnavailable(provider: route, model: model) }
            return row
        }

        func checkedRows() throws -> [ProviderModelInfo] {
            if let fault { throw ProviderRoutingError.configurationFailed(fault) }
            guard !rows.isEmpty else {
                throw ProviderRoutingError.configurationFailed("\(route)'s model catalog is unavailable. Refresh its models in Providers.")
            }
            return rows
        }

        func pickerRow(_ model: String, visible: [JSONValue]) -> [String: JSONValue]? {
            if let list, list.isLive, let row = list.row(for: route == "deepseek" ? FirstPartyModelCatalog.deepSeekModelID(model) : model) {
                return row.providerJSON()
            }
            return visible.lazy.compactMap(\.objectValue).first { $0["id"] == .string(model) }
        }
    }

    final class Catalogs {
        let root: URL
        let preview: Bool
        let environment: [String: String]?
        lazy var account = CodexAccountModelCatalog(dataRoot: root, environment: environment ?? ProcessInfo.processInfo.environment, preview: preview)
        private(set) var lists: [String: Catalog] = [:]

        init(_ root: URL, preview: Bool = false, environment: [String: String]? = nil) {
            self.root = root
            self.preview = preview
            self.environment = environment
        }

        func include(_ route: String, read: ModelCatalogRead) {
            lists[route] = Self.saved(route, read)
        }

        private static func saved(_ route: String, _ read: ModelCatalogRead) -> Catalog {
            Catalog(route: route, rows: read.models, fault: read.freshness == .unavailable ? read.note : nil,
                    complete: read.isComplete, note: read.note)
        }

        subscript(route: String) -> Catalog {
            if let saved = lists[route] { return saved }
            let catalog = read(route)
            lists[route] = catalog
            return catalog
        }

        private func read(_ route: String) -> Catalog {
            if route == "openrouter" { return Self.saved(route, OpenRouterModelCatalog.cache.savedRead(dataRoot: root)) }
            if route == "moonshot" { return Self.saved(route, MoonshotModelCatalog.savedRead(dataRoot: root)) }
            if CodexAccountModelCatalog.isAccountBackedProvider(route) {
                return Catalog(route: route, rows: account.providerModels(providerID: route), fault: account.fault, note: account.note)
            }
            if FirstPartyModelDiscovery.isLiveRoute(route) {
                let list = FirstPartyModelDiscovery.currentList(route: route, dataRoot: root)
                return Catalog(route: route, rows: list.models.map { list.modelInfo($0, route: route) }, list: list, note: list.note)
            }
            guard route == TextNormalization.trimmedLowercased(route) else { return Catalog(route: route, rows: []) }
            return Catalog(route: route, rows: FirstPartyModelCatalog.models(forProviderID: route).map(\.providerModelInfo))
        }
    }

    nonisolated func catalogRows(_ route: String, preview: Bool = false) -> Catalog {
        Catalogs(dataRoot, preview: preview)[route]
    }

    public nonisolated func checkedCatalogModels(for providerID: String, preview: Bool = false) throws -> [ProviderModelInfo] {
        try catalogRows(providerID, preview: preview).checkedRows()
    }
}
