import Synchronization
import Foundation
import Darwin
import NativeAgentCore
import PersistenceCore
// Blueprint: | `NativeOAuthFlow.swift` | Checked sign-in ownership and setup-token persistence off the UI actor; browser presentation uses its platform port |


public struct OAuthFlowResult: Sendable {
    public init(ok: Bool, error: String?) { self.ok = ok; self.error = error }
    public let ok: Bool
    public let error: String?
}

public enum NativeOAuthFlow {
    public static func normalizedSetupToken(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\t", with: "")
    }
    @concurrent public nonisolated static func saveAnthropicSetupToken(_ raw: String, dataRoot: URL) async -> String? {
        let t = normalizedSetupToken(raw)
        guard t.hasPrefix("sk-ant-oat") else {
            return "That isn't a setup token. Setup tokens start with sk-ant-oat."
        }
        do {
            let providersDir = dataRoot.appendingPathComponent("providers", isDirectory: true)
            let path = providersDir.appendingPathComponent("anthropic_oauth_direct.json")
            try FileManager.default.createDirectory(at: providersDir, withIntermediateDirectories: true)
            let now = ISO8601DateFormatter().string(from: Date())
            let payload: [String: Any] = [
                "access_token": t,
                "auth_mode": "oauth",
                "saved_at": now,
            ]
            try OAuthGrantOperations.writeJSONObject(payload, to: path)
            return nil
        } catch {
            return "Failed to save setup-token: \(error.localizedDescription)"
        }
    }

    static let signInAttempts = OAuthSignInAttempts()

    public static let callbackURLScheme = "nativeagent"


    @concurrent
    public static func startOAuthFlow(
        platform: any NativeOAuthPlatformPort.Type,
        providerId: String,
        dataRoot: URL? = nil
    ) async throws -> OAuthFlowResult {
        try Task.checkCancellation()
        let root = dataRoot ?? PersistenceCore.defaultDataRoot()
        if normalizedOAuthProviderId(providerId) == "xai_oauth_direct" {
            return try await startXAIOAuthFlow(platform: platform, dataRoot: root)
        }

        if providerId == "openai_oauth_direct" {
            return try await startOpenAILoopbackFlow(platform: platform, dataRoot: root)
        }

        let config: ProviderOAuthConfig
        switch providerId {
        case "anthropic_oauth_direct": config = .anthropic
        default:
            return OAuthFlowResult(ok: false,
                error: "Unknown OAuth provider id: \(providerId)")
        }

        let attempt = signInAttempts.begin(authority: .anthropic, dataRoot: root)
        defer { signInAttempts.finish(attempt) }
        let pkce = PKCE.generate()
        let state = pkce.verifier

        let redirectURI = config.redirectURI

        let authURL: URL
        do { authURL = try config.buildAuthURL(
            redirectURI: redirectURI,
            state: state,
            challenge: pkce.challenge
        ) } catch {
            return OAuthFlowResult(ok: false, error: "Invalid authorization URL: \(error.localizedDescription)")
        }

        let callbackURL: URL
        do {
            callbackURL = try await platform.runAuthSession(
                authURL: authURL,
                providerId: providerId
            )
        } catch where platform.isCanceledLogin(error) {
            throw CancellationError()
        } catch {
            return OAuthFlowResult(ok: false,
                error: "Auth session failed: \(error.localizedDescription)")
        }

        let code: String
        switch validateCallback(callbackURL, expectedState: state) {
        case .code(let validatedCode):
            code = validatedCode
        case .failure(let message):
            return OAuthFlowResult(ok: false, error: message)
        }

        try Task.checkCancellation()
        let tokens: [String: Any]
        do {
            tokens = try await config.exchangeCode(
                code: code,
                verifier: pkce.verifier,
                state: state,
                redirectURI: redirectURI
            )
        } catch {
            return OAuthFlowResult(ok: false,
                error: "Token exchange failed: \(OAuthGrantOperations.redact(error.localizedDescription))")
        }

        do {
            try signInAttempts.commit(attempt) {
                try config.persistTokens(tokens, root)
            }
        } catch {
            return OAuthFlowResult(ok: false,
                error: "Could not write token file: \(error.localizedDescription)")
        }

        return OAuthFlowResult(ok: true, error: nil)
    }

    public static func normalizedOAuthProviderId(_ providerId: String) -> String {
        switch providerId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "xai_oauth_direct":
            return "xai_oauth_direct"
        default:
            return providerId
        }
    }
}

final class OAuthSignInAttempts: Sendable {
    enum Authority: Hashable {
        case chatGPT
        case anthropic
        case xAI

        init?(providerId: String) {
            switch NativeOAuthFlow.normalizedOAuthProviderId(providerId) {
            case "openai_oauth_direct", "codex": self = .chatGPT
            case "anthropic_oauth_direct": self = .anthropic
            case "xai_oauth_direct": self = .xAI
            default: return nil
            }
        }
    }

    struct Key: Hashable {
        let authority: Authority
        let root: String

        init(authority: Authority, dataRoot: URL) {
            self.authority = authority
            root = dataRoot.standardizedFileURL.resolvingSymlinksInPath().path
        }
    }

    struct Attempt {
        let key: Key
        let id: UUID
    }

    private let current = Mutex<[Key: UUID]>([:])

    func begin(authority: Authority, dataRoot: URL) -> Attempt {
        let attempt = Attempt(key: Key(authority: authority, dataRoot: dataRoot), id: UUID())
        current.withLock { current in current[attempt.key] = attempt.id }
        return attempt
    }

    func finish(_ attempt: Attempt) {
        current.withLock { current in
            if current[attempt.key] == attempt.id { current[attempt.key] = nil }
        }
    }

    func commit(_ attempt: Attempt, write: () throws -> Void) throws {
        try current.withLock { current in
            guard current[attempt.key] == attempt.id, !Task.isCancelled else {
                throw NSError(domain: "NativeOAuthFlow", code: -23, userInfo: [
                    NSLocalizedDescriptionKey: "Sign-in was canceled or superseded. Start sign-in again."
                ])
            }
            try write()
        }
    }

    func clear(authority: Authority, dataRoot: URL, remove: () -> Bool) -> Bool {
        let key = Key(authority: authority, dataRoot: dataRoot)
        return current.withLock { current in
            current[key] = nil
            return remove()
        }
    }
}
