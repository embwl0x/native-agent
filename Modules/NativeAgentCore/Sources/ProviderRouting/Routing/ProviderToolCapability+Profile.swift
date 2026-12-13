// Blueprint: | `ProviderToolCapability+Profile.swift` | Checked provider tool-wire selection |

extension ProviderToolCapability {
    public static func checkedWire(providerID: String) throws -> ProviderToolWire {
        guard let transport = transport(providerID: providerID) else {
            throw LLMError.notConfigured(provider: providerID)
        }
        return transport.toolWire
    }
}
