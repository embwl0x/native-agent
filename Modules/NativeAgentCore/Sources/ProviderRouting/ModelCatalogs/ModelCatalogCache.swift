import Foundation
import Synchronization
import PersistenceCore
import CryptoKit
import NativeAgentCore
import NativeAgentShared
import SenseCore
// Blueprint: | `ModelCatalogCache.swift` | Credential-bound catalog reads, route-supplied credentials and explicitly refreshed, ordered publication |

public enum ModelCatalogFreshness: String, Sendable, Equatable {
    case live
    case liveIncomplete = "live_incomplete"
    case cached
    case staleAfterFailedRefresh = "stale"
    case unavailable

    public var isLive: Bool { self == .live }
}

func modelCatalogFault(at url: URL, read: Bool, owner: String) -> String? {
    guard !read else { return nil }
    do {
        _ = try FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)
    } catch CocoaError.fileReadNoSuchFile { return nil }
    catch { return "Could not inspect \(owner)'s model catalog at \(url.path): \(error.localizedDescription). Refresh its models in Providers." }
    return "The saved model catalog at \(url.path) could not be decoded for \(owner). Refresh its models in Providers."
}

final class ModelCatalogDecodeCache: Sendable {
    private struct Entry: Sendable {
        let modifiedAt: Date
        let catalog: DecodedModelCatalog
    }

    private let entries = Mutex<[String: Entry]>([:])

    func read(
        url: URL,
        malformed: @autoclosure () -> any Error,
        decode: ([String: JSONValue]) -> DecodedModelCatalog?
    ) throws -> DecodedModelCatalog? {
        let url = url.resolvingSymlinksInPath()
        let key = url.path
        let modifiedAt: Date
        do { modifiedAt = try modificationDate(url) }
        catch CocoaError.fileReadNoSuchFile {
            entries.withLock { $0.removeValue(forKey: key) }
            return nil
        }
        if let cached = entries.withLock({ $0[key] }), cached.modifiedAt == modifiedAt { return cached.catalog }
        guard let root = try JSONValue.parse(Data(contentsOf: url)).objectValue else { throw malformed() }
        let failure = root["refresh_failure"]
        var decoded: DecodedModelCatalog
        if root["models"] == nil, failure != nil {
            decoded = DecodedModelCatalog(models: [], isComplete: nil, fetchedAt: nil, credentialBinding: nil, hasModelList: false)
        } else {
            guard let catalog = decode(root) else { throw malformed() }
            decoded = catalog
        }
        if let failure {
            if let binding = failure.objectValue?["credential_binding"]?.stringValue, !binding.isEmpty,
               let reason = failure.objectValue?["reason"]?.stringValue, !reason.isEmpty {
                decoded.refreshFailure = (binding, reason)
            } else { decoded.hasMalformedRefreshMetadata = true }
        }
        if let stamp = root["catalog_modified_at"] {
            decoded.catalogModifiedAt = stamp.numberValue(coercingStrings: false, finiteOnly: true)
                .map { Date(timeIntervalSinceReferenceDate: $0) }
            if decoded.catalogModifiedAt == nil { decoded.hasMalformedRefreshMetadata = true }
        } else if decoded.hasModelList {
            if failure == nil { decoded.catalogModifiedAt = modifiedAt }
            else { decoded.hasMalformedRefreshMetadata = true }
        }
        guard try modificationDate(url) == modifiedAt else {
            throw ProviderRoutingError.configurationFailed("The model catalog changed while it was being read. Read it again in Providers.")
        }
        entries.withLock { entries in
            if entries[key] == nil, entries.count >= 64 { entries.removeAll(keepingCapacity: true) }
            entries[key] = Entry(modifiedAt: modifiedAt, catalog: decoded)
        }
        return decoded
    }

    private func modificationDate(_ url: URL) throws -> Date {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let modifiedAt = attributes[.modificationDate] as? Date else {
            throw ProviderRoutingError.configurationFailed("The model catalog is not a readable regular file: \(url.path).")
        }
        return modifiedAt
    }
}

