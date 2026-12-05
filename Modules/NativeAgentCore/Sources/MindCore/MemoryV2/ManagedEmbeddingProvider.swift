import Synchronization
import Foundation
import NativeAgentCore
import PersistenceCore
import Observation
import NativeAgentShared
// Blueprint: | `ManagedEmbeddingProvider.swift` | Serving backend selection, model attachment and embedding observation |

/// config/embeddings.json owns backend selection; PrivacyMap excludes it from local backup, export and phone sync.
@Observable
/// Off-disk backup includes config/embeddings.json.
public final class ManagedEmbeddingProvider: EmbeddingProvider {
    public static let coreMLBackend = "coreml-bge"
    public static let mockBackend = "mock"
    public static let failClosedBackend = "fail-closed"
    public static let performanceMode = "performance"

    private struct State {
        var coreMLProvider: CoreMLEmbeddingProvider?
        var lastLoadedAt: Date?
        var lastLoadError: String?
        var loadCount: Int = 0
        var unloadCount: Int = 0
        /// Activity and idle scheduling must not invalidate a cold load.
        var loadGeneration: UInt64 = 0
    }

    private let dataRoot: URL
    private let mock: MockEmbeddingProvider
    private let loadLock = Mutex(())
    private let state = Mutex<State>(State())

    public init(dataRoot: URL, dimensions: Int = 384) {
        self.dataRoot = dataRoot
        self.mock = MockEmbeddingProvider(dimensions: dimensions)
    }

    public var dimensions: Int {
        guard Self.readBackend(dataRoot: dataRoot) != Self.mockBackend else { return mock.dimensions }
        if let loaded = state.withLock({ $0.coreMLProvider?.dimensions }) { return loaded }
        return CoreMLEmbeddingProvider.bundledDimensions
    }

    public var modelId: String {
        let config = Self.readBackend(dataRoot: dataRoot)
        guard config != Self.mockBackend else { return mock.modelId }
        return state.withLock { $0.coreMLProvider?.modelId ?? CoreMLEmbeddingProvider.bundledModelID }
    }

    public var embeddingEpoch: MemoryEmbeddingEpoch {
        get throws {
            let (loaded, generation) = state.withLock { ($0.coreMLProvider, $0.loadGeneration) }
            do {
                let config = try Self.readBackendChecked(dataRoot: dataRoot)
                if config == Self.mockBackend { return mock.embeddingEpoch }
                if let loaded { return loaded.embeddingEpoch }
                return try CoreMLEmbeddingProvider.bundledEmbeddingEpoch(extrasRoot: dataRoot)
            } catch {
                let failure = String(describing: error)
                guard state.withLock({
                    $0.loadGeneration == generation && $0.coreMLProvider == nil && $0.lastLoadError != failure
                }) else { throw error }
                withMutation(keyPath: \.runtimeSnapshot) {
                    state.withLock { state in
                        // A cold probe cannot invalidate a provider loaded while it was reading.
                        guard state.loadGeneration == generation, state.coreMLProvider == nil,
                              state.lastLoadError != failure else { return }
                        state.lastLoadError = failure
                    }
                }
                throw error
            }
        }
    }

    var residentEmbeddingEpoch: MemoryEmbeddingEpoch? {
        get throws {
            let backend = try Self.readBackendChecked(dataRoot: dataRoot)
            if backend == Self.mockBackend { return mock.embeddingEpoch }
            return state.withLock { $0.coreMLProvider?.embeddingEpoch }
        }
    }

    /// CoreML failures throw: synthetic vectors would corrupt semantic retrieval and deduplication. Only explicit config/embeddings.json `mock` selection
    /// permits synthetic vectors; environment variables cannot change failed inference.
    public func embed(_ texts: [String]) async throws -> [[Float]] {
        try await embedWithEpoch(texts).vectors
    }

    /// Residency is independent of whether semantic search is selected.
    @concurrent public func warmUp() async throws {
        let config = try Self.readBackendChecked(dataRoot: dataRoot)
        guard config != Self.mockBackend else { return }
        if state.withLock({ $0.coreMLProvider != nil }) { return }
        let provider = try loadCoreMLProvider(config: config)
        _ = try await provider.embed(["warmup"])
    }

