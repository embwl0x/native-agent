import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `FirstPartyModelDiscovery.swift` | Freshness for account model lists and credential-bound first-party catalog decoding |

public enum FirstPartyModelDiscovery {
    public static let routeIDs = ["anthropic", "anthropic_oauth_direct", "openai", "xai_oauth_direct", "meta", "google", "deepseek"]

    public static let cacheFileNames: [String] = routeIDs.map(cacheFileName)

    public static func isLiveRoute(_ providerID: String) -> Bool { caches[providerID] != nil }

    static func cacheFileName(_ route: String) -> String { "\(route)-models-cache.json" }

    public static func anyLiveList(dataRoot: URL) -> Bool { routeIDs.contains { currentList(route: $0, dataRoot: dataRoot).isLive } }

    private static let caches: [String: ModelCatalogCache] = Dictionary(uniqueKeysWithValues: routeIDs.map { ($0, makeCache($0)) })


    struct RouteList: Sendable {
        let models: [FirstPartyModelDescriptor]
        let note: String?
        var fetched: String?
        let isLive: Bool
        var unrunnable: Set<String> = []

        func row(for pick: String) -> FirstPartyModelDescriptor? {
            let id = pick.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !id.isEmpty else { return nil }
            return models.first { $0.id.lowercased() == id }
                ?? models.lazy.filter { FirstPartyModelDiscovery.sameModel($0.id, id) }.max { $0.id.lowercased() < $1.id.lowercased() }
        }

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
            let info = modelInfo(model, route: route)
            row["offered"] = info.offered.map(JSONValue.bool)
            row["offer_note"] = info.offer_note.map(JSONValue.string)
            return row
        }

        func modelInfo(_ model: FirstPartyModelDescriptor, route: String) -> ProviderModelInfo {
            var info = model.providerModelInfo
            if !isLive {
                info.offered = false
                info.offer_note = "Saved. \(FirstPartyModelDiscovery.providerName(route)) has not listed it yet."
            }
            return info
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
        let read: (credential: String?, catalog: DecodedModelCatalog?, refreshFailure: String?)
        do { read = try cache.boundRead(dataRoot: dataRoot) }
        catch { return shippedFloor("\(name) could not be reached: \(plain(error)). Refresh to try again.") }
        guard read.credential != nil else { return RouteList(models: shipped, note: nil, isLive: false) }
        let failure = read.refreshFailure
        let fetched = read.catalog?.fetchedAt.map { $0.formatted(date: .abbreviated, time: .standard) }
        guard let catalog = read.catalog, catalog.isComplete == true else {
            if let failure { return shippedFloor("\(name) could not be reached: \(failure). Refresh to try again.") }
            guard read.catalog != nil else { return shippedFloor("\(name) has not been asked for its models yet.") }
            let when = fetched.map { " on \($0)" } ?? ""
            return shippedFloor("\(name) answered with an incomplete model list\(when). Refresh to try again.")
        }
        let unrunnable = catalog.unrunnable
        var notes: [String] = []
        if let failure {
            notes.append("Model list refresh for \(name) failed. \(failure). Refresh to try again.")
        }
        if !unrunnable.isEmpty {
            let count = unrunnable.count
            notes.append("\(count) more \(count == 1 ? "model" : "models") from \(name) \(count == 1 ? "is" : "are") not listed because this "
                + "build does not know how to run \(count == 1 ? "it" : "them").")
        }
        return RouteList(models: catalog.descriptors, note: notes.isEmpty ? nil : notes.joined(separator: " "),
                         fetched: fetched.map { "Model list fetched on \($0)." } ?? "Model list fetch time unavailable.",
                         isLive: true, unrunnable: unrunnable)
    }

    static func liveDescriptor(for modelID: String, route: String, dataRoot: URL) -> FirstPartyModelDescriptor? {
        guard isLiveRoute(route) else { return nil }
        let list = currentList(route: route, dataRoot: dataRoot)
        guard list.isLive else { return nil }
        return list.row(for: route == "deepseek" ? FirstPartyModelCatalog.deepSeekModelID(modelID) : modelID)
    }


    private static let accountLists = caches.merging(["openrouter": OpenRouterModelCatalog.cache, "moonshot": MoonshotModelCatalog.cache]) { first, _ in first }

