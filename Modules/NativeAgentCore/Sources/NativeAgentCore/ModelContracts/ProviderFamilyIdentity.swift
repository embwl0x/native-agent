import NativeAgentShared
// Blueprint: | `ProviderFamilyIdentity.swift` | `ProviderFamilyIdentity` enum; `normalize` |

package enum ProviderFamilyIdentity {
    package static func normalize(_ raw: String) -> String {
        let family = TextNormalization.trimmedLowercased(raw)
        switch family {
        case "anthropic_oauth_direct": return "anthropic"
        case "openai_oauth_direct": return "openai"
        case "xai_oauth_direct": return "xai"
        default: return family
        }
    }
}
