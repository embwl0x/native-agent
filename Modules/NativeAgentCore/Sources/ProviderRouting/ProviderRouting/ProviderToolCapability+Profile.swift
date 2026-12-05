// Blueprint: | `ProviderToolCapability+Profile.swift` | Checked provider tool-wire selection |

extension ProviderToolCapability {
    /// Execution distinguishes a known text-only adapter from an unknown route. Missing capability cannot authorize a tool grammar.
    public static func checkedWire(providerID: String) throws -> ProviderToolWire {
        guard let transport = transport(providerID: providerID) else {
            throw LLMError.notConfigured(provider: providerID)
        }
        return transport.toolWire
    }
}
