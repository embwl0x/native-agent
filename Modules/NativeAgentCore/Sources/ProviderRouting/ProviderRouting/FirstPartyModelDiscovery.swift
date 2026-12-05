import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `FirstPartyModelDiscovery.swift` | Credential-bound first-party model list publication, freshness and cache decoding |

public enum FirstPartyModelDiscovery {
    /// Routes whose providers can be asked for their list. OpenRouter and Moonshot keep their own catalogs; Kimi Code has no list endpoint.
    public static let routeIDs = ["anthropic", "anthropic_oauth_direct", "openai", "xai_oauth_direct", "meta", "google"]

    /// Cache files beside the provider configurations: never read as a configuration, never removed with one.
    public static let cacheFileNames: [String] = routeIDs.map(cacheFileName)

    public static func isLiveRoute(_ providerID: String) -> Bool { caches[providerID] != nil }

    static func cacheFileName(_ route: String) -> String { "\(route)-models-cache.json" }

    public static func anyLiveList(dataRoot: URL) -> Bool { routeIDs.contains { currentList(route: $0, dataRoot: dataRoot).isLive } }

    private static let caches: [String: ModelCatalogCache] = Dictionary(uniqueKeysWithValues: routeIDs.map { ($0, makeCache($0)) })


    struct RouteList: Sendable {
        let models: [FirstPartyModelDescriptor]
        let note: String?
        let isLive: Bool
        var unrunnable: Set<String> = []

        func row(for pick: String) -> FirstPartyModelDescriptor? {
            let id = pick.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !id.isEmpty else { return nil }
            return models.first { $0.id.lowercased() == id }
                ?? models.filter { FirstPartyModelDiscovery.sameModel($0.id, id) }.max { $0.id.lowercased() < $1.id.lowercased() }
        }

        /// The list the user picks from: a model appears once. One listed under its plain id and a dated id is one row under the plain id; the
        /// dated row stays only when it is a saved choice, so the selection is visible and exact. Two dates with no plain id are two rows, as the
        /// provider says. `models` keeps every spelling, so membership, contracts and dispatch are unchanged.
        func choices(keeping saved: Set<String>) -> [FirstPartyModelDescriptor] {
            let listed = Set(models.map { $0.id.lowercased() })
            let kept = Set(saved.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
            return models.filter { row in
                let id = row.id.lowercased()
                guard let plain = FirstPartyModelDiscovery.undated(id), listed.contains(plain) else { return true }
                return kept.contains(id)
            }
        }

        func rows(keeping saved: Set<String>, route: String) -> [[String: JSONValue]] {
            choices(keeping: saved).map { rowJSON($0, route: route) }
        }

        func rowJSON(_ model: FirstPartyModelDescriptor, route: String) -> [String: JSONValue] {
            var row = model.providerJSON()
            if !isLive {
                row["offered"] = .bool(false)
                row["offer_note"] = .string("Saved. \(FirstPartyModelDiscovery.providerName(route)) has not listed it yet.")
            }
            return row
        }
    }

    static func sameModel(_ lhs: String, _ rhs: String) -> Bool {
        let left = lhs.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let right = rhs.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return left == right || undated(left) == right || undated(right) == left
    }