    /// Retain vectors and identity from one provider across suspension; cold or mock state returns nil without loading or taking loadLock.
    @concurrent public func embedIfResidentWithEpoch(_ texts: [String]) async throws -> MemoryEmbeddingBatch? {
        let config = try Self.readBackendChecked(dataRoot: dataRoot)
        guard config != Self.mockBackend, !texts.isEmpty else { return nil }
        guard let provider = state.withLock({ $0.coreMLProvider }) else { return nil }
        return try await provider.embedWithEpoch(texts)
    }

    public func embedWithEpoch(_ texts: [String]) async throws -> MemoryEmbeddingBatch {
        try await embedWithEpoch(texts, asQueries: false)
    }

    /// BGE queries need the trained asymmetric instruction; stored passages do not. Mock queries use ordinary embedding.
    static func queryInstruction(forModel modelID: String) -> String? {
        modelID.lowercased().contains("bge") ? "Represent this sentence for searching relevant passages: " : nil
    }

    public func embedQueriesWithEpoch(_ texts: [String]) async throws -> MemoryEmbeddingBatch {
        try await embedWithEpoch(texts, asQueries: true)
    }

    @concurrent private func embedWithEpoch(_ texts: [String], asQueries: Bool) async throws -> MemoryEmbeddingBatch {
        let provider = try predictionProvider()
        let instruction = asQueries ? Self.queryInstruction(forModel: provider.modelId) : nil
        return try await provider.embedWithEpoch(instruction.map { prefix in texts.map { prefix + $0 } } ?? texts)
    }

    @concurrent public func embedItemsWithEpoch(_ texts: [String]) async throws -> MemoryEmbeddingItemBatch {
        let provider = try predictionProvider()
        return try await provider.embedItemsWithEpoch(texts)
    }

    private func predictionProvider() throws -> any EmbeddingProvider {
        let config = try Self.readBackendChecked(dataRoot: dataRoot)
        guard config != Self.mockBackend else {
            return mock
        }

        let provider: any EmbeddingProvider
        do {
            provider = try loadCoreMLProvider(config: config)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw NSError(
                domain: "NativeAgentMemoryV2",
                code: -100,
                userInfo: [NSLocalizedDescriptionKey:
                    "CoreML memory search model \(CoreMLEmbeddingProvider.bundledModelID) did not load: "
                    + "\(error.localizedDescription)"]
            )
        }
        return provider
    }

    public func snapshot() -> EmbeddingRuntimeSnapshot {
        access(keyPath: \.runtimeSnapshot)
        return runtimeSnapshot
    }

    private var runtimeSnapshot: EmbeddingRuntimeSnapshot {
        let config: String
        let configurationError: String?
        do { config = try Self.readBackendChecked(dataRoot: dataRoot); configurationError = nil }
        catch { config = Self.failClosedBackend; configurationError = error.localizedDescription }
        // Name broken installed models before first inference so status cannot misreport them as missing.
        let installedModelProblem: String?
        let resourcesAvailable: Bool
        do {
            _ = try CoreMLEmbeddingProvider.installedExtrasModel(root: dataRoot)
            installedModelProblem = nil
            resourcesAvailable = true
        } catch {
            installedModelProblem = config == Self.mockBackend ? nil : error.localizedDescription
            resourcesAvailable = false
        }
        return state.withLock { state in
            let loadedProvider = state.coreMLProvider
            let requestedCoreML = config != Self.mockBackend
            let loaded = loadedProvider != nil
            let effectiveBackend: String
            if configurationError != nil {
                effectiveBackend = Self.failClosedBackend
            } else if !requestedCoreML {
                // Synthetic vectors require explicit configuration.
                effectiveBackend = Self.mockBackend
            } else if loaded {
                effectiveBackend = Self.coreMLBackend
            } else if state.lastLoadError == nil && resourcesAvailable {
                effectiveBackend = Self.coreMLBackend
            } else {
                effectiveBackend = Self.failClosedBackend
            }
            let modelId: String = {
                if effectiveBackend == Self.mockBackend { return mock.modelId }
                if let loadedProvider { return loadedProvider.modelId }
                return CoreMLEmbeddingProvider.bundledModelID
            }()
            return EmbeddingRuntimeSnapshot(
                requestedBackend: config,
                effectiveBackend: effectiveBackend,
                mode: Self.performanceMode,
                modelId: modelId,
                dimensions: effectiveBackend == Self.mockBackend
                    ? mock.dimensions : loadedProvider?.dimensions ?? CoreMLEmbeddingProvider.bundledDimensions,
                embeddingEpoch: effectiveBackend == Self.failClosedBackend ? nil : effectiveBackend == Self.mockBackend
                    ? mock.embeddingEpoch.rawValue
                    : loadedProvider?.embeddingEpoch.rawValue,
                coreMLResourcesAvailable: resourcesAvailable,
                coreMLLoaded: loaded,
                modelLoadable: configurationError == nil && resourcesAvailable && state.lastLoadError == nil,
                lastLoadedAt: state.lastLoadedAt.map(NativeTimestampFormat.plainZulu),
                lastLoadError: configurationError ?? state.lastLoadError ?? installedModelProblem,
                loadCount: state.loadCount,
                unloadCount: state.unloadCount
            )
        }
    }

