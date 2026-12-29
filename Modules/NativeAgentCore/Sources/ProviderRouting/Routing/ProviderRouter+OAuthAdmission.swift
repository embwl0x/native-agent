import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import os
// Blueprint: | `ProviderRouter+OAuthAdmission.swift` | Observed OAuth credential admission and expiry interpretation |

extension ProviderRouter {
    typealias SignIn = (Bool, String, String?, unavailable: Bool, owner: String?)

    nonisolated static func signedInCredential(providerID: String, dataRoot: URL) throws -> ProviderHold.Account {
        let providersDir = dataRoot.appendingPathComponent("providers", isDirectory: true)
        let reading: SignIn
        switch providerID {
        case "openai_oauth_direct", "codex": reading = validateOpenAIOAuthDirect(dataRoot: dataRoot)
        case "anthropic_oauth_direct": reading = validateAnthropicOAuthDirect(providersDir: providersDir)
        case "xai_oauth_direct": reading = validateXAIOAuthDirect(providersDir: providersDir)
        default: return .init()
        }
        if reading.unavailable {
            throw ProviderFailure.Diagnostic(cause: .routingUnavailable, detail: reading.1)
        }
        return ProviderHold.Account(token: reading.2, owner: reading.owner)
    }
    nonisolated static func validateOpenAIOAuthDirect(
        dataRoot: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> SignIn {
        let path = ChatGPTTransport.preferredAuthPath(dataRoot: dataRoot, environment: environment)
        let object: [String: Any]?
        do { object = try ChatGPTTransport.loadAuthBlob(at: path) }
        catch { return (false, ProviderFailure.diagnosticDescription(error), nil, true, nil) }
        let status = ChatGPTTransport.credentialStatus(object, path: path)
        let tokens = object?["tokens"] as? [String: Any] ?? [:]
        let access = tokens["access_token"] as? String
        return (status.usable, status.detail, status.usable ? access : nil, false, access == nil ? nil : ChatGPTTransport.accountID(in: tokens))
    }
    nonisolated static func validateAnthropicOAuthDirect(
        providersDir: URL,
        preRead: ProviderConfigRead? = nil
    ) -> SignIn {
        let path = providersDir.appendingPathComponent("anthropic_oauth_direct.json")
        let parsed: [String: Any]?
        if let preRead {
            if let reason = preRead.unreadable { return (false, reason, nil, true, nil) }
            parsed = preRead.object
        } else {
            do {
                let data = try ProviderStateValidation.dataIfPresent(at: path)
                parsed = try data.map { try ProviderStateValidation.credential(data: $0) }
            } catch {
                return (false,
                    "Anthropic credentials at \(path.path) could not be read: \(error.localizedDescription). Repair that file before reconnecting.", nil, true, nil)
            }
        }
        let status = AnthropicOAuthTransport.credentialStatus(parsed)
        let access = parsed.flatMap { OAuthRefreshBinding.tokenSet($0, provider: "anthropic_oauth_direct")["access_token"] as? String }
        return (status.usable, status.detail, status.usable && access?.isEmpty == false ? access : nil, false, OAuthRefreshBinding.string(parsed?["oauth_account_identity"]))
    }
    nonisolated static func validateXAIOAuthDirect(
        providersDir: URL,
        preRead: ProviderConfigRead? = nil
    ) -> SignIn {
        let path = providersDir.appendingPathComponent("xai_oauth_direct.json")
        let parsed: [String: Any]?
        if let preRead {
            if let reason = preRead.unreadable { return (false, reason, nil, true, nil) }
            parsed = preRead.object
        } else {
            do { parsed = try XAIOAuthCredentialStore.read(at: path) }
            catch { return (false,
                "xAI credentials at \(path.path) are unavailable: \(error.localizedDescription). Repair their Keychain reference in Providers.", nil, true, nil) }
        }
        let status = XAIOAuthTransport.credentialStatus(parsed)
        let access = parsed.flatMap { OAuthRefreshBinding.string(OAuthRefreshBinding.tokenSet($0, provider: "xai_oauth_direct")["access_token"]) }
        return (status.usable, status.detail, status.usable ? access : nil, false, OAuthRefreshBinding.string(parsed?["oauth_account_identity"]))
    }
    public nonisolated static func parseAuthExpiresAt(_ raw: Any?) -> Date? {
        guard let raw else { return nil }
        func epoch(_ seconds: TimeInterval) -> Date? {
            guard seconds.isFinite,
                  seconds >= Date.distantPast.timeIntervalSince1970,
                  seconds <= Date.distantFuture.timeIntervalSince1970 else { return nil }
            return Date(timeIntervalSince1970: seconds)
        }
        if let i = raw as? Int { return epoch(TimeInterval(i)) }
        if let d = raw as? Double { return epoch(d) }
        guard let s = raw as? String, !s.isEmpty else { return nil }
        if let unix = TimeInterval(s) { return epoch(unix) }
        return NativeTimestampFormat.parseBasicZulu(s) ?? NativeTimestampFormat.parseISO8601(s)
    }
}
