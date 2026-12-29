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
        guard id != "codex", ProviderRegistry.connectableProviderIds.contains(id),
              let mode = authModes(for: id).first, authMode == nil || authMode == mode else { return .unsupported }
        return mode == "oauth" ? .oauth : .apiKey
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
            return .init(provider_id: id, verdict: .missingCredential, error: "Paste a key first.")
        }

        let probe = KeyProbe(id: id, apiKey: apiKey, credential: LLMProviderStatusFeed.fingerprint(apiKey), dataRoot: dataRoot)
        if id == "kimi-code" || id == "amazon_bedrock" { return try await probe.completion() }
        return try await probe.account(saved: draftKey == nil)
    }

    private struct KeyProbe: Sendable {
        let id: String
        let apiKey: String
        let credential: String
        let dataRoot: URL

        func failed(_ failure: ProviderFailure?, model: String?, evidence: String) -> NativeAgentShared.ProviderTestResult {
            let name = ProviderHold.name(id)
            let message: String
            switch failure {
            case .authExpired: message = "\(name) rejected this key. Paste a new one."
            case .network, .offline: message = "I couldn't reach \(name). Check your connection and try again."
            case .overloaded: message = "\(name) is busy. Try again in a moment."
            case .rateLimited, .quotaExceeded, .billingNotConfigured, .requestRejected(_?):
                let reason = failure?.reason(for: id) ?? .unknown
                message = reason.line(name) + (failure?.timing.map { " " + $0.line } ?? "")
            case .refused, .requestRejected(nil):
                message = "\(name) declined the check. Check what this key can access."
            default: message = "I couldn't confirm this key from \(name)'s reply. Try checking again."
            }
            return .init(provider_id: id, verdict: .failed, model_used: model, detail: evidence,
                         error: message, cause: failure?.encoded, credential: credential)
        }
        func interrupted(_ error: Error) -> NativeAgentShared.ProviderTestResult {
            if let diagnostic = error as? ProviderFailure.Diagnostic, let repair = diagnostic.repair {
                return NativeAgentShared.ProviderTestResult(provider_id: id, verdict: .failed, response: nil, model_used: nil,
                    detail: diagnostic.detail.replacingOccurrences(of: apiKey, with: "[redacted]"),
                    error: repair.message.replacingOccurrences(of: apiKey, with: "[redacted]"), cause: diagnostic.cause.encoded, credential: credential)
            }
            return failed(ProviderFailure.classify(error), model: nil,
                          evidence: error.localizedDescription.replacingOccurrences(of: apiKey, with: "[redacted]"))
        }
        func refused(_ http: HTTPURLResponse, _ body: Data, model: String?, ms: String) -> NativeAgentShared.ProviderTestResult {
            let code = http.statusCode
            let detail = String(ProviderFailure.wireDetail(body).replacingOccurrences(of: apiKey, with: "[redacted]").prefix(600))
            let evidence = "HTTP \(code) after \(ms)ms" + (detail.isEmpty ? "" : ": " + detail)
            let error = ProviderFailure.errorObject(body)
            let wait = ProviderWait(from: http, error: error)
            let cause = ProviderFailure.http(status: code, detail: detail, retryAfter: wait?.seconds, provider: id,
                                             error: error, timing: wait?.timing, spent: wait?.spent == true)
            let ambiguous = code == 403 && cause.reason(for: id) != .keyLimit
            return failed(ambiguous ? ProviderFailure.wire(detail, fallback: .refused) : cause, model: model, evidence: evidence)
        }

        func completion() async throws -> NativeAgentShared.ProviderTestResult {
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
            do {
                let (body, http, ms) = try await load(req)
                let code = http.statusCode
                if (200..<300).contains(code) {
                    guard !body.isEmpty, validate != nil || (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["content"] is [Any] else {
                        return failed(nil, model: probeModel, evidence: "HTTP \(code) after \(ms)ms without a readable reply")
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
                                          evidence: "HTTP \(code) after \(ms)ms: \(detail)")
                        }
                    }
                    return .init(provider_id: id, verdict: .passed, model_used: probeModel, detail: "latency=\(ms)ms", credential: credential)
                }
                return refused(http, body, model: probeModel, ms: ms)
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                return interrupted(error)
            }
        }

        typealias Response = (body: Data, http: HTTPURLResponse, ms: String)
        func load(_ req: URLRequest) async throws -> Response {
            let start = Date()
            let (body, response) = try await ProviderHTTP.session.data(for: req)
            let ms = unsafe String(format: "%.0f", Date().timeIntervalSince(start) * 1000)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            try ProviderFailure.checkNetworkAccess(http)
            return (body, http, ms)
        }

        func decode(_ response: Response) async throws -> ModelCatalogFetch? {
            guard (200..<300).contains(response.http.statusCode) else { return nil }
            guard let reply = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any],
                  reply["error"] == nil || reply["error"] is NSNull else { throw ProviderFailure.malformedResponse }
            if id == "openrouter" {
                guard (reply["data"] as? [String: Any])?.isEmpty == false else { throw ProviderFailure.malformedResponse }
                return nil
            }
            if id == "moonshot" {
                return ModelCatalogFetch(models: try MoonshotModelCatalog.parseModelsResponse(response.body), isComplete: true)
            }
            return try await FirstPartyModelDiscovery.fetch(route: id, token: apiKey, session: ProviderHTTP.session, firstPage: response.body)
        }

        func account(saved: Bool) async throws -> NativeAgentShared.ProviderTestResult {
            let modelsEndpoint: URL? = switch id {
            case "moonshot": MoonshotModelCatalog.endpoint
            case "openrouter": URL(string: "https://openrouter.ai/api/v1/key")
            default: FirstPartyModelDiscovery.endpoint(id)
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
            let requested = Date()
            do {
                let response: Response
                var catalogDetail: String?
                let catalog = id == "moonshot" ? MoonshotModelCatalog.cache : FirstPartyModelDiscovery.catalog(for: id)
                if saved, let catalog {
                    let (received, error) = try await catalog.probe(credential: apiKey, dataRoot: dataRoot, load: { [req] in try await self.load(req) }, decode: decode)
                    response = received
                    catalogDetail = error?.reason.replacingOccurrences(of: apiKey, with: "[redacted]")
                } else {
                    response = try await load(req)
                    _ = try await decode(response)
                }
                let (body, http, ms) = response
                if (200..<300).contains(http.statusCode) {
                    if id == "openrouter", saved, let reply = try? JSONValue.parse(body).objectValue {
                        PlanUse.keyLimits(reply, request: req, root: dataRoot, at: requested)
                    }
                    return .init(provider_id: id, verdict: .passed,
                                 detail: "latency=\(ms)ms" + (catalogDetail.map { "; model list not saved: \($0)" } ?? ""),
                                 error: catalogDetail == nil ? nil : "I couldn't update the model list. Refresh it in Providers.",
                                 credential: credential)
                }
                return refused(http, body, model: nil, ms: ms)
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                return interrupted(error)
            }
        }
    }
}
