import Synchronization
import NativeAgentShared
import NativeAgentCore
import Foundation
import PersistenceCore
import SenseCore
// Blueprint: | `CodexAccountModelCatalog.swift` | One account-checked model list for Codex and ChatGPT, with its availability and version notice |

public struct CodexAccountModelCatalog: Sendable {
    private let cache: Cache?
    let fault: String?

    func providerModels(providerID: String) -> [ProviderModelInfo] {
        let vision = ProviderToolCapability.carriesImages(providerID: providerID)
        return models(providerID: providerID).map {
            ProviderModelInfo(
                id: $0.id,
                name: $0.displayName,
                context_length: $0.contextWindow,
                supports_streaming: true,
                supports_vision: vision && $0.inputModalities?.contains("image") != false,
                supports_tools: true,
                supports_json_mode: true,
                default_reasoning_effort: $0.defaultReasoningEffort,
                supported_reasoning_efforts: $0.supportedReasoningEfforts,
                supports_fast: $0.supportsFast,
                controls_note: $0.minimalClientVersion.flatMap { minimum in
                    let checked = ChatGPTTransport.codexClientVersion
                    guard minimum.compare(checked, options: .numeric) == .orderedDescending else { return nil }
                    return "Newer than this app's ChatGPT wire was checked against (\(checked)); its first turn is the check."
                }
            )
        }
    }

    public struct Model: Equatable, Sendable {
        public let id: String
        public let displayName: String
        public let description: String?
        public let defaultReasoningEffort: String
        public let supportedReasoningEfforts: [String]
        public let ultraEffort: String
        public let supportsFast: Bool
        public let priority: Int
        public let contextWindow: Int
        let minimalClientVersion: String?
        let inputModalities: [String]?
    }

    struct Cache: Decodable {
        var models: [Record]
        var accountID: String?
        var clientVersion: String?
        var fullListRefusal: String?

