import Foundation
import PersistenceCore
import NativeAgentShared
// Blueprint: | `NativeOAuthFlow+Loopback.swift` | ChatGPT loopback sign-in and token exchange |

extension NativeOAuthFlow {

    public static let openAILoopbackPort: UInt16 = 1455
    public static let openAILoopbackPath = "/auth/callback"

    @concurrent
    public static func startOpenAILoopbackFlow(
        platform: any NativeOAuthPlatformPort.Type,
        dataRoot: URL = PersistenceCore.defaultDataRoot()
    ) async throws -> OAuthFlowResult {
        let attempt = signInAttempts.begin(authority: .chatGPT, dataRoot: dataRoot)
        defer { signInAttempts.finish(attempt) }
        let config = ProviderOAuthConfig.openai
        let redirectURI = "http://localhost:\(openAILoopbackPort)\(openAILoopbackPath)"

        let pkce = PKCE.generate()
        let state = OAuthGrantOperations.randomHex(16)
        let authURL: URL
        do { authURL = try config.buildAuthURL(
            redirectURI: redirectURI,
            state: state,
            challenge: pkce.challenge
        ) } catch {
            return OAuthFlowResult(ok: false, error: "Invalid authorization URL: \(error.localizedDescription)")
        }

        let callback: LoopbackCallback
        do {
            callback = try await platform.runLoopbackAuthSession(
                authURL: authURL,
                port: openAILoopbackPort,
                expectedState: state
            )
        } catch OAuthLoopbackCallbackError.canceled {
            throw CancellationError()
        } catch let cancellation as CancellationError {
            throw cancellation
        } catch {
            return OAuthFlowResult(ok: false,
                error: "ChatGPT sign-in failed: \(error.localizedDescription)")
        }

        let code: String
        switch callback {
        case .code(let value): code = value
        case .declined(let error): return OAuthFlowResult(ok: false, error: "ChatGPT returned an error: \(error)")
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
                try config.persistTokens(tokens, dataRoot)
            }
        } catch {
            return OAuthFlowResult(ok: false,
                error: "Could not write token file: \(error.localizedDescription)")
        }

        do {
            _ = try await ChatGPTAccountModelRefresh.shared.refresh(dataRoot: dataRoot, force: true)
        } catch {
            nativeLog("ChatGPT account model refresh after sign-in failed: %@", error.localizedDescription)
        }
        return OAuthFlowResult(ok: true, error: nil)
    }

}