public struct ModelCatalogRead: Sendable {
    public let models: [ProviderModelInfo]
    public let freshness: ModelCatalogFreshness
    public var failure: String? = nil
    public var fetchedAt: Date? = nil
    public var remedy: String? = nil

    public var note: String? {
        switch freshness {
        case .unavailable:
            return "Couldn't load models: \(failure ?? "no list has been fetched yet"). \(remedy ?? "Refresh to try again.")"
        case .staleAfterFailedRefresh:
            let when = fetchedAt.map { " from \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""
            return "Couldn't load models: \(failure ?? "the refresh failed"). The saved list\(when) is still used; refresh to update it."
        case .live, .liveIncomplete, .cached:
            return nil
        }
    }
}

public struct ModelCatalogFetch: Sendable {
    public let models: [ProviderModelInfo]
    public let isComplete: Bool
    public let rowExtras: [String: [String: JSONValue]]

    public init(models: [ProviderModelInfo], isComplete: Bool, rowExtras: [String: [String: JSONValue]] = [:]) {
        self.models = models
        self.isComplete = isComplete
        self.rowExtras = rowExtras
    }
}

struct DecodedModelCatalog: Sendable {
    let models: [ProviderModelInfo]
    let isComplete: Bool?
    let fetchedAt: Date?
    let credentialBinding: String?
    var rowExtras: [String: [String: JSONValue]] = [:]
    var hasModelList = true
    var refreshFailure: (binding: String, reason: String)?
    var catalogModifiedAt: Date?
    var hasMalformedRefreshMetadata = false

    func failure(for binding: String) -> String? {
        let reason = refreshFailure?.binding == binding ? refreshFailure?.reason : nil
        guard hasMalformedRefreshMetadata, credentialBinding == binding || !hasModelList else { return reason }
        let issue = "The saved model catalog refresh metadata is malformed."
        return reason.map { "\($0). \(issue)" } ?? issue
    }
}

struct ModelCatalogCredential: Sendable {
    var file: @Sendable (URL) -> URL
    var kind: String
    var current: @Sendable (URL) throws -> String?
    var prepare: @Sendable (URL) async throws -> String?

    static func apiKey(providerConfigFile: String) -> ModelCatalogCredential {
        let file: @Sendable (URL) -> URL = { $0.appendingPathComponent("providers/\(providerConfigFile)") }
        let read: @Sendable (URL) throws -> String? = {
            try LLMCredentialResolver.checkedAPIKey(providerConfigFile: providerConfigFile, dataRoot: $0)
        }
        return ModelCatalogCredential(file: file, kind: "api_key", current: read,
                                      prepare: { root in try CredentialFileLock.withLock(file(root)) { try read(root) } })
    }
}

@globalActor private actor ModelCatalogRefreshActor {
    static let shared = ModelCatalogRefreshActor()
}

struct ModelCatalogCache: Sendable {
    var route: String
    var cachePath: @Sendable (URL) -> URL
    var endpoint: URL?
    var readCache: @Sendable (URL) throws -> DecodedModelCatalog?
    var credential: ModelCatalogCredential
    var fetchLive: @Sendable (String?, URLSession) async throws -> ModelCatalogFetch

    @ModelCatalogRefreshActor private static var refreshOwners: [String: RefreshOwner] = [:]

    @ModelCatalogRefreshActor private final class RefreshOwner {
        let reads = LatestRead()
        var flights: [String: Task<Result<ModelCatalogFetch, FetchFailure>, Never>] = [:]
        var activeReads: Set<UUID> = []

        func probe<Value: Sendable>(
            _ cache: ModelCatalogCache, credential: String, dataRoot: URL,
            load: @Sendable () async throws -> Value,
            decode: @Sendable (Value) async throws -> ModelCatalogFetch?
        ) async throws -> (Value, (any Error)?) {
            let read = UUID()
            activeReads.insert(read)
            defer { activeReads.remove(read) }
            var failure: (any Error)?
            let (value, _) = try await reads.readPublishing({ () async throws -> (value: Value, catalog: ModelCatalogFetch?) in
                let value = try await load()
                do { return (value, try await decode(value)) }
                catch {
                    failure = error
                    return (value, nil)
                }
            }, publishIf: { candidate in
                guard let catalog = candidate.catalog else { return false }
                let (result, published) = cache.commit(.success(catalog), credential: credential, dataRoot: dataRoot)
                if case .failure(let error) = result, !error.superseded { failure = error }
                return published
            })
            return (value, failure)
        }