    /// Prepare the requested space while the current selection keeps serving.
    func prepareBackend(enabled: Bool) throws -> any EmbeddingProvider {
        if !enabled { return mock }
        return try loadCoreMLProvider(config: Self.readBackendChecked(dataRoot: dataRoot))
    }

    func setBackend(enabled: Bool) async throws {
        let previous = Self.readBackend(dataRoot: dataRoot)
        try await writeConfigValue(
            path: Self.backendPath(dataRoot: dataRoot),
            key: "backend",
            value: enabled ? Self.coreMLBackend : Self.mockBackend
        )
        if previous != (enabled ? Self.coreMLBackend : Self.mockBackend) {
            withMutation(keyPath: \.runtimeSnapshot) {
                state.withLock { $0.loadGeneration &+= 1 }
            }
        }
    }

    public func release() {
        withMutation(keyPath: \.runtimeSnapshot) {
            state.withLock { state in
                if state.coreMLProvider != nil {
                    state.unloadCount += 1
                }
                state.coreMLProvider = nil
                state.loadGeneration &+= 1
            }
        }
    }

    private func loadCoreMLProvider(config: String) throws -> any EmbeddingProvider {
        // Coalesce cold loads before compiling or allocating a model; keep status and release independent of synchronous loading.
        return try loadLock.withLock { _ in
            let (existing, generation) = try state.withLock { state in
                guard try Self.readBackendChecked(dataRoot: dataRoot) == config else { throw CancellationError() }
                return (state.coreMLProvider, state.loadGeneration)
            }
            if let existing { return existing }
            let provider: CoreMLEmbeddingProvider
            do {
                provider = try CoreMLEmbeddingProvider.bundled(extrasRoot: dataRoot)
            } catch {
                recordLoadFailure(error, generation: generation)
                throw error
            }
            let installed: Result<Bool, Error> = withMutation(keyPath: \.runtimeSnapshot) {
                state.withLock { state in
                    Result {
                        guard state.loadGeneration == generation,
                              try Self.readBackendChecked(dataRoot: dataRoot) == config else { return false }
                        state.coreMLProvider = provider
                        state.lastLoadedAt = Date()
                        state.lastLoadError = nil
                        state.loadCount += 1
                        return true
                    }
                }
            }
            guard try installed.get() else { throw CancellationError() }
            return provider
        }
    }

    private func recordLoadFailure(_ error: Error, generation: UInt64) {
        withMutation(keyPath: \.runtimeSnapshot) {
            state.withLock { state in
                guard state.loadGeneration == generation else { return }
                state.lastLoadError = String(describing: error)
                state.coreMLProvider = nil
            }
        }
    }

    private func writeConfigValue(path: URL, key: String, value: String) async throws {
        try await SwiftNativePersistenceCore.withFileLock(path) {
            try await SwiftNativePersistenceCore.writeJSON(.object([key: .string(value)]), to: path)
        }
    }

    private static func readBackend(dataRoot: URL) -> String {
        do { return try readBackendChecked(dataRoot: dataRoot) }
        catch { return failClosedBackend }
    }

    private static func readBackendChecked(dataRoot: URL) throws -> String {
        let path = backendPath(dataRoot: dataRoot)
        let data: Data
        do { data = try Data(contentsOf: path) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return coreMLBackend }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let backend = object["backend"] as? String,
              [coreMLBackend, mockBackend].contains(backend) else {
            throw MemoryStorageError.databaseUnavailable("""
                \(path.path) must name backend coreml-bge or mock. Repair Embedding Settings before using the memory model.
                """)
        }
        return backend
    }

    private static func backendPath(dataRoot: URL) -> URL {
        dataRoot
            .appendingPathComponent("config", isDirectory: true)
            .appendingPathComponent("embeddings.json")
    }
}
