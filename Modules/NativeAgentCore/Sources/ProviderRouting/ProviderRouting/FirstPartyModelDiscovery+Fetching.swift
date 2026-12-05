import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `FirstPartyModelDiscovery+Fetching.swift` | First-party model endpoint requests, checked decoding and offered-list ordering |

extension FirstPartyModelDiscovery {
    static func fetch(route: String, token: String?, session: URLSession, firstPage: Data? = nil) async throws -> ModelCatalogFetch {
        guard let token, !token.isEmpty else {
            throw ModelListFailure(route.hasSuffix("_oauth_direct") ? "no sign-in is saved" : "no API key is saved")
        }
        let stated: [StatedModel]
        switch route {
        case "anthropic", "anthropic_oauth_direct":
            stated = try await anthropicList(route: route, token: token, session: session, firstPage: firstPage)
        case "google":
            stated = try await googleList(token: token, session: session, firstPage: firstPage)
        case "openai", "xai_oauth_direct", "meta":
            let data: Data
            if let firstPage { data = firstPage } else {
                guard let url = endpoint(route) else { throw URLError(.badURL) }
                data = try await get(url, headers: ["Authorization": "Bearer \(token)", "Accept": "application/json"], route: route,
                                     session: session)
            }
            switch route {
            case "openai": stated = try openAIList(data)
            case "meta": stated = try metaList(data)
            default: stated = try xAIList(data)
            }
        default:
            throw ModelListFailure("this account has no model list to ask for")
        }
        guard !stated.isEmpty else { throw ModelListFailure("\(providerName(route)) listed no chat models this build can run") }
        return fetched(stated, route: route)
    }

    /// Shipped rows keep their declared order, so the first row stays a new account's default; new models follow in the provider's order. Every id
    /// keeps the spelling the provider issued: a saved pick is matched to it as the same model (`RouteList.row(for:)`), never renamed here.
    private static func fetched(_ stated: [StatedModel], route: String) -> ModelCatalogFetch {
        let declared = FirstPartyModelCatalog.models(forProviderID: route).map { $0.id.lowercased() }
        func rank(_ id: String) -> Int {
            declared.firstIndex(of: id.lowercased()) ?? declared.firstIndex { sameModel($0, id) } ?? declared.count
        }
        var seen: Set<String> = []
        let ordered = stated.filter { seen.insert($0.id.lowercased()).inserted }.enumerated().sorted { lhs, rhs in
            let left = rank(lhs.element.id)
            let right = rank(rhs.element.id)
            return left != right ? left < right : lhs.offset < rhs.offset
        }.map { $0.element }
        let descriptors = ordered.map { resolve($0, route: route) }
        var extras: [String: [String: JSONValue]] = [:]
        for (stated, descriptor) in zip(ordered, descriptors) where extras[descriptor.id] == nil {
            extras[descriptor.id] = ["provider_stated": .object(stated.json)]
        }
        return ModelCatalogFetch(models: descriptors.map { $0.providerModelInfo }, isComplete: true, rowExtras: extras)
    }