        func refresh(_ cache: ModelCatalogCache, dataRoot: URL, session: URLSession) async -> Result<ModelCatalogFetch, FetchFailure> {
            let read = UUID()
            activeReads.insert(read)
            defer { activeReads.remove(read) }
            let token: String?
            let credential: String?
            do {
                let before = try cache.savedCredential(dataRoot: dataRoot)
                do { token = try await cache.credential.prepare(dataRoot) }
                catch {
                    return cache.commit(.failure(FetchFailure(error.localizedDescription)), credential: before, dataRoot: dataRoot).result
                }
                credential = try cache.savedCredential(dataRoot: dataRoot)
                guard before == credential else { return .failure(.supersededRefresh) }
            } catch { return .failure(FetchFailure(error.localizedDescription)) }
            let fingerprint = SHA256.hash(data: Data(((credential ?? "") + "\n" + (token ?? "")).utf8)).description
            if let flight = flights[fingerprint] {
                return await flight.value
            }
            let flight = Task<Result<ModelCatalogFetch, FetchFailure>, Never> {
                defer { flights.removeValue(forKey: fingerprint) }
                var committed: Result<ModelCatalogFetch, FetchFailure>?
                let fetched = await reads.readPublishing({
                    await cache.fetch(credential: token, session: session)
                }, publishIf: { fetched in
                    let (result, published) = cache.commit(fetched, credential: credential, dataRoot: dataRoot)
                    committed = result
                    return published
                })
                do {
                    let current = try cache.savedCredential(dataRoot: dataRoot)
                    guard current == credential else { return .failure(FetchFailure.supersededRefresh) }
                } catch { return .failure(FetchFailure(ProviderFailure.diagnosticDescription(error))) }
                return committed ?? fetched
            }
            flights[fingerprint] = flight
            return await withTaskCancellationHandler { await flight.value } onCancel: { flight.cancel() }
        }
    }

    @ModelCatalogRefreshActor private static func refreshOwner(key: String) -> RefreshOwner {
        if let owner = refreshOwners[key] { return owner }
        if refreshOwners.count >= 64, let idle = refreshOwners.first(where: { $0.value.activeReads.isEmpty }) {
            refreshOwners.removeValue(forKey: idle.key)
        }
        let owner = RefreshOwner()
        refreshOwners[key] = owner
        return owner
    }

    private func configPath(_ dataRoot: URL) -> URL {
        credential.file(dataRoot)
    }

    private func credentialBinding(_ saved: String?) -> String {
        saved.map { "\(credential.kind):" + LLMProviderStatusFeed.fingerprint($0) } ?? "unauthenticated"
    }

    func savedCredential(dataRoot: URL) throws -> String? {
        try CredentialFileLock.withLock(configPath(dataRoot)) { try credential.current(dataRoot) }
    }

    private func checkedCache(dataRoot: URL) throws -> (catalog: DecodedModelCatalog?, refreshFailure: String?) {
        try CredentialFileLock.withLock(configPath(dataRoot)) {
            let saved = try credential.current(dataRoot)
            guard let decoded = try readCache(dataRoot) else { return (nil, nil) }
            let binding = credentialBinding(saved)
            let failure = decoded.failure(for: binding)
            guard decoded.hasModelList else { return (nil, failure) }
            guard decoded.credentialBinding == binding else {
                if let failure { return (nil, failure) }
                throw ProviderRoutingError.configurationFailed(
                    "The saved model catalog has no evidence for the current credential. Refresh its models in Providers.")
            }
            return (decoded, failure)
        }
    }

