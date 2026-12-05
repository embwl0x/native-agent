import AppKit
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import Synchronization
// Blueprint: | `NativeOAuthFlow+SecretGrants.swift` | Pasted-secret grants and interactive Keyring sign-in |

extension NativeOAuthFlow {
    /// Keep sign-in tokens private and client secrets only while the card is open. PKCE/device sign-in parameters are data, and errors never carry values.
    @MainActor
    public static func grantSecret(_ name: String, ask: InlineInteraction.SecretAsk, pasted: String?,
                                   open: @escaping @Sendable () async -> Bool, shown: @MainActor () async -> Void) async -> String? {
        let generation = Keyring.generation(name)
        guard let signIn = ask.signIn else {
            do { try await Keyring.grant(name, value: pasted ?? "", hosts: ask.hosts, programs: ask.programs, generation: generation, open: open); return nil }
            catch { return error.localizedDescription }
        }
        let clientSecret = pasted.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        guard signIn.clientAuth != "basic" || clientSecret != nil else {
            return """
                oauth_client_secret_missing: This sign-in requires HTTP Basic client authentication. Enter the service-issued client secret on this \
                sign-in card.
                """
        }
        func keep(_ tokens: [String: Any]) async -> String? {
            do {
                let answer = try OAuthGrantOperations.validateTokenResponse(tokens, requiringRefreshToken: false)
                try await Keyring.grant(name, value: answer.accessToken, hosts: ask.hosts, programs: ask.programs,
                                        renewal: Keyring.renewal(answer, token: signIn.token, clientID: signIn.clientID, clientSecret: clientSecret,
                                                                 clientAuth: signIn.clientAuth, resource: signIn.resource),
                                        account: Keyring.account(tokens, hiding: [clientSecret]), generation: generation, open: open)
                return nil
            } catch { return error.localizedDescription }
        }
        if let device = signIn.device {
            var client = ["client_id": signIn.clientID]
            client["client_secret"] = clientSecret
            do { return await keep(try await deviceSignIn(name, signIn, device: device, client: client, shown: shown)) }
            catch is CancellationError { return "oauth_sign_in_cancelled: Sign-in was cancelled. Leave it stopped; no further action is needed." }
            catch { return error.localizedDescription }
        }
        guard var callback = URLComponents(string: signIn.redirect ?? "http://127.0.0.1"),
              callback.scheme == "http", ["127.0.0.1", "localhost"].contains(callback.host ?? ""),
              let port = UInt16(exactly: callback.port ?? 0),
              var authorize = signIn.authorize.flatMap(URLComponents.init(string:)), authorize.scheme == "https" else {
            return """
                oauth_sign_in_parameters_invalid: Sign-in requires an HTTPS authorize address and, if set, an HTTP loopback redirect. Correct \
                sign_in.authorize and sign_in.redirect (http://127.0.0.1:<port>/<path>) in app card.request.
                """
        }
        if callback.path.isEmpty { callback.path = "/callback" }
        guard let listenerPath = callback.url?.path else {
            return "oauth_sign_in_parameters_invalid: Correct sign_in.redirect in app card.request."
        }
        let server: NativeOAuthLoopbackCallbackServer
        do {
            server = try NativeOAuthLoopbackCallbackServer(preferredPort: port, path: listenerPath, displayName: name)
        } catch {
            return """
                oauth_listener_failed: Could not open the sign-in listener on port \(port): \(error.localizedDescription) Correct the reported socket \
                problem or sign_in.redirect in app card.request before starting a new sign-in.
                """
        }
        defer { server.cancel() }
        callback.port = server.redirectURI.port
        guard let redirect = callback.string else {
            return "oauth_sign_in_parameters_invalid: Could not construct the callback address. Correct sign_in.redirect in app card.request."
        }
        let pkce = PKCE.generate(), state = OAuthGrantOperations.randomHex(16)
        authorize.queryItems = (authorize.queryItems ?? []) + [
            URLQueryItem(name: "client_id", value: signIn.clientID), URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: redirect), URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: pkce.challenge), URLQueryItem(name: "code_challenge_method", value: "S256"),
        ] + (signIn.scopes.map { [URLQueryItem(name: "scope", value: $0)] } ?? [])
            + (signIn.resource.map { [URLQueryItem(name: "resource", value: $0)] } ?? [])
        guard let url = authorize.url, NSWorkspace.shared.open(url) else {
            return """
                oauth_browser_open_failed: macOS could not open the sign-in URL. Set a working default web browser in System Settings → Desktop & Dock → \
                Default web browser, then choose Try again on the \(name) card.
                """
        }
        let code: String
        do {
            switch validateCallback(try await server.wait(expectedState: state), expectedState: state,
                                    providerErrorMessage: { _ in "The service rejected browser sign-in." }) {
            case .code(let returned): code = returned
            case .failure(let reason):
                return "oauth_callback_invalid: \(reason) Start a new sign-in with Try again on the \(name) card."
            }
        } catch OAuthLoopbackCallbackError.canceled {
            return "oauth_sign_in_cancelled: Sign-in was cancelled. Leave it stopped; no further action is needed."
        } catch is CancellationError {
            return "oauth_sign_in_cancelled: Sign-in was cancelled. Leave it stopped; no further action is needed."
        } catch { return """
            oauth_callback_failed: \(error.localizedDescription) Inspect the callback failure before starting a new sign-in with Try again on the \(name) \
            card.
            """ }
        var form = ["grant_type": "authorization_code", "code": code, "redirect_uri": redirect,
                    "code_verifier": pkce.verifier, "client_id": signIn.clientID]
        form["client_secret"] = clientSecret
        form["resource"] = signIn.resource
        let tokens: [String: Any]
        do { tokens = try await OAuthGrantOperations.postToken(signIn.token, form, basic: signIn.clientAuth == "basic") }
        catch let failure as ProviderFailure.Diagnostic { return failure.localizedDescription }
        catch { return """
            oauth_token_exchange_failed: Browser approval finished, but sign-in is incomplete (\(Keyring.exchangeFailure(error))). Inspect sign_in.token \
            and client authentication in app card.request before starting a new sign-in.
            """ }
        return await keep(tokens)
    }

    @MainActor
    private static func deviceSignIn(_ name: String, _ signIn: InlineInteraction.SecretAsk.SignIn, device: String, client: [String: String],
                                     shown: @MainActor () async -> Void) async throws -> [String: Any] {
        let basic = signIn.clientAuth == "basic"
        let code = try await OAuthGrantOperations.deviceCode(device, client: client, scopes: signIn.scopes, basic: basic)
        Keyring.signingIn.withLock { $0[name] = "Enter \(code.userCode) at \(code.verificationURI.absoluteString)" }
        defer { Keyring.signingIn.withLock { $0[name] = nil } }
        _ = NSWorkspace.shared.open(code.verificationURIComplete ?? code.verificationURI)
        await shown()
        return try await OAuthGrantOperations.deviceToken(code, endpoint: signIn.token, client: client, basic: basic)
    }
}