    private static func get(_ url: URL, headers: [String: String], route: String, session: URLSession) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = .infinity
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else {
            if route == "anthropic_oauth_direct", http.statusCode == 401 || http.statusCode == 403 {
                throw ModelListFailure("your Claude sign-in is not allowed to list models (HTTP \(http.statusCode))")
            }
            throw ModelListFailure("it answered HTTP \(http.statusCode)")
        }
        return data
    }

    /// Anthropic pages its list; a partial list is incomplete, so every page is followed until `has_more` is false.
    private static func anthropicList(route: String, token: String, session: URLSession, firstPage: Data?) async throws -> [StatedModel] {
        let headers = route == "anthropic_oauth_direct"
            ? AnthropicOAuthTransport.apiHeaders(accessToken: token)
            : ["x-api-key": token, "anthropic-version": "2023-06-01", "Accept": "application/json"]
        var models: [StatedModel] = []
        var pending = firstPage
        var cursor: String?
        var cursors: Set<String> = []
        while true {
            let data: Data
            if let page = pending {
                data = page
                pending = nil
            } else {
                guard var components = URLComponents(string: "https://api.anthropic.com/v1/models") else { throw URLError(.badURL) }
                components.queryItems = [URLQueryItem(name: "limit", value: "1000")] + (cursor.map { [URLQueryItem(name: "after_id", value: $0)] } ?? [])
                guard let url = components.url else { throw URLError(.badURL) }
                data = try await get(url, headers: headers, route: route, session: session)
            }
            let page = try anthropicPage(data)
            models += page.rows
            guard let next = page.next else { return models }
            guard cursors.insert(next).inserted else { throw ModelListFailure("Anthropic kept answering with the same page of its list") }
            cursor = next
        }
    }

    private static func anthropicPage(_ data: Data) throws -> (rows: [StatedModel], next: String?) {
        let bad = ModelListFailure("Anthropic's model list was not in the shape this build reads")
        guard let root = try? JSONValue.parse(data).objectValue, let rows = root["data"]?.arrayValue,
              let hasMore = root["has_more"]?.boolValue else { throw bad }
        let models = try rows.map(anthropicModel)
        guard hasMore else { return (models, nil) }
        guard let last = root["last_id"]?.stringValue, !last.isEmpty else {
            throw ModelListFailure("Anthropic said its list goes on but not where")
        }
        return (models, last)
    }

    private static func anthropicModel(_ value: JSONValue) throws -> StatedModel {
        let bad = ModelListFailure("Anthropic listed a model in a shape this build does not read")
        guard let row = value.objectValue, let id = row["id"]?.stringValue, !id.isEmpty else { throw bad }
        if let type = row["type"], type.stringValue != "model" { throw bad }
        var model = StatedModel(id: id)
        model.name = try optionalString(row["display_name"], bad)
        model.line = try optionalString(row["line"], bad)
        model.contextLength = try positiveInt(row["max_input_tokens"], bad)
        model.maxOutputTokens = try positiveInt(row["max_tokens"], bad)
        if let capabilities = row["capabilities"], capabilities != .null {
            guard let stated = capabilities.objectValue else { throw bad }
            if let effort = stated["effort"] {
                guard let levels = effort.objectValue, let supported = levels["supported"]?.boolValue else { throw bad }
                let offered = try ["low", "medium", "high", "xhigh", "max"].filter { try isSupported(levels[$0], bad) }
                model.efforts = supported ? offered : []
            }
            if let thinking = stated["thinking"] {
                guard let object = thinking.objectValue else { throw bad }
                if let types = object["types"] {
                    guard let kinds = types.objectValue else { throw bad }
                    model.adaptiveThinking = try isSupported(kinds["adaptive"], bad)
                }
            }
            if let image = stated["image_input"] { model.vision = try isSupported(image, bad) }
        }
        return model
    }

    // OpenAI's list holds every model the key can call, not only chat ones. A chat model's id starts with `gpt-` or is `chat-latest`, and any id
    // naming image, audio, realtime, tts, transcribe, embedding, moderation or search is not a chat model. This is the one place that rule lives.
    private static let openAINonChatWords = ["image", "audio", "realtime", "tts", "transcribe", "embedding", "moderation", "search"]

    private static func openAIList(_ data: Data) throws -> [StatedModel] {
        try listedIDs(data, provider: "OpenAI").filter { id in
            let lower = id.lowercased()
            return (lower.hasPrefix("gpt-") || lower == "chat-latest") && !openAINonChatWords.contains { lower.contains($0) }
        }.map { StatedModel(id: $0) }
    }

    /// Muse models only; a `-contributor` id needs a separate data-use choice this build does not make.
    private static func metaList(_ data: Data) throws -> [StatedModel] {
        try listedIDs(data, provider: "Meta").filter { id in
            let lower = id.lowercased()
            return lower.hasPrefix("muse-") && !lower.hasSuffix("-contributor")
        }.map { StatedModel(id: $0) }
    }

    private static let googleNonChatWords = ["tts", "live", "image", "audio", "embedding", "transcribe", "robotics", "computer-use", "banana"]

    /// Google's own list states each model's window, output ceiling and whether it thinks; every page is followed.
    private static func googleList(token: String, session: URLSession, firstPage: Data?) async throws -> [StatedModel] {
        let bad = ModelListFailure("Google's model list was not in the shape this build reads")
        var models: [StatedModel] = []
        var pending = firstPage
        var cursor: String?
        var cursors: Set<String> = []
        while true {
            let data: Data
            if let page = pending {
                data = page
                pending = nil
            } else {
                guard let base = endpoint("google"), var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
                    throw URLError(.badURL)
                }
                components.queryItems = (components.queryItems ?? []) + (cursor.map { [URLQueryItem(name: "pageToken", value: $0)] } ?? [])
                guard let url = components.url else { throw URLError(.badURL) }
                data = try await get(url, headers: ["x-goog-api-key": token, "Accept": "application/json"], route: "google", session: session)
            }
            guard let root = try? JSONValue.parse(data).objectValue, let rows = root["models"]?.arrayValue else { throw bad }
            for value in rows {
                guard let row = value.objectValue, let name = row["name"]?.stringValue, !name.isEmpty else { throw bad }
                let id = name.hasPrefix("models/") ? String(name.dropFirst(7)) : name
                let lower = id.lowercased()
                guard lower.hasPrefix("gemini-"), !googleNonChatWords.contains(where: { lower.contains($0) }),
                      row["supportedGenerationMethods"]?.arrayValue?.contains(.string("generateContent")) == true else { continue }
                var model = StatedModel(id: id)
                model.name = try optionalString(row["displayName"], bad)
                model.contextLength = try positiveInt(row["inputTokenLimit"], bad)
                model.maxOutputTokens = try positiveInt(row["outputTokenLimit"], bad)
                model.vision = true
                if row["thinking"]?.boolValue == true { model.efforts = ["low", "medium", "high"] }
                models.append(model)
            }
            guard let next = try optionalString(root["nextPageToken"], bad) else { return models }
            guard cursors.insert(next).inserted else { throw ModelListFailure("Google kept answering with the same page of its list") }
            cursor = next
        }
    }

    private static func listedIDs(_ data: Data, provider: String) throws -> [String] {
        let bad = ModelListFailure("\(provider)'s model list was not in the shape this build reads")
        guard let root = try? JSONValue.parse(data).objectValue, let rows = root["data"]?.arrayValue else { throw bad }
        return try rows.map { row in
            guard let id = row.objectValue?["id"]?.stringValue, !id.isEmpty else { throw bad }
            return id
        }
    }

    /// xAI states effort levels and a default per model; its window when it states one; image input from its modalities.
    private static func xAIList(_ data: Data) throws -> [StatedModel] {
        let bad = ModelListFailure("xAI's model list was not in the shape this build reads")
        guard let root = try? JSONValue.parse(data).objectValue, let rows = root["models"]?.arrayValue else { throw bad }
        return try rows.map { value in
            guard let row = value.objectValue, let id = row["id"]?.stringValue, !id.isEmpty else { throw bad }
            var model = StatedModel(id: id)
            model.contextLength = try positiveInt(row["context_length"], bad)
            if let modalities = row["input_modalities"], modalities != .null {
                guard let list = modalities.arrayValue else { throw bad }
                model.vision = try list.map { guard let word = $0.stringValue else { throw bad }; return word }.contains("image")
            }
            if let capabilities = row["capabilities"], capabilities != .null {
                guard let stated = capabilities.objectValue, let efforts = stated["reasoning_effort"]?.arrayValue else { throw bad }
                model.efforts = try efforts.map { guard let level = $0.stringValue else { throw bad }; return level.lowercased() }
                model.defaultEffort = try optionalString(stated["default_reasoning_effort"], bad)?.lowercased()
            }
            return model
        }
    }

    private static func optionalString(_ value: JSONValue?, _ bad: ModelListFailure) throws -> String? {
        guard let value, value != .null else { return nil }
        guard let text = value.stringValue else { throw bad }
        return text.isEmpty ? nil : text
    }

    /// A stated zero or negative is no statement.
    private static func positiveInt(_ value: JSONValue?, _ bad: ModelListFailure) throws -> Int? {
        guard let value, value != .null else { return nil }
        guard let number = value.exactIntegerValue else { throw bad }
        return number > 0 ? number : nil
    }

    private static func isSupported(_ value: JSONValue?, _ bad: ModelListFailure) throws -> Bool {
        guard let value, value != .null else { return false }
        guard let supported = value.objectValue?["supported"]?.boolValue else { throw bad }
        return supported
    }
}
