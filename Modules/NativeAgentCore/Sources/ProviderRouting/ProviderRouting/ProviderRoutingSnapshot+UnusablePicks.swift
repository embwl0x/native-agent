import NativeAgentShared
// Blueprint: | `ProviderRoutingSnapshot+UnusablePicks.swift` | Read the refusal for a saved provider selection |

extension ProviderRoutingSnapshot {
    public func unusablePickNotice(for surface: String) -> String? {
        ProviderRoutingSurfaceLookup.value(unusablePicks, surface)
    }
}
