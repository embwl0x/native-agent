import Foundation
import PersistenceCore
import NativeAgentShared

// Blueprint: | `MoonshotModelCatalog.swift` | `MoonshotModelCatalog`: authenticated model discovery |

public enum MoonshotModelCatalog {
    public static let endpoint = URL(string: "https://api.moonshot.ai/v1/models")

    static let cache = ModelCatalogCache(
        route: "moonshot",
        cachePath: { cachePath(dataRoot: $0) },
        endpoint: endpoint,
        readCache: { try readDecodedCache(dataRoot: $0) },
        credential: .apiKey(providerConfigFile: "moonshot.json"),
        fetchLive: { ModelCatalogFetch(models: try await fetchLiveModels(key: $0, session: $1), isComplete: true) }
    )

    static func savedRead(dataRoot: URL) -> ModelCatalogRead {
        cache.savedRead(dataRoot: dataRoot, missingCredentialNote: "Couldn't load models: no key is saved. Add a key to see its models.")
    }

    public static func refreshSaved(
        dataRoot: URL = PersistenceCore.defaultDataRoot(),
        session: URLSession = ProviderHTTP.session
    ) async -> String? {
        do {
            guard try cache.savedCredential(dataRoot: dataRoot) != nil else { return nil }
        } catch { return error.localizedDescription }
        let read = await cache.modelsWithFreshness(dataRoot: dataRoot, session: session, refresh: true)
        return read.freshness == .unavailable ? (read.failure ?? "the list could not be fetched") : nil
    }

    static func parseModelsResponse(_ data: Data) throws -> [ProviderModelInfo] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["data"] as? [[String: Any]] else { throw LLMError.providerError(message: "Moonshot returned an invalid model catalog envelope.") }
        var byID: [String: ProviderModelInfo] = [:]
        for row in rows {
            guard let rawID = row["id"] as? String else { throw LLMError.providerError(message: "Moonshot model row has no ID.") }
            let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty else { throw LLMError.providerError(message: "Moonshot model row has an empty ID.") }
            guard let context = positiveInt(row["context_length"]),
                  let vision = boolean(row["supports_image_in"]) else {
                throw LLMError.providerError(
                    message: "Moonshot did not establish the context window or image capability of \(id). Refresh its model catalog before selecting it.")
            }
            byID[id] = ProviderModelInfo(
                id: id,
                name: displayName(for: id),
                context_length: context,
                supports_streaming: true,
                supports_vision: vision,
                supports_tools: true,
                supports_json_mode: true,
                default_reasoning_effort: defaultReasoningEffort(for: id),
                supported_reasoning_efforts: supportedReasoningEfforts(for: id),
                supports_fast: false,
                controls_note: controlsNote(for: id)
            )
        }
        let declared = FirstPartyModelCatalog.moonshotModels.map(\.id)
        return byID.values.sorted { lhs, rhs in
            let left = declared.firstIndex(of: lhs.id) ?? declared.count
            let right = declared.firstIndex(of: rhs.id) ?? declared.count
            if left != right { return left < right }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    public static func defaultReasoningEffort(for modelID: String) -> String? {
        FirstPartyModelDiscovery.nearestSibling(of: modelID, route: "moonshot")?.defaultReasoningEffort
    }

    public static func supportedReasoningEfforts(for modelID: String) -> [String]? {
        FirstPartyModelDiscovery.nearestSibling(of: modelID, route: "moonshot")?.supportedReasoningEfforts
    }

    private static func controlsNote(for modelID: String) -> String? {
        supportedReasoningEfforts(for: modelID) == nil
            ? "Think controls are unknown for this Moonshot model; NativeAgent needs a declared adapter contract before it can be selected." : nil
    }

    private static func fetchLiveModels(key: String?, session: URLSession) async throws -> [ProviderModelInfo] {
        guard let key, !key.isEmpty else {
            throw LLMError.notConfigured(provider: "moonshot")
        }
        guard let endpoint else { throw URLError(.badURL) }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.timeoutInterval = .infinity
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        let status = http.statusCode
        guard (200..<300).contains(status) else {
            throw FirstPartyModelDiscovery.ModelListFailure(ProviderFailure.modelListIssue(status, data: data, provider: "moonshot"))
        }
        return try parseModelsResponse(data)
    }

    private static func cachePath(dataRoot: URL) -> URL {
        dataRoot.appendingPathComponent("providers/moonshot-models-cache.json")
    }

    private static let decodedCache = ModelCatalogDecodeCache()

    private static func readDecodedCache(dataRoot: URL) throws -> DecodedModelCatalog? {
        try decodedCache.read(url: cachePath(dataRoot: dataRoot),
            malformed: ProviderRoutingError.configurationFailed("The saved Moonshot model catalog is malformed. Refresh its models in Providers."),
            decode: decodeCache)
    }

    private static func decodeCache(_ values: [JSONValue]) -> DecodedModelCatalog? {
        guard let rows = JSONValue.array(values).foundationObject as? [[String: Any]] else { return nil }
        let models = rows.compactMap { row -> ProviderModelInfo? in
            guard let id = row["id"] as? String, !id.isEmpty,
                  let name = row["name"] as? String,
                  let context = positiveInt(row["context_length"]),
                  let streaming = boolean(row["supports_streaming"]),
                  let vision = boolean(row["supports_vision"]),
                  let tools = boolean(row["supports_tools"]),
                  let json = boolean(row["supports_json_mode"]) else { return nil }
            return ProviderModelInfo(
                id: id,
                name: name,
                context_length: context,
                supports_streaming: streaming,
                supports_vision: vision,
                supports_tools: tools,
                supports_json_mode: json,
                default_reasoning_effort: defaultReasoningEffort(for: id),
                supported_reasoning_efforts: supportedReasoningEfforts(for: id),
                supports_fast: false,
                controls_note: controlsNote(for: id)
            )
        }
        guard models.count == rows.count else { return nil }
        return DecodedModelCatalog(models: models)
    }

    private static func displayName(for id: String) -> String {
        id.split(separator: "-").map { part in
            let value = String(part)
            if value.lowercased() == "kimi" { return "Kimi" }
            if value.lowercased() == "highspeed" { return "Highspeed" }
            return value.uppercased().hasPrefix("K") && value.dropFirst().allSatisfy(\.isNumber)
                ? value.uppercased()
                : value.capitalized
        }.joined(separator: " ")
    }

    private static func positiveInt(_ value: Any?) -> Int? {
        guard let value else { return nil }
        switch JSONValue(fromFoundation: value) {
        case .int(let number) where number > 0: return Int(exactly: number)
        case .double(let number) where number > 0: return Int(exactly: number)
        case .string(let number): return Int(number).flatMap { $0 > 0 ? $0 : nil }
        default: return nil
        }
    }

    private static func boolean(_ value: Any?) -> Bool? {
        guard let value else { return nil }
        return JSONValue(fromFoundation: value).boolValue
    }
}
