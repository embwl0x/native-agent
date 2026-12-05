import NativeAgentShared
// Blueprint: | `ProviderGroupWriteResult.swift` | Committed provider group write receipt |

public struct ProviderGroupWriteResult: Sendable {
    public let surfacesChanged: [String]
    public let snapshot: ProviderRoutingSnapshot
}