    func boundRead(dataRoot: URL) throws -> (credential: String?, catalog: DecodedModelCatalog?, refreshFailure: String?) {
        try CredentialFileLock.withLock(configPath(dataRoot)) {
            guard let saved = try credential.current(dataRoot) else { return (nil, nil, nil) }
            guard let decoded = try readCache(dataRoot) else { return (saved, nil, nil) }
            let binding = credentialBinding(saved)
            let catalog = decoded.hasModelList && decoded.credentialBinding == binding ? decoded : nil
            return (saved, catalog, decoded.failure(for: binding))
        }
    }

    func currentCache(dataRoot: URL) throws -> DecodedModelCatalog? {
        try checkedCache(dataRoot: dataRoot).catalog
    }

    func currentModels(dataRoot: URL) -> [ProviderModelInfo]? {
        try? currentCache(dataRoot: dataRoot)?.models
    }

    private func ownerKey(_ dataRoot: URL) -> String {
        cachePath(dataRoot).standardizedFileURL.path
    }

    func modelsWithFreshness(
        dataRoot: URL,
        session: URLSession,
        refresh: Bool
    ) async -> ModelCatalogRead {
        let read: (catalog: DecodedModelCatalog?, refreshFailure: String?)
        let cacheFailure: String?
        do {
            read = try checkedCache(dataRoot: dataRoot)
            cacheFailure = nil
        } catch {
            read = (nil, nil)
            cacheFailure = error.localizedDescription
        }
        let fetchedAt = read.catalog?.fetchedAt
        if !refresh {
            if let cacheFailure { return ModelCatalogRead(models: [], freshness: .unavailable, failure: cacheFailure, fetchedAt: fetchedAt) }
            let refreshFailure = read.refreshFailure
            guard let decoded = read.catalog else { return ModelCatalogRead(models: [], freshness: .unavailable, failure: refreshFailure) }
            return ModelCatalogRead(models: decoded.models, freshness: refreshFailure == nil ? .cached : .staleAfterFailedRefresh,
                failure: refreshFailure, fetchedAt: fetchedAt)
        }
        switch await self.refresh(dataRoot: dataRoot, session: session) {
        case .success(let live):
            return ModelCatalogRead(
                models: live.models,
                freshness: live.isComplete ? .live : .liveIncomplete)
        case .failure(let failure):
            return ModelCatalogRead(
                models: [], freshness: .unavailable,
                failure: failure.reason, fetchedAt: fetchedAt)
        }
    }

    @ModelCatalogRefreshActor private func refresh(dataRoot: URL, session: URLSession) async -> Result<ModelCatalogFetch, FetchFailure> {
        await Self.refreshOwner(key: ownerKey(dataRoot)).refresh(self, dataRoot: dataRoot, session: session)
    }

    @ModelCatalogRefreshActor func probe<Value: Sendable>(
        credential: String, dataRoot: URL,
        load: @Sendable () async throws -> Value,
        decode: @Sendable (Value) async throws -> ModelCatalogFetch?
    ) async throws -> (Value, (any Error)?) {
        try await Self.refreshOwner(key: ownerKey(dataRoot)).probe(self, credential: credential, dataRoot: dataRoot, load: load, decode: decode)
    }

    private func fetch(credential: String?, session: URLSession) async -> Result<ModelCatalogFetch, FetchFailure> {
        let result: Result<ModelCatalogFetch, FetchFailure>
        do {
            let fetched = try await fetchLive(credential, session)
            result = .success(fetched)
        } catch LLMError.notConfigured {
            result = .failure(FetchFailure("no API key is saved for this provider"))
        } catch ProviderRoutingError.invalidResponse(let status) {
            result = .failure(FetchFailure("the provider answered HTTP \(status)"))
        } catch {
            result = .failure(FetchFailure(error.localizedDescription))
        }
        return result
    }