    static func currentList(route: String, dataRoot: URL) -> RouteList {
        let shipped = FirstPartyModelCatalog.models(forProviderID: route)
        guard let cache = caches[route] else { return RouteList(models: shipped, note: nil, isLive: false) }
        let name = providerName(route)
        func shippedFloor(_ why: String) -> RouteList { RouteList(models: shipped, note: why, isLive: false) }
        let read: (credential: String?, catalog: DecodedModelCatalog?)
        do { read = try cache.boundRead(dataRoot: dataRoot) }
        catch { return shippedFloor("\(name) could not be reached: \(plain(error)). Refresh to try again.") }
        guard read.credential != nil else { return RouteList(models: shipped, note: nil, isLive: false) }
        let failure = cache.lastFailureReason(dataRoot: dataRoot)
        guard let catalog = read.catalog, catalog.isComplete == true else {
            if let failure { return shippedFloor("\(name) could not be reached: \(failure). Refresh to try again.") }
            guard read.catalog != nil else { return shippedFloor("\(name) has not been asked for its models yet.") }
            return shippedFloor("\(name) answered with an incomplete list. Refresh to try again.")
        }
        var models: [FirstPartyModelDescriptor] = []
        var unrunnable: Set<String> = []
        for row in catalog.models {
            guard let stated = catalog.rowExtras[row.id]?["provider_stated"]?.objectValue.flatMap(StatedModel.init(json:)) else { continue }
            let model = resolve(stated, route: route)
            // A window this build cannot know would admit requests the provider must refuse: such a model is not offered.
            if model.contextLength > 0 { models.append(model) } else { unrunnable.insert(model.id.lowercased()) }
        }
        var notes: [String] = []
        if let failure {
            let when = catalog.fetchedAt.map { " from \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""
            notes.append("\(name) could not be asked: \(failure). This is its list\(when); refresh to try again.")
        }
        if !unrunnable.isEmpty {
            let count = unrunnable.count
            notes.append("\(count) more \(count == 1 ? "model" : "models") from \(name) \(count == 1 ? "is" : "are") not listed because this "
                + "build does not know how to run \(count == 1 ? "it" : "them").")
        }
        return RouteList(models: models, note: notes.isEmpty ? nil : notes.joined(separator: " "), isLive: true, unrunnable: unrunnable)
    }

    static func liveDescriptor(for modelID: String, route: String, dataRoot: URL) -> FirstPartyModelDescriptor? {
        guard isLiveRoute(route) else { return nil }
        let list = currentList(route: route, dataRoot: dataRoot)
        guard list.isLive else { return nil }
        return list.row(for: modelID)
    }


    public static func refresh(route: String, dataRoot: URL, session: URLSession = ProviderHTTP.session) async -> String? {
        guard let cache = caches[route] else { return nil }
        let read = await cache.modelsWithFreshness(dataRoot: dataRoot, session: session, refresh: true)
        guard read.freshness == .unavailable else { return nil }
        return read.failure ?? "the list could not be fetched"
    }

    public static func refreshConnected(dataRoot: URL, session: URLSession = ProviderHTTP.session) async -> [String] {
        let connected = routeIDs.filter { hasCredential($0, dataRoot: dataRoot) }
        let failures = await withTaskGroup(of: String?.self) { group in
            for route in connected {
                group.addTask { await refresh(route: route, dataRoot: dataRoot, session: session).map { "\(accountName(route)): \($0)" } }
            }
            var collected: [String] = []
            for await failure in group { if let failure { collected.append(failure) } }
            return collected
        }
        return failures.sorted()
    }

    @concurrent public nonisolated static func fetchMissing(dataRoot: URL, routes: [String]? = nil,
                                                          session: URLSession = ProviderHTTP.session) async -> Bool {
        let missing = missingRoutes(dataRoot: dataRoot).filter { routes?.contains($0) ?? true }
        await withTaskGroup(of: Void.self) { group in
            for route in missing { group.addTask { _ = await refresh(route: route, dataRoot: dataRoot, session: session) } }
        }
        return !missing.isEmpty
    }

    /// Connected routes with no complete list under a day old for their current credential: what `fetchMissing` asks. Synchronous and network-free.
    public static func missingRoutes(dataRoot: URL) -> [String] {
        routeIDs.filter { route in
            guard let cache = caches[route] else { return false }
            do {
                let read = try cache.boundRead(dataRoot: dataRoot)
                guard read.credential != nil else { return false }
                guard read.catalog?.isComplete == true else { return true }
                let saved = try FileManager.default.attributesOfItem(atPath: cache.cachePath(dataRoot).path)[.modificationDate] as? Date
                return saved.map { -$0.timeIntervalSinceNow >= 86_400 } != false
            } catch { return true }
        }
    }

    public static func askingSentence(route: String) -> String { "Asking \(providerName(route)) for its models…" }

    /// A connection check already fetched the list's first page with this key: finish the list and publish it through the same owner. Nil when it
    /// was saved or a newer credential superseded it; otherwise why not.
    static func publishChecked(route: String, firstPage: Data, key: String, dataRoot: URL,
                               session: URLSession = ProviderHTTP.session) async -> String? {
        guard let cache = caches[route] else { return nil }
        do {
            let fetched = try await fetch(route: route, token: key, session: session, firstPage: firstPage)
            switch await cache.publish(fetched, credential: key, dataRoot: dataRoot) {
            case .success: return nil
            case .failure(let failure): return failure.superseded ? nil : failure.reason
            }
        } catch { return plain(error) }
    }

    private static func hasCredential(_ route: String, dataRoot: URL) -> Bool {
        guard let cache = caches[route] else { return false }
        do { return try cache.savedCredential(dataRoot: dataRoot) != nil }
        catch { return true } // An unreadable credential is asked anyway, so its failure is reported.
    }


    static func providerName(_ route: String) -> String {
        switch route {
        case "anthropic", "anthropic_oauth_direct": "Anthropic"
        case "openai": "OpenAI"
        case "xai_oauth_direct": "xAI"
        case "meta": "Meta"
        case "google": "Google"
        case "moonshot": "Moonshot"
        default: "The provider"
        }
    }

    private static func accountName(_ route: String) -> String {
        switch route {
        case "anthropic": "Anthropic (API key)"
        case "anthropic_oauth_direct": "Your Claude sign-in"
        default: providerName(route)
        }
    }

    static func plain(_ error: Error) -> String {
        if let failure = error as? ModelListFailure { return failure.reason }
        if case .configurationFailed(let message)? = error as? ProviderRoutingError { return message }
        return error.localizedDescription
    }

    struct ModelListFailure: LocalizedError, Sendable {
        let reason: String
        init(_ reason: String) { self.reason = reason }
        var errorDescription: String? { reason }
    }


    static func endpoint(_ route: String) -> URL? {
        switch route {
        case "anthropic", "anthropic_oauth_direct": URL(string: "https://api.anthropic.com/v1/models")
        case "openai": URL(string: "https://api.openai.com/v1/models")
        // Language models only: the general list also carries image and video models.
        case "xai_oauth_direct": URL(string: "https://api.x.ai/v1/language-models")
        case "meta": URL(string: "https://api.meta.ai/v1/models")
        case "google": URL(string: "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1000")
        default: nil
        }
    }

    private static func makeCache(_ route: String) -> ModelCatalogCache {
        ModelCatalogCache(
            route: route,
            cachePath: { $0.appendingPathComponent("providers/\(cacheFileName(route))") },
            endpoint: endpoint(route),
            readCache: { try readDecodedCache(route: route, dataRoot: $0) },
            credential: credential(route),
            fetchLive: { token, session in try await fetch(route: route, token: token, session: session) }
        )
    }

    /// API keys bind by the key; a sign-in binds by its account identity, so renewing its access token keeps its list.
    private static func credential(_ route: String) -> ModelCatalogCredential {
        switch route {
        case "anthropic_oauth_direct":
            let file: @Sendable (URL) -> URL = { $0.appendingPathComponent("providers/anthropic_oauth_direct.json") }
            return ModelCatalogCredential(
                file: file, kind: "sign_in",
                current: { try signInIdentity(at: file($0), provider: "anthropic_oauth_direct") },
                prepare: { root in
                    guard try signInIdentity(at: file(root), provider: "anthropic_oauth_direct") != nil else { return nil }
                    return try await AnthropicOAuthTransport(authPathOverride: file(root)).ensureFreshAccessToken()
                })
        case "xai_oauth_direct":
            let file: @Sendable (URL) -> URL = { XAIOAuthTransport.tokenPath(dataRoot: $0) }
            return ModelCatalogCredential(
                file: file, kind: "sign_in",
                current: { try signInIdentity(at: file($0), provider: "xai_oauth_direct") },
                prepare: { root in
                    guard try signInIdentity(at: file(root), provider: "xai_oauth_direct") != nil else { return nil }
                    return try await XAIOAuthTransport(tokenPathOverride: file(root)).ensureFreshAccessToken()
                })
        default:
            return .apiKey(providerConfigFile: "\(route).json")
        }
    }

    /// Reads only the saved metadata, never the Keychain: the sign-in's bound account, else a setup token, else the xAI token reference.
    private static func signInIdentity(at path: URL, provider: String) throws -> String? {
        let object = try ProviderStateValidation.credentialMetadata(at: path)
        let tokens = OAuthRefreshBinding.tokenSet(object, provider: provider)
        return OAuthRefreshBinding.string(tokens["oauth_account_identity"])
            ?? OAuthRefreshBinding.string(tokens["access_token"])
            ?? OAuthRefreshBinding.string(object[XAIOAuthCredentialStore.referenceField])
    }

    private static let decodedCache = ModelCatalogDecodeCache()

    private static func readDecodedCache(route: String, dataRoot: URL) throws -> DecodedModelCatalog? {
        try decodedCache.read(
            url: dataRoot.appendingPathComponent("providers/\(cacheFileName(route))"),
            malformed: ModelListFailure("the saved \(providerName(route)) model list could not be read")
        ) { decodeCache($0, route: route) }
    }

    /// Controls are resolved again from what the provider stated, never trusted from the saved row.
    private static func decodeCache(_ data: Data, route: String) -> DecodedModelCatalog? {
        guard let root = try? JSONValue.parse(data).objectValue, let rows = root["models"]?.arrayValue else { return nil }
        var models: [ProviderModelInfo] = []
        var extras: [String: [String: JSONValue]] = [:]
        for row in rows {
            guard let stated = row.objectValue?["provider_stated"]?.objectValue.flatMap(StatedModel.init(json:)) else { return nil }
            let descriptor = resolve(stated, route: route)
            models.append(descriptor.providerModelInfo)
            extras[descriptor.id] = ["provider_stated": .object(stated.json)]
        }
        let fetchedAt = root["updated_at"]?.stringValue.flatMap { ISO8601DateFormatter().date(from: $0) }
        return DecodedModelCatalog(models: models, isComplete: root["complete"]?.boolValue, fetchedAt: fetchedAt,
                                   credentialBinding: root["credential_binding"]?.stringValue, rowExtras: extras)
    }
}
