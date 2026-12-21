import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ProviderRouter+ConnectionProbe.swift` | Native connection-probe capability, execution and evidence |

public extension ProviderRouter {
    enum ConnectionProbe: Sendable {
        case oauth, apiKey, unsupported
    }

    static func connectionProbe(_ id: String, authMode: String?) -> ConnectionProbe {
        switch (id, authMode) {
        case ("openai_oauth_direct", nil), ("anthropic_oauth_direct", nil), ("xai_oauth_direct", nil),
             ("openai_oauth_direct", "oauth"?), ("anthropic_oauth_direct", "oauth"?), ("xai_oauth_direct", "oauth"?):
            return .oauth
        case ("openai", nil), ("anthropic", nil), ("moonshot", nil), ("kimi-code", nil), ("openrouter", nil),
             ("deepseek", nil), ("deepseek", "api_key"?),
             ("meta", nil), ("meta", "api_key"?), ("google", nil), ("google", "api_key"?), ("amazon_bedrock", nil), ("amazon_bedrock", "api_key"?),
             ("openai", "api_key"?), ("anthropic", "api_key"?), ("moonshot", "api_key"?), ("kimi-code", "api_key"?), ("openrouter", "api_key"?):
            return .apiKey
        default: return .unsupported
        }
    }

    static func unsupportedConnectionProbe(_ id: String) -> NativeAgentShared.ProviderTestResult {
        .init(provider_id: id, verdict: .unsupported,
              response: nil, model_used: nil,
              detail: "No native connection test is available for this provider and sign-in method. It was not checked.", error: nil)
    }

    static func probeAPIProvider(_ id: String, dataRoot: URL, draftKey: String?) async throws -> NativeAgentShared.ProviderTestResult {
        guard case .apiKey = connectionProbe(id, authMode: "api_key") else {
            return unsupportedConnectionProbe(id)
        }
        let configFile = "\(id).json"
        guard let apiKey = try draftKey ?? LLMCredentialResolver.checkedAPIKey(
            providerConfigFile: configFile, dataRoot: dataRoot
        ), !apiKey.isEmpty else {
            return NativeAgentShared.ProviderTestResult(
                provider_id: id, verdict: .missingCredential,
                response: nil, model_used: nil,
                detail: nil, error: "no api key configured"
            )
        }

        let credential = LLMProviderStatusFeed.fingerprint(apiKey)
        func failed(_ failure: ProviderFailure?, model: String?, evidence: String,
                    meaning: String? = nil) -> NativeAgentShared.ProviderTestResult {
            NativeAgentShared.ProviderTestResult(
                provider_id: id, verdict: .failed, response: nil, model_used: model, detail: evidence,
                error: failure == .authExpired ? LLMProviderStatusFeed.keyRejected
                    : evidence + " — " + (meaning ?? failure?.errorDescription ?? "the check failed"),
                cause: failure?.encoded, credential: credential)
        }
        func refused(_ code: Int, _ body: Data, model: String?, ms: String) -> NativeAgentShared.ProviderTestResult {
            let detail = String(ProviderFailure.wireDetail(body).replacingOccurrences(of: apiKey, with: "[redacted]").prefix(600))
            let evidence = "HTTP \(code) after \(ms)ms" + (detail.isEmpty ? "" : ": " + detail)
            if id == "deepseek", code == 402 {
                return failed(.quotaExceeded(retryAfter: nil), model: model, evidence: evidence, meaning: "Insufficient DeepSeek balance.")
            }
            guard code == 403 else { return failed(ProviderFailure.http(status: code, detail: detail), model: model, evidence: evidence) }
            let worded = ProviderFailure.wire(detail, fallback: .refused)
            return worded == .refused
                ? failed(.refused, model: model, evidence: evidence,
                         meaning: "this check's endpoint refused without saying why; the key is neither rejected nor proven")
                : failed(worded, model: model, evidence: evidence)
        }

        if id == "kimi-code" || id == "amazon_bedrock" {
            let snapshot = try await ProviderRouter(dataRoot: dataRoot).checkedProviderSnapshot()
            let probeModel = try snapshot.probeModel(for: id)
            let messages = [["role": "user", "content": "ping"]]
            var req: URLRequest
            let validate: (@Sendable (Data) async throws -> Void)?
            if id == "amazon_bedrock" {
                req = try AmazonBedrockTransport.request(key: apiKey, body: [
                    "model": probeModel,
                    "reasoning_effort": "low",
                    "max_completion_tokens": 8192,
                    "messages": messages,
                ], streaming: true)
                validate = AmazonBedrockTransport.validateProbeResponse
            } else {
                guard let endpoint = URL(string: "https://api.kimi.com/coding/v1/messages") else { throw URLError(.badURL) }
                req = URLRequest(url: endpoint)
                req.httpMethod = "POST"
                req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
                req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
                req.setValue("application/json", forHTTPHeaderField: "content-type")
                req.httpBody = try JSONSerialization.data(withJSONObject: ["model": probeModel, "max_tokens": 1, "messages": messages])
                validate = nil
            }
            req.timeoutInterval = .infinity
            let start = Date()
            do {
                let (body, response) = try await ProviderHTTP.session.data(for: req)
                let ms = String(format: "%.0f", Date().timeIntervalSince(start) * 1000)
                guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                let code = http.statusCode
                if (200..<300).contains(code) {
                    guard !body.isEmpty else {
                        return failed(nil, model: probeModel, evidence: "HTTP \(code) after \(ms)ms with an empty answer",
                                      meaning: "the provider accepted the request and sent nothing back; the route is not proven")
                    }
                    if let validate {
                        do {
                            try await validate(body)
                        } catch {
                            try Task.checkCancellation()
                            if error is CancellationError { throw error }
                            let cause = ProviderFailure.classify(error)
                            let detail = ProviderFailure.diagnosticDescription(error).replacingOccurrences(of: apiKey, with: "[redacted]")
                            return failed(cause == .authExpired ? nil : cause, model: probeModel,
                                          evidence: "HTTP \(code) after \(ms)ms: \(detail)", meaning: "the response did not prove the route")
                        }
                    }
                    return NativeAgentShared.ProviderTestResult(
                        provider_id: id, verdict: .passed,
                        response: nil, model_used: probeModel,
                        detail: "latency=\(ms)ms", error: nil, credential: credential
                    )
                }
                return refused(code, body, model: probeModel, ms: ms)
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                return failed(ProviderFailure.classify(error), model: nil,
                              evidence: error.localizedDescription.replacingOccurrences(of: apiKey, with: "[redacted]"))
            }
        }

        let modelsEndpoint: URL? = switch id {
        case "moonshot": MoonshotModelCatalog.endpoint
        case "meta": URL(string: "https://api.meta.ai/v1/models")
        case "google", "deepseek": FirstPartyModelDiscovery.endpoint(id)
        case "anthropic": URL(string: "https://api.anthropic.com/v1/models")
        case "openrouter": URL(string: "https://openrouter.ai/api/v1/key")
        case "openai": URL(string: "https://api.openai.com/v1/models")
        default: nil
        }
        guard let modelsEndpoint else { throw URLError(.badURL) }
        var req = URLRequest(url: modelsEndpoint)
        req.httpMethod = "GET"
        if id == "anthropic" {
            req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else if id == "google" {
            req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        } else {
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        req.timeoutInterval = .infinity
        let load: @Sendable () async throws -> (body: Data, code: Int, ms: String) = { [req] in
            let start = Date()
            let (body, response) = try await ProviderHTTP.session.data(for: req)
            let ms = String(format: "%.0f", Date().timeIntervalSince(start) * 1000)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            return (body, http.statusCode, ms)
        }
        let catalog = id == "moonshot" ? MoonshotModelCatalog.cache : (draftKey == nil ? FirstPartyModelDiscovery.catalog(for: id) : nil)
        do {
            let response: (body: Data, code: Int, ms: String)
            var catalogDetail = ""
            if let catalog {
                let (received, error) = try await catalog.probe(credential: apiKey, dataRoot: dataRoot, load: load) { response in
                    guard (200..<300).contains(response.code) else { return nil }
                    if id == "moonshot" {
                        let models = try MoonshotModelCatalog.parseModelsResponse(response.body)
                        return ModelCatalogFetch(models: models, isComplete: true)
                    }
                    return try await FirstPartyModelDiscovery.fetch(route: id, token: apiKey, session: ProviderHTTP.session,
                                                                   firstPage: response.body)
                }
                response = received
                if let failure = error as? ModelCatalogCache.FetchFailure {
                    catalogDetail = (id == "moonshot" ? "; catalog not saved: " : "; model list not saved: ") + failure.reason
                } else if let error {
                    catalogDetail = id == "moonshot" ? "; catalog not read: \(ProviderFailure.diagnosticDescription(error))"
                        : "; model list not saved: \(FirstPartyModelDiscovery.plain(error))"
                }
            } else {
                response = try await load()
            }
            let (body, code, ms) = response
            if (200..<300).contains(code) {
                return NativeAgentShared.ProviderTestResult(
                    provider_id: id, verdict: .passed,
                    response: nil, model_used: nil,
                    detail: "latency=\(ms)ms" + catalogDetail, error: nil, credential: credential
                )
            }
            return refused(code, body, model: nil, ms: ms)
        } catch {
            try Task.checkCancellation()
            if error is CancellationError { throw error }
            return failed(ProviderFailure.classify(error), model: nil,
                          evidence: error.localizedDescription.replacingOccurrences(of: apiKey, with: "[redacted]"))
        }
    }
}