    private func commit(
        _ result: Result<ModelCatalogFetch, FetchFailure>, credential: String?, dataRoot: URL
    ) -> (result: Result<ModelCatalogFetch, FetchFailure>, published: Bool) {
        do {
            return try CredentialFileLock.withLock(configPath(dataRoot)) {
                let current = try self.credential.current(dataRoot)
                guard current == credential else { return (.failure(.supersededRefresh), false) }
                switch result {
                case .success(let fetched):
                    var previous: DecodedModelCatalog?
                    if route != "openrouter", fetched.isComplete, credential != nil {
                        do { previous = try readCache(dataRoot) }
                        catch { nativeLog("Previous %@ model catalog could not be read: %@", route, ProviderFailure.diagnosticDescription(error)) }
                    }
                    do {
                        try writeCache(fetched.models, dataRoot: dataRoot, credential: credential, isComplete: fetched.isComplete,
                                       rowExtras: fetched.rowExtras)
                    }
                    catch { return (.failure(FetchFailure("Could not save \(cachePath(dataRoot).path): \(error.localizedDescription)")), true) }
                    if let previous, previous.isComplete == true, previous.credentialBinding == credentialBinding(current) {
                        var known = Set(previous.models.map { $0.id.lowercased() })
                        let provider = FirstPartyModelDiscovery.providerName(route)
                        let account = self.credential.kind == "api_key" ? "API key" : "sign-in"
                        for model in fetched.models where known.insert(model.id.lowercased()).inserted {
                            Attention.post(Happening(.world, subject: "providers:\(route)", door: "providers",
                                words: "\(provider) lists a new model for your \(account): \(model.name)",
                                once: "model:\(route):\(model.id.lowercased())"), dataRoot: dataRoot)
                        }
                    }
                case .failure(let failure):
                    do { try saveRefreshFailure(failure.reason, binding: credentialBinding(current), dataRoot: dataRoot) }
                    catch {
                        return (.failure(FetchFailure("\(failure.reason). Could not save the refresh failure: \(error.localizedDescription)")), true)
                    }
                }
                return (result, true)
            }
        } catch {
            return (.failure(FetchFailure(error.localizedDescription)), false)
        }
    }

    private func saveRefreshFailure(_ reason: String, binding: String, dataRoot: URL) throws {
        let path = cachePath(dataRoot)
        var payload: [String: JSONValue] = ["schema_version": .int(1)]
        if let previous = try readCache(dataRoot) {
            guard let root = try JSONValue.parse(Data(contentsOf: path)).objectValue,
                  root["credential_binding"]?.stringValue == previous.credentialBinding else {
                throw ProviderRoutingError.configurationFailed("The saved model catalog changed before the refresh failure could be saved.")
            }
            payload = root
            if let modifiedAt = previous.catalogModifiedAt {
                payload["catalog_modified_at"] = .double(modifiedAt.timeIntervalSinceReferenceDate)
            }
        }
        payload["refresh_failure"] = .object(["credential_binding": .string(binding), "reason": .string(reason)])
        try DurableFiles.writeDataAtomicDurable(JSONValue.object(payload).serializedData(pretty: true), to: path)
    }

    struct FetchFailure: Error {
        let reason: String
        var superseded = false
        init(_ reason: String) { self.reason = reason }
        static var supersededRefresh: FetchFailure {
            var failure = FetchFailure("The model refresh was superseded by a newer request or changed credentials.")
            failure.superseded = true
            return failure
        }
    }

    func writeCache(
        _ models: [ProviderModelInfo],
        dataRoot: URL,
        credential: String?,
        isComplete: Bool = true,
        rowExtras: [String: [String: JSONValue]] = [:]
    ) throws {
        let path = cachePath(dataRoot)
        guard let endpoint else { throw URLError(.badURL) }
        let payload: JSONValue = .object([
            "schema_version": .int(1),
            "updated_at": .string(ISO8601DateFormatter().string(from: Date())),
            "source": .string(endpoint.absoluteString),
            "credential_binding": .string(credentialBinding(credential)),
            "complete": .bool(isComplete),
            "models": .array(models.map { row in
                .object(row.providerJSON().merging(rowExtras[row.id] ?? [:]) { _, extra in extra })
            }),
        ])
        try DurableFiles.writeDataAtomicDurable(payload.serializedData(pretty: true), to: path)
    }
}
