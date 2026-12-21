import Foundation
// Blueprint: | `ProviderInfo+ShownName.swift` | `ProviderInfo.shownName`: the name the user reads for an account on the Providers page and its sheet (Claude subscription, ChatGPT, Anthropic API, OpenAI API, xAI Grok, Google Gemini, DeepSeek, else the runtime's `display_name`); routing, sorting, Telegram, the phone snapshot and the agent's account list keep `display_name` |

public extension ProviderInfo {
    var shownName: String { Self.shownName(provider_id, runtime: display_name) }

    static func shownName(_ id: String, runtime: String) -> String {
        switch id {
        case "anthropic_oauth_direct": "Claude subscription"
        case "openai_oauth_direct": "ChatGPT"
        case "anthropic": "Anthropic API"
        case "openai": "OpenAI API"
        case "xai_oauth_direct": "xAI Grok"
        case "google": "Google Gemini"
        case "deepseek": "DeepSeek"
        default: runtime
        }
    }
}
