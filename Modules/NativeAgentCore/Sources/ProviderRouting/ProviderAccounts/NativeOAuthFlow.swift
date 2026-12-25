import Synchronization
import Foundation
import Darwin
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `NativeOAuthFlow.swift` | Checked sign-in ownership and setup-token persistence off the UI actor; browser presentation uses its platform port |


public struct OAuthFlowResult: Sendable {
    public init(ok: Bool, error: String?) { self.ok = ok; self.error = error }
    public let ok: Bool
    public let error: String?
}

public enum NativeOAuthFlow {
    public static func normalizedSetupToken(_ raw: String) -> String {
        raw.filter { !$0.isWhitespace }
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
            let now = NativeTimestampFormat.plainZulu(Date())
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
        guard let authority = OAuthSignInAttempts.Authority(providerId: providerId) else {
            return OAuthFlowResult(ok: false, error: "Unknown OAuth provider id: \(providerId)")
        }
        return try await signInAttempts.run(authority: authority, dataRoot: root) { attempt in
            switch authority {
            case .xAI: return try await startXAIOAuthFlow(platform: platform, dataRoot: root, attempt: attempt)
            case .chatGPT: return try await startOpenAILoopbackFlow(platform: platform, dataRoot: root, attempt: attempt)
            case .anthropic: return try await startAnthropicFlow(platform: platform, dataRoot: root, attempt: attempt)
            }
        }
    }

    private static func startAnthropicFlow(platform: any NativeOAuthPlatformPort.Type, dataRoot root: URL,
                                           attempt: OAuthSignInAttempts.Attempt) async throws -> OAuthFlowResult {
        let config = ProviderOAuthConfig.anthropic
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
                providerId: "anthropic_oauth_direct"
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

    struct Attempt: Sendable {
        let key: Key
        let id: UUID
    }

    private typealias Run = (id: UUID, task: Task<OAuthFlowResult, Error>)
    private let current = Mutex<[Key: Run]>([:])

    func run(authority: Authority, dataRoot: URL,
             operation: @escaping @Sendable (Attempt) async throws -> OAuthFlowResult) async throws -> OAuthFlowResult {
        let attempt = Attempt(key: Key(authority: authority, dataRoot: dataRoot), id: UUID())
        let task = current.withLock { current -> Task<OAuthFlowResult, Error>? in
            guard current[attempt.key] == nil else { return nil }
            let task = Task {
                try Task.checkCancellation()
                return try await operation(attempt)
            }
            current[attempt.key] = (attempt.id, task)
            return task
        }
        guard let task else { return OAuthFlowResult(ok: false, error: "Sign-in is already in progress.") }
        defer {
            current.withLock { current in
                if current[attempt.key]?.id == attempt.id { current[attempt.key] = nil }
            }
        }
        return try await withTaskCancellationHandler {
            let result = try await task.value
            if !result.ok, task.isCancelled { throw CancellationError() }
            return result
        } onCancel: { task.cancel() }
    }

    func commit(_ attempt: Attempt, write: () throws -> Void) throws {
        try current.withLock { current in
            guard current[attempt.key]?.id == attempt.id, !Task.isCancelled else { throw CancellationError() }
            try write()
        }
    }

    func clear(authority: Authority, dataRoot: URL, remove: () -> Bool) -> Bool {
        let key = Key(authority: authority, dataRoot: dataRoot)
        let (pending, cleared) = current.withLock { current in
            (current.removeValue(forKey: key)?.task, remove())
        }
        pending?.cancel()
        return cleared
    }
}
