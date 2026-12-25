import Foundation
import PersistenceCore
import NativeAgentShared

// Blueprint: | `OpenRouterModelCatalog.swift` | `OpenRouterModelCatalog`: live-backed membership and controls |

extension ProviderModelInfo {
    public func providerJSON() -> [String: JSONValue] {
        var obj: [String: JSONValue] = [
            "id": .string(id),
            "name": .string(name),
            "context_length": .int(Int64(context_length)),
            "supports_streaming": .bool(supports_streaming),
            "supports_vision": .bool(supports_vision),
            "supports_tools": .bool(supports_tools),
            "supports_json_mode": .bool(supports_json_mode),
        ]
        if let cost_per_1k_in {
            obj["cost_per_1k_in"] = .double(cost_per_1k_in)
        }
        if let cost_per_1k_out {
            obj["cost_per_1k_out"] = .double(cost_per_1k_out)
        }
        obj["default_reasoning_effort"] = default_reasoning_effort.map(JSONValue.string)
        obj["supported_reasoning_efforts"] = supported_reasoning_efforts.map { .array($0.map(JSONValue.string)) }
        obj["supports_fast"] = supports_fast.map(JSONValue.bool)
        obj["controls_note"] = controls_note.map(JSONValue.string)
        return obj
    }
}

public enum OpenRouterModelCatalog {
    public enum CachedModelAvailability: Equatable, Sendable {
        case available
        case unavailable
        case unknown
    }
    public static let endpoint = URL(string: "https://openrouter.ai/api/v1/models?output_modalities=text")

    static let cache = ModelCatalogCache(
        route: "openrouter",
        cachePath: { cachePath(dataRoot: $0) },
        endpoint: endpoint,
        readCache: { try readDecodedCache(dataRoot: $0) },
        credential: .apiKey(providerConfigFile: "openrouter.json"),
        fetchLive: { try await fetchLiveModels(key: $0, session: $1) }
    )

    public static func modelsWithFreshness(
        dataRoot: URL = PersistenceCore.defaultDataRoot(),
        session: URLSession = ProviderHTTP.session,
        refresh: Bool = false
    ) async -> ModelCatalogRead {
        await cache.modelsWithFreshness(dataRoot: dataRoot, session: session, refresh: refresh)
    }

    public static func cachedAvailability(
        of modelID: String,
        dataRoot: URL = PersistenceCore.defaultDataRoot()
    ) -> CachedModelAvailability {
        let decoded: DecodedModelCatalog?
        do { decoded = try cache.currentCache(dataRoot: dataRoot) }
        catch { return .unknown }
        guard let cached = decoded,
              !cached.models.isEmpty else {
            return .unknown
        }
        let wanted = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { return .unavailable }
        if cached.models.contains(where: { $0.id == wanted }) { return .available }
        return cached.isComplete == true ? .unavailable : .unknown
    }

    private static func parseModelsResponse(_ root: [String: Any]?) throws -> ModelCatalogFetch {
        guard let rows = root?["data"] as? [Any] else {
            throw FirstPartyModelDiscovery.ModelListFailure("I couldn't read OpenRouter's model list")
        }
        var complete = responseIsComplete(root)
        var byId: [String: ProviderModelInfo] = [:]
        for item in rows {
            if let row = item as? [String: Any], (row["id"] as? String)?.hasPrefix("~") == true { continue }
            guard let row = item as? [String: Any], let model = parseModel(row) else {
                complete = false
                continue
            }
            byId[model.id] = model
        }
        guard !byId.isEmpty else {
            throw FirstPartyModelDiscovery.ModelListFailure("OpenRouter didn't list any chat models I could use")
        }
        return ModelCatalogFetch(models: sortModels(Array(byId.values)), isComplete: complete)
    }

    private static let continuationKeys = ["next", "next_page", "next_cursor", "cursor"]

    private static let continuationContainerKeys = ["pagination", "links", "meta"]

    static func responseIsComplete(_ root: [String: Any]?) -> Bool {
        guard let root else { return true }
        if envelopeSaysMore(root) { return false }
        for key in continuationContainerKeys {
            if let nested = root[key] as? [String: Any], envelopeSaysMore(nested) {
                return false
            }
        }
        return true
    }

    private static func envelopeSaysMore(_ object: [String: Any]) -> Bool {
        if truthy(object["has_more"]) { return true }
        for key in continuationKeys where truthy(object[key]) { return true }
        return false
    }

