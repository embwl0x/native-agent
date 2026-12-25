import Foundation
// Blueprint: | `ProviderSetupWords.swift` | `ProviderSetupWords`: the only thing a provider supplies to its setup sheet — how it connects (browser sign-in, an API key, a token a command prints, or a sign-in its own file holds), the one short sentence saying where that comes from and a quiet second line, the field's words, any other way in, and which browser sign-in belongs to it; an account the app does not name gets the key shape |

struct ProviderSetupWords: Equatable {
    enum Way: Equatable {
        case signIn(OAuthProvider)
        case key
        case setupToken(command: String)
        case savedSignIn
    }

    let way: Way
    let lead: String
    var note: String? = nil
    var field = "API key"
    var placeholder = "Paste the key"
    var otherWays: [Way] = []

    static func signInProvider(for id: String) -> OAuthProvider? {
        switch id {
        case "openai_oauth_direct", "codex": .chatgpt
        case "xai_oauth_direct": .xai
        case "anthropic_oauth_direct": .anthropic
        default: nil
        }
    }

    static func of(_ id: String, mode: String?, supported: [String], token: Bool = false) -> ProviderSetupWords {
        switch id {
        case "openai_oauth_direct":
            return .init(way: .signIn(.chatgpt), lead: "Sign in with your ChatGPT account in your browser.",
                note: "Codex shares this account. After a plan limit, I may use paid credits.")
        case "codex":
            return .init(way: .signIn(.chatgpt), lead: "Codex CLI uses your ChatGPT sign-in.",
                note: "Sign in once in your browser. Codex CLI needs to be installed on this Mac.")
        case "xai_oauth_direct":
            return .init(way: .signIn(.xai), lead: "Sign in with your xAI account in your browser.",
                note: "I'll pick it up here when you're done.")
        case "anthropic_oauth_direct" where !token:
            return .init(way: .signIn(.anthropic), lead: "Sign in with your Claude account in your browser.",
                note: "Claude may use paid credits even when your plan has room.", otherWays: [.setupToken(command: "claude setup-token")])
        case "anthropic_oauth_direct":
            return .init(way: .setupToken(command: "claude setup-token"), lead: "Run this in Terminal and paste the token it prints.",
                note: "Claude may use paid credits even when your plan has room.", field: "Setup token", placeholder: "sk-ant-oat01-…",
                otherWays: [.signIn(.anthropic)])
        case "anthropic":
            return .init(way: .key, lead: "Get an API key from the Claude Console (console.anthropic.com).",
                note: "Billed per use, separately from your Claude account.", placeholder: "sk-ant-…")
        case "openai":
            return .init(way: .key, lead: "Get an API key from platform.openai.com.",
                note: "Billed per use, apart from a ChatGPT plan.", placeholder: "sk-…")
        case "openrouter":
            return .init(way: .key, lead: "Get a key from openrouter.ai, under Keys.", placeholder: "sk-or-…")
        case "moonshot":
            return .init(way: .key, lead: "Get an API key from platform.moonshot.ai.",
                note: "Billed per use, separately from Kimi Code.")
        case "kimi-code":
            return .init(way: .key, lead: "Kimi Code uses an API key from your Kimi Code Console (kimi.com/code).",
                note: "The console shows the key once. Extra Usage can draw on your Kimi balance.")
        case "meta":
            return .init(way: .key, lead: "Get an API key from the Meta Model API dashboard.")
        case "google":
            return .init(way: .key, lead: "Get a Gemini API key from Google AI Studio.")
        case "deepseek":
            return .init(way: .key, lead: "Get an API key from the DeepSeek Platform.")
        case "amazon_bedrock":
            return .init(way: .key, lead: "Get a long-term API key from the Amazon Bedrock console.")
        default:
            let others: [Way] = supported.filter { $0 != mode }.compactMap { $0 == "oauth" ? .savedSignIn : $0 == "api_key" ? .key : nil }
            if mode == "oauth" {
                return .init(way: .savedSignIn, lead: "I'll use the sign-in saved in this account's provider file.",
                    note: "There's nothing to paste.", otherWays: others)
            }
            return .init(way: .key, lead: "Paste the API key this service gave you.", otherWays: others)
        }
    }

    var connected: String {
        switch way {
        case .signIn, .savedSignIn: "Signed in"
        case .key: "Key saved"
        case .setupToken: "Setup token saved"
        }
    }

    var removeLabel: String { way == .key ? "Remove key" : "Remove sign-in" }
}
