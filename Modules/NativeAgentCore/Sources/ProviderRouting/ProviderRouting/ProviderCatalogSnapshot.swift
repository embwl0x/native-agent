import NativeAgentShared
// Blueprint: | `ProviderCatalogSnapshot.swift` | Checked provider account catalog and offered models |

public struct ProviderCatalogSnapshot: Sendable {
    public let routing: ProviderRoutingSnapshot
    public let providers: [Provider]
    public let rowSet: ProviderSurfaceRowSet
}