    private static func truthy(_ value: Any?) -> Bool {
        guard let value, !(value is NSNull) else { return false }
        if let number = value as? NSNumber { return number.doubleValue != 0 }
        if let text = value as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !trimmed.isEmpty && trimmed != "false" && trimmed != "0" && trimmed != "null"
        }
        if let array = value as? [Any] { return !array.isEmpty }
        if let object = value as? [String: Any] { return !object.isEmpty }
        return true
    }

    private static func fetchLiveModels(
        key: String?,
        session: URLSession
    ) async throws -> ModelCatalogFetch {
        guard let endpoint else { throw URLError(.badURL) }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.timeoutInterval = .infinity
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("NativeAgent", forHTTPHeaderField: "X-Title")
        if let key {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        let code = http.statusCode
        guard (200..<300).contains(code) else {
            throw FirstPartyModelDiscovery.ModelListFailure(ProviderFailure.modelListIssue(code, data: data, provider: "openrouter"))
        }
        let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        return try parseModelsResponse(root)
    }

    private static func parseModel(_ row: [String: Any]) -> ProviderModelInfo? {
        guard let rawID = row["id"] as? String,
              let architecture = row["architecture"] as? [String: Any],
              let inputs = architecture["input_modalities"] as? [String],
              let parameters = row["supported_parameters"] as? [String],
              let context = positiveInt(row["context_length"]) ?? positiveInt((row["top_provider"] as? [String: Any])?["context_length"]),
              let reasoning = reasoningControls(row) else { return nil }
        let id = ProviderRouter.normalizeModelIdStatic(rawID)
        let inputModalities = Set(inputs.map { $0.lowercased() })
        guard !id.isEmpty, inputModalities.contains("text"), modelCanReturnText(architecture) else { return nil }
        let name = (row["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let supportedParameters = Set(parameters.map { $0.lowercased() })
        return ProviderModelInfo(
            id: id,
            name: name.flatMap { $0.isEmpty ? nil : $0 } ?? id,
            context_length: context,
            supports_streaming: true,
            supports_vision: inputModalities.contains("image"),
            supports_tools: supportedParameters.contains("tools"),
            supports_json_mode: supportedParameters.contains("response_format")
                || supportedParameters.contains("structured_outputs"),
            cost_per_1k_in: pricePer1K((row["pricing"] as? [String: Any])?["prompt"]),
            cost_per_1k_out: pricePer1K((row["pricing"] as? [String: Any])?["completion"]),
            default_reasoning_effort: reasoning.defaultEffort,
            supported_reasoning_efforts: reasoning.efforts,
            supports_fast: false
        )
    }

    private static func reasoningControls(_ row: [String: Any]) -> (defaultEffort: String, efforts: [String])? {
        guard let raw = row["reasoning"], !(raw is NSNull) else { return ("default", ["default"]) }
        guard let reasoning = raw as? [String: Any] else { return nil }
        let gatewayEfforts = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]
        let efforts: [String]
        if reasoning["supported_efforts"] is NSNull {
            efforts = gatewayEfforts
        } else if let raw = reasoning["supported_efforts"] {
            guard let declared = raw as? [String], declared.allSatisfy(gatewayEfforts.contains) else { return nil }
            efforts = declared
        } else { efforts = [] }
        if let mandatory = reasoning["mandatory"], !(mandatory is Bool) { return nil }
        let supported = reasoning["mandatory"] as? Bool == true ? efforts.filter { $0 != "none" } : efforts
        let defaultEffort: String
        if let raw = reasoning["default_effort"], !(raw is NSNull) {
            guard let declared = raw as? String, gatewayEfforts.contains(declared),
                  supported.isEmpty || supported.contains(declared) || (declared == "none" && reasoning["mandatory"] as? Bool != true) else { return nil }
            defaultEffort = supported.contains(declared) ? declared : "default"
        } else { defaultEffort = "default" }
        return (defaultEffort, ["default"] + supported)
    }

    private static func modelCanReturnText(_ architecture: [String: Any]) -> Bool {
        if let outputs = architecture["output_modalities"] as? [String], !outputs.isEmpty {
            return outputs.contains { $0.lowercased() == "text" }
        }
        guard let modality = architecture["modality"] as? String else { return false }
        return modality.lowercased().components(separatedBy: "->").last?.split(separator: "+").contains("text") == true
    }

    private static func sortModels(_ models: [ProviderModelInfo]) -> [ProviderModelInfo] {
        models.sorted { lhs, rhs in
            let lKey = providerModelSortKey(lhs)
            let rKey = providerModelSortKey(rhs)
            if lKey.provider != rKey.provider {
                return lKey.provider.localizedCaseInsensitiveCompare(rKey.provider) == .orderedAscending
            }
            if lKey.model != rKey.model {
                return lKey.model.localizedCaseInsensitiveCompare(rKey.model) == .orderedAscending
            }
            if lhs.name != rhs.name {
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
            return lhs.id.localizedCaseInsensitiveCompare(rhs.id) == .orderedAscending
        }
    }

    private static func providerModelSortKey(_ model: ProviderModelInfo) -> (provider: String, model: String) {
        let id = model.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = id.split(separator: "/", maxSplits: 1)
        if let provider = parts.first, let model = parts.dropFirst().first {
            return (provider: String(provider), model: String(model))
        }
        return (provider: id, model: model.name)
    }

    private static func cachePath(dataRoot: URL) -> URL {
        dataRoot
            .appendingPathComponent("providers", isDirectory: true)
            .appendingPathComponent("openrouter-models-cache.json")
    }

    private static let decodedCache = ModelCatalogDecodeCache()

    private static func readDecodedCache(dataRoot: URL) throws -> DecodedModelCatalog? {
        try decodedCache.read(url: cachePath(dataRoot: dataRoot),
            malformed: ProviderRoutingError.configurationFailed("The saved OpenRouter model catalog is malformed. Refresh its models in Providers."),
            decode: decodeCache)
    }

    private static func decodeCache(_ obj: [String: JSONValue]) -> DecodedModelCatalog? {
        guard case .array(let rows)? = obj["models"] else {
            return nil
        }
        let isComplete = obj["complete"]?.boolValue
        let models = rows.compactMap { value -> ProviderModelInfo? in
            guard case .object(let row) = value,
                  let id = row["id"]?.trimmedString,
                  let name = row["name"]?.trimmedString,
                  let context = row["context_length"]?.integerValue.flatMap(Int.init(exactly:)), context >= 0,
                  let streaming = row["supports_streaming"]?.boolValue,
                  let vision = row["supports_vision"]?.boolValue,
                  let tools = row["supports_tools"]?.boolValue,
                  let json = row["supports_json_mode"]?.boolValue else {
                return nil
            }
            let efforts: [String]?
            if let raw = row["supported_reasoning_efforts"] {
                guard case .array(let values) = raw else { return nil }
                let strings = values.compactMap { $0.stringValue }
                guard strings.count == values.count else { return nil }
                efforts = strings
            } else { efforts = nil }
            if let raw = row["default_reasoning_effort"], raw.stringValue == nil { return nil }
            return ProviderModelInfo(
                id: id,
                name: name,
                context_length: context,
                supports_streaming: streaming,
                supports_vision: vision,
                supports_tools: tools,
                supports_json_mode: json,
                cost_per_1k_in: row["cost_per_1k_in"]?.numberValue(coercingStrings: false, finiteOnly: false),
                cost_per_1k_out: row["cost_per_1k_out"]?.numberValue(coercingStrings: false, finiteOnly: false),
                default_reasoning_effort: row["default_reasoning_effort"]?.stringValue,
                supported_reasoning_efforts: efforts,
                supports_fast: row["supports_fast"]?.boolValue
            )
        }
        guard models.count == rows.count else { return nil }
        let fetchedAt = obj["updated_at"]?.stringValue.flatMap { NativeTimestampFormat.parsePlainISO8601($0) }
        let usable = models.filter { $0.context_length > 0 }
        return DecodedModelCatalog(models: sortModels(usable), isComplete: usable.count == models.count ? isComplete : false, fetchedAt: fetchedAt,
                                   credentialBinding: obj["credential_binding"]?.stringValue)
    }

    private static func positiveInt(_ value: Any?) -> Int? {
        guard let value, let number = JSONValue(fromFoundation: value).numberValue(coercingStrings: true, finiteOnly: true),
              number > 0 else { return nil }
        return Int(exactly: number)
    }

    private static func pricePer1K(_ value: Any?) -> Double? {
        guard let value, let rate = JSONValue(fromFoundation: value).numberValue(coercingStrings: true, finiteOnly: true),
              rate >= 0, (rate * 1000).isFinite else { return nil }
        return rate * 1000
    }
}