        enum CodingKeys: String, CodingKey {
            case models
            case accountID = "nativeagent_account_id"
            case clientVersion = "client_version"
            case fullListRefusal = "nativeagent_full_list_refused"
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            models = try fields.decode([Record].self, forKey: .models)
            for record in models {
                guard !record.slug.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw DecodingError.dataCorruptedError(forKey: .models, in: fields, debugDescription: "Account model has an empty slug")
                }
                let efforts = record.supportedReasoningLevels.map(\.effort)
                guard !efforts.isEmpty, efforts.allSatisfy({ !$0.isEmpty }),
                      efforts.contains(record.defaultReasoningLevel) else {
                    throw DecodingError.dataCorruptedError(forKey: .models, in: fields,
                        debugDescription: "Account model \(record.slug) has missing or invalid Think controls")
                }
            }
            accountID = try fields.decodeIfPresent(String.self, forKey: .accountID)
            clientVersion = try fields.decodeIfPresent(String.self, forKey: .clientVersion)
            fullListRefusal = try fields.decodeIfPresent(String.self, forKey: .fullListRefusal)
        }
    }

    private static let decodedByPath = Mutex<[String: (stamp: [FileAttributeKey: Any], cache: Cache?)]>([:])

    static func readCache(at url: URL, preview: Bool = false) -> Cache? {
        let url = url.resolvingSymlinksInPath()
        return decodedByPath.withLock { decodedByPath in
            var attributes: [FileAttributeKey: Any] = [:]
            var cache: Cache?
            var failure: Error?
            do {
                attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                if let entry = decodedByPath[url.path], NSDictionary(dictionary: entry.stamp).isEqual(to: attributes) {
                    return entry.cache
                }
                cache = try JSONDecoder().decode(Cache.self, from: Data(contentsOf: url))
            } catch CocoaError.fileReadNoSuchFile {
                if !preview { decodedByPath.removeValue(forKey: url.path) }
                return nil
            } catch {
                failure = error
            }
            if attributes.isEmpty, let entry = decodedByPath[url.path], entry.stamp.isEmpty {
                return entry.cache
            }
            if !attributes.isEmpty {
                guard let after = try? FileManager.default.attributesOfItem(atPath: url.path),
                      NSDictionary(dictionary: attributes).isEqual(to: after) else {
                    if !preview { decodedByPath.removeValue(forKey: url.path) }
                    return nil
                }
            }
            guard !preview else { return cache }
            if decodedByPath[url.path] == nil, decodedByPath.count >= 64 {
                decodedByPath.remove(at: decodedByPath.startIndex)
            }
            decodedByPath[url.path] = (attributes, cache)
            if let failure {
                nativeLog("[models] the saved list at %@ does not read; it is fetched again and written over: %@", url.path, String(describing: failure))
            }
            return cache
        }
    }

    struct Record: Decodable {
        struct Effort: Decodable { var effort: String }
        struct ServiceTier: Decodable { var id: String }

        var slug: String
        var displayName: String
        var description: String?
        var defaultReasoningLevel: String
        var supportedReasoningLevels: [Effort]
        var additionalSpeedTiers: [String]?
        var serviceTiers: [ServiceTier]?
        var supportedInAPI: Bool?
        var visibility: String?
        var priority: Int?
        var contextWindow: Int?
        var multiAgentReasoningEffort: String?
        var minimalClientVersion: String?
        var inputModalities: [String]?

        enum CodingKeys: String, CodingKey {
            case slug
            case displayName = "display_name"
            case description
            case defaultReasoningLevel = "default_reasoning_level"
            case supportedReasoningLevels = "supported_reasoning_levels"
            case additionalSpeedTiers = "additional_speed_tiers"
            case serviceTiers = "service_tiers"
            case supportedInAPI = "supported_in_api"
            case visibility
            case priority
            case contextWindow = "context_window"
            case multiAgentReasoningEffort = "multi_agent_reasoning_effort"
            case minimalClientVersion = "minimal_client_version"
            case inputModalities = "input_modalities"
        }
    }

    package func models(providerID: String) -> [Model] {
        var byID: [String: Model] = [:]
        let directOAuth = providerID.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() == "openai_oauth_direct"
        if let cache {
            for record in cache.models {
                let id = record.slug.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard record.visibility == nil || record.visibility == "list",
                      !directOAuth || record.supportedInAPI != false else {
                    byID.removeValue(forKey: id)
                    continue
                }
                let efforts = record.supportedReasoningLevels.map(\.effort).filter { REASONING_EFFORT_OPTIONS.contains($0) }
                let hasFastTier = record.additionalSpeedTiers?.contains("fast") == true
                    && record.serviceTiers?.contains(where: { $0.id == "priority" }) == true
                byID[id] = Model(
                    id: id,
                    displayName: record.displayName,
                    description: record.description,
                    defaultReasoningEffort: record.defaultReasoningLevel,
                    supportedReasoningEfforts: efforts,
                    ultraEffort: record.multiAgentReasoningEffort.flatMap { $0 != "ultra" && efforts.contains($0) ? $0 : nil }
                        ?? (efforts.contains("max") ? "max" : efforts.last { $0 != "ultra" } ?? "medium"),
                    supportsFast: hasFastTier,
                    priority: record.priority ?? 1_000,
                    contextWindow: record.contextWindow ?? 0,
                    minimalClientVersion: record.minimalClientVersion,
                    inputModalities: record.inputModalities
                )
            }
        }
        return byID.values.sorted {
            if $0.priority != $1.priority { return $0.priority < $1.priority }
            return $0.id < $1.id
        }
    }

    public static func isAccountBackedProvider(_ providerID: String) -> Bool {
        switch providerID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "codex", "openai_oauth_direct": return true
        default: return false
        }
    }

    package init(dataRoot: URL, environment: [String: String] = ProcessInfo.processInfo.environment, preview: Bool = false) {
        self.init(authURL: Self.authPath(dataRoot: dataRoot, environment: environment), preview: preview)
    }

    init(authURL: URL, preview: Bool) {
        let url = Self.cacheSource(authURL: authURL)
        guard let saved = Self.readCache(at: url, preview: preview) else {
            cache = nil
            do {
                _ = try FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)
                fault = "The saved model catalog at \(url.path) could not be decoded for this ChatGPT account. Refresh its models in Providers."
            } catch CocoaError.fileReadNoSuchFile {
                fault = "This ChatGPT account's model catalog is not available at \(url.path). Refresh its models in Providers before choosing or running a model."
            } catch {
                fault = "Could not inspect this ChatGPT account's model catalog at \(url.path): \(error.localizedDescription). Refresh its models in Providers."
            }
            return
        }
        do {
            if let account = saved.accountID, account != (try ChatGPTTransport.storedAccountID(at: authURL)) {
                cache = nil
                fault = "The model catalog does not belong to this ChatGPT account. Refresh its models in Providers."
                return
            }
        } catch {
            cache = nil
            fault = ProviderFailure.diagnosticDescription(error)
            return
        }
        cache = saved
        fault = nil
    }

    var note: String? {
        guard let cache, let refusal = cache.fullListRefusal else { return fault }
        return "The full ChatGPT model list could not be asked (\(refusal)). This list is for checked version \(cache.clientVersion ?? "unstated")."
    }

    private static func cacheSource(authURL: URL) -> URL {
        authURL.deletingLastPathComponent().appendingPathComponent("models_cache.json")
    }

    public nonisolated static func observationPaths(dataRoot: URL) -> [URL] {
        let auth = authPath(dataRoot: dataRoot, environment: ProcessInfo.processInfo.environment)
        return [auth, cacheSource(authURL: auth), NativeOAuthFlow.openAIAppOwnedAuthPath(dataRoot: dataRoot),
                ChatGPTTransport.preferredAuthPath(dataRoot: dataRoot, source: .sharedCLI)]
    }

    private static func authPath(dataRoot: URL, environment: [String: String]) -> URL {
        ChatGPTTransport.preferredAuthPath(dataRoot: dataRoot, environment: environment)
    }
}
