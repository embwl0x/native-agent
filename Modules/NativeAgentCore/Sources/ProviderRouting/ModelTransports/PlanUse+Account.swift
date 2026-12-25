import Foundation
import NativeAgentShared
import PersistenceCore
import Synchronization
// Blueprint: | `PlanUse+Account.swift` | A requested account reading, tied to the credential across the read, published in order alongside call receipts |

extension PlanUse {
    package typealias CodexRead = @Sendable (URL) async throws -> JSONValue
    package static let providers = ProviderRegistry.connectableProviderIds
    package static let readable = subscriptions + ["openrouter", "deepseek"]

    private actor Reads {
        static let shared = Reads()
        private var orders: [String: LatestRead] = [:]

        func ask(_ provider: String, account: String, root: URL, codex: CodexRead) async throws -> PlanUse {
            let order = orders[account] ?? LatestRead()
            orders[account] = order
            return try await order.read({
                let fields = try await PlanUse.fetch(provider, boundTo: account, root: root, codex: codex)
                try Task.checkCancellation()
                guard identity(provider, root: root) == account else { throw URLError(.userAuthenticationRequired) }
                return PlanUse(provider: provider, account: account, facts: fields)
            }, publish: { reading in
                newest.withLock { $0[account, default: reading].merge(reading) }
                NotificationCenter.default.post(DidChange())
            })
        }
    }

    @concurrent package static func ask(_ provider: String, root: URL, codex: CodexRead) async throws -> Self? {
        guard let account = identity(provider, root: root) else { return nil }
        var reading = Self(provider: provider, account: account)
        if readable.contains(provider) {
            reading = try await Reads.shared.ask(provider, account: account, root: root, codex: codex)
        }
        if let saved = newest.withLock({ $0[account] }) { reading.merge(saved) }
        guard identity(provider, root: root) == account else { return nil }
        return reading
    }

    @concurrent private static func fetch(_ provider: String, boundTo account: String, root: URL, codex: CodexRead) async throws -> [String: Fact] {
        var reading = Reading()
        do {
            switch provider {
            case "openai_oauth_direct":
                let path = ChatGPTTransport.preferredAuthPath(dataRoot: root)
                let home = ChatGPTTransport.codexHomeForChild(authPath: path)
                guard let token = try await ChatGPTTransport.prepareCodexChildHome(home, authPath: path),
                      let id = try ChatGPTTransport.storedAccountID(at: path, matchingAccessToken: token),
                      identity(provider, root: root) == account else {
                    throw URLError(.userAuthenticationRequired)
                }
                let reply = try await codex(home)
                guard let account = reply.objectValue,
                      account["accountId"] == .string(id) || account["accountId"] == .null || account["accountId"] == nil,
                      try ChatGPTTransport.storedAccessToken(at: home.appendingPathComponent("auth.json")) == token else {
                    throw URLError(.userAuthenticationRequired)
                }
                reading.codex(account)
            case "anthropic_oauth_direct":
                let path = root.appendingPathComponent("providers/anthropic_oauth_direct.json")
                let token = try await AnthropicOAuthTransport(authPathOverride: path).ensureFreshAccessToken()
                guard identity(provider, root: root) == account else { throw URLError(.userAuthenticationRequired) }
                let headers = AnthropicOAuthTransport.apiHeaders(accessToken: token)
                reading.claude(try await get("https://api.anthropic.com/api/oauth/usage?cedar_ember=1", headers))
            case "openrouter", "deepseek":
                guard let key = try LLMCredentialResolver.checkedAPIKey(providerConfigFile: provider + ".json", dataRoot: root),
                      identity(provider, root: root) == account else {
                    throw URLError(.userAuthenticationRequired)
                }
                let headers = ["Authorization": "Bearer " + key]
                if provider == "openrouter" {
                    async let credits = get("https://openrouter.ai/api/v1/credits", headers)
                    async let limits = get("https://openrouter.ai/api/v1/key", headers)
                    do { reading.routerCredits(try await credits) }
                    catch { reading.put("private.credits.check", .detail(problem(error, reading: "the account balance"))) }
                    do { reading.routerKey(try await limits) }
                    catch { reading.put("private.key.check", .detail(problem(error, reading: "this key’s limits"))) }
                } else {
                    reading.deepSeek(try await get("https://api.deepseek.com/user/balance", headers))
                }
            default: break
            }
            guard !reading.fields.isEmpty else { throw URLError(.cannotParseResponse) }
            reading.put("check", .checked)
        } catch {
            try Task.checkCancellation()
            reading.put("check", .detail(problem(error, reading: "current usage")))
        }
        return reading.fields
    }

    private struct Refused: Error { let status: Int }

    private static func problem(_ error: Error, reading: String) -> String {
        let reason: String
        switch error {
        case let refusal as Refused: reason = " (HTTP \(refusal.status))"
        case let url as URLError:
            switch url.code {
            case .userAuthenticationRequired: reason = " with this sign-in"
            case .cannotParseResponse: reason = " from the reply"
            case .notConnectedToInternet: reason = " while offline"
            default: reason = " (network error \(url.code.rawValue))"
            }
        default: reason = ""
        }
        return "I couldn’t check " + reading + reason
    }

    private static func get(_ address: String, _ headers: [String: String]) async throws -> [String: JSONValue] {
        guard let url = URL(string: address) else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.allHTTPHeaderFields = headers
        let (data, response) = try await ProviderHTTP.session.data(for: request, delegate: NoRedirect())
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else { throw Refused(status: http.statusCode) }
        guard let object = try JSONValue.parse(data).objectValue else { throw URLError(.cannotParseResponse) }
        return object
    }
}
