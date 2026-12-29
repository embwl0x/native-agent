import NativeAgentShared
// Blueprint: | `ProviderCatalogSnapshot.swift` | Checked provider account catalog and offered models |

public struct ProviderCatalogSnapshot: Sendable {
    let catalogs: [String: ProviderRouter.Catalog]
    package let account: CodexAccountModelCatalog
    package let openRouter: ModelCatalogRead
    package let moonshotFailure: String?
    package var hasLiveList: Bool { catalogs.values.contains { $0.list?.isLive == true } }
    package var firstPartyFailures: [String] {
        catalogs.compactMap { route, catalog in
            catalog.list?.refreshFailure.map { "\(FirstPartyModelDiscovery.accountName(route)): \($0)" }
        }.sorted()
    }

    public let routing: ProviderRoutingSnapshot
    public let providers: [Provider]
    public let rowSet: ProviderSurfaceRowSet
}