    public static func hasModelList(_ route: String) -> Bool { accountLists[route] != nil }

    public static func refresh(route: String, dataRoot: URL, session: URLSession = ProviderHTTP.session) async -> String? {
        guard let cache = accountLists[route] else { return nil }
        let read = await cache.modelsWithFreshness(dataRoot: dataRoot, session: session, refresh: true)
        guard read.freshness == .unavailable else { return nil }
        return read.failure ?? "the list could not be fetched"
    }

    public static func refreshConnected(dataRoot: URL, refresh: Bool = true, session: URLSession = ProviderHTTP.session) async -> [String] {
        let routes = refresh ? routeIDs.filter { hasCredential($0, dataRoot: dataRoot) } : routeIDs
        let failures = await withTaskGroup(of: String?.self) { group in
            for route in routes {
                group.addTask {
                    let failure: String?
                    if refresh { failure = await Self.refresh(route: route, dataRoot: dataRoot, session: session) }
                    else {
                        do { failure = try caches[route]?.boundRead(dataRoot: dataRoot).refreshFailure }
                        catch { failure = plain(error) }
                    }
                    return failure.map { "\(accountName(route)): \($0)" }
                }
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

    private static let installedAt = Bundle.main.executableURL
        .flatMap { try? $0.resourceValues(forKeys: [.attributeModificationDateKey]).attributeModificationDate } ?? .distantPast

    public static func missingRoutes(dataRoot: URL) -> [String] {
        accountLists.compactMap { route, cache in
            do {
                let read = try cache.boundRead(dataRoot: dataRoot)
                guard read.credential != nil else { return nil }
                guard let catalog = read.catalog, !catalog.models.isEmpty, let modifiedAt = catalog.catalogModifiedAt else { return route }
                if isLiveRoute(route), catalog.isComplete != true { return route }
                return modifiedAt < installedAt || -modifiedAt.timeIntervalSinceNow >= 86_400 ? route : nil
            } catch { return route }
        }
    }

    public static func askingSentence(route: String) -> String { "Asking \(providerName(route)) for its models…" }

    static func catalog(for route: String) -> ModelCatalogCache? { caches[route] }

    private static func hasCredential(_ route: String, dataRoot: URL) -> Bool {
        guard let cache = caches[route] else { return false }
        do { return try cache.savedCredential(dataRoot: dataRoot) != nil }
        catch { return true }
    }


    static func providerName(_ route: String) -> String {
        switch route {
        case "anthropic", "anthropic_oauth_direct": "Anthropic"
        case "openai": "OpenAI"
        case "xai_oauth_direct": "xAI"
        case "meta": "Meta"
        case "google": "Google"
        case "deepseek": "DeepSeek"
        case "moonshot": "Moonshot"
        case "openrouter": "OpenRouter"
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
        if let failure = error as? ModelCatalogCache.FetchFailure { return failure.reason }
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
        case "xai_oauth_direct": URL(string: "https://api.x.ai/v1/language-models")
        case "meta": URL(string: "https://api.meta.ai/v1/models")
        case "deepseek": URL(string: "https://api.deepseek.com/models")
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

    private static func decodeCache(_ root: [String: JSONValue], route: String) -> DecodedModelCatalog? {
        guard let rows = root["models"]?.arrayValue else { return nil }
        var models: [ProviderModelInfo] = []
        var descriptors: [FirstPartyModelDescriptor] = []
        var unrunnable: Set<String> = []
        for row in rows {
            guard let stated = row.objectValue?["provider_stated"]?.objectValue.flatMap(StatedModel.init(json:)) else { return nil }
            let descriptor = resolve(stated, route: route)
            models.append(descriptor.providerModelInfo)
            if descriptor.contextLength > 0 { descriptors.append(descriptor) }
            else { unrunnable.insert(descriptor.id.lowercased()) }
        }
        let fetchedAt = root["updated_at"]?.stringValue.flatMap { NativeTimestampFormat.parsePlainISO8601($0) }
        return DecodedModelCatalog(models: models, isComplete: root["complete"]?.boolValue, fetchedAt: fetchedAt,
                                   credentialBinding: root["credential_binding"]?.stringValue, descriptors: descriptors, unrunnable: unrunnable)
    }
}
