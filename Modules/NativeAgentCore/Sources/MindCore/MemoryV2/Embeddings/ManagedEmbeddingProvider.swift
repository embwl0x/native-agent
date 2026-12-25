import Synchronization
import Foundation
import NativeAgentCore
import PersistenceCore
import Observation
import NativeAgentShared
// Blueprint: | `ManagedEmbeddingProvider.swift` | Serving backend selection, one shared activation probe per load and notification after verified attachment |

@Observable
public final class ManagedEmbeddingProvider: EmbeddingProvider {
    public static let coreMLBackend = "coreml-bge"
    public static let mockBackend = "mock"
    public static let failClosedBackend = "fail-closed"
    public static let performanceMode = "performance"

    private struct Activation: Sendable {
        let provider: CoreMLEmbeddingProvider
        let probe: MemoryEmbeddingBatch
    }

    private struct State {
        var load: Task<Activation, Error>?
        var coreMLProvider: CoreMLEmbeddingProvider?
        var lastLoadedAt: Date?
        var lastLoadError: String?
        var loadCount: Int = 0
        var unloadCount: Int = 0
        var loadGeneration: UInt64 = 0

        mutating func invalidateLoad() {
            loadGeneration &+= 1
            load?.cancel()
            load = nil
            if coreMLProvider != nil { unloadCount += 1 }
            coreMLProvider = nil
        }
    }

    private let dataRoot: URL
    private let mock: MockEmbeddingProvider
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

    public func embed(_ texts: [String]) async throws -> [[Float]] {
        try await embedWithEpoch(texts).vectors
    }

    @concurrent public func warmUp() async throws {
        let config = try Self.readBackendChecked(dataRoot: dataRoot)
        guard config != Self.mockBackend, !state.withLock({ $0.coreMLProvider != nil }) else { return }
        _ = try await loadCoreMLProvider(config: config)
    }

    @concurrent func activationProbe(fresh: Bool) async throws -> MemoryEmbeddingBatch {
        let config = try Self.readBackendChecked(dataRoot: dataRoot)
        let texts = [MemoryEmbeddingEpoch.activationProbeText]
        if config == Self.mockBackend { return try await mock.embedWithEpoch(texts) }
        if fresh, let provider = state.withLock({ $0.coreMLProvider }) {
            return try await provider.embedWithEpoch(texts)
        }
        return try await loadCoreMLProvider(config: config).probe
    }

    @concurrent public func embedIfResidentWithEpoch(_ texts: [String]) async throws -> MemoryEmbeddingBatch? {
        let config = try Self.readBackendChecked(dataRoot: dataRoot)
        guard config != Self.mockBackend, !texts.isEmpty else { return nil }
        guard let provider = state.withLock({ $0.coreMLProvider }) else { return nil }
        let sliceSize = 8
        var vectors: [[Float]] = []
        vectors.reserveCapacity(texts.count)
        for start in stride(from: 0, to: texts.count, by: sliceSize) {
            try Task.checkCancellation()
            vectors += try await provider.embed(Array(texts[start...].prefix(sliceSize)))
        }
        return MemoryEmbeddingBatch(epoch: provider.embeddingEpoch, vectors: vectors)
    }

    public func embedWithEpoch(_ texts: [String]) async throws -> MemoryEmbeddingBatch {
        try await embedWithEpoch(texts, asQueries: false)
    }

    public func passages(of text: String) -> MemoryPassageSplit? {
        state.withLock { $0.coreMLProvider }?.passages(of: text)
    }

    public func queryPassages(of text: String) -> [String] {
        guard let provider = state.withLock({ $0.coreMLProvider }) else { return [text] }
        let instruction = Self.queryInstruction(forModel: provider.modelId) ?? ""
        let passages = provider.passages(of: text, behind: instruction)
            .map { text[$0].trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return passages.isEmpty ? [text] : passages
    }

    static func queryInstruction(forModel modelID: String) -> String? {
        modelID.lowercased().contains("bge") ? "Represent this sentence for searching relevant passages: " : nil
    }

    public func embedQueriesWithEpoch(_ texts: [String]) async throws -> MemoryEmbeddingBatch {
        try await embedWithEpoch(texts, asQueries: true)
    }

    @concurrent private func embedWithEpoch(_ texts: [String], asQueries: Bool) async throws -> MemoryEmbeddingBatch {
        let provider = try await predictionProvider()
        let instruction = asQueries ? Self.queryInstruction(forModel: provider.modelId) : nil
        return try await provider.embedWithEpoch(instruction.map { prefix in texts.map { prefix + $0 } } ?? texts)
    }

    private func predictionProvider() async throws -> any EmbeddingProvider {
        let config = try Self.readBackendChecked(dataRoot: dataRoot)
        guard config != Self.mockBackend else {
            return mock
        }

        let provider: any EmbeddingProvider
        do {
            provider = try await loadCoreMLProvider(config: config).provider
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

    func prepareBackend(enabled: Bool) async throws -> (provider: any EmbeddingProvider, probe: MemoryEmbeddingBatch?) {
        if !enabled { return (mock, nil) }
        let active = try await loadCoreMLProvider(config: Self.readBackendChecked(dataRoot: dataRoot))
        return (active.provider, active.probe)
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
                state.withLock { state in
                    if state.coreMLProvider == nil { state.invalidateLoad() }
                }
            }
        }
    }

    public func release() {
        withMutation(keyPath: \.runtimeSnapshot) {
            state.withLock { $0.invalidateLoad() }
        }
    }

    private func loadCoreMLProvider(config: String) async throws -> Activation {
        try Task.checkCancellation()
        let load = try state.withLock { state -> Task<Activation, Error> in
            guard try Self.readBackendChecked(dataRoot: dataRoot) == config else { throw CancellationError() }
            if let load = state.load { return load }
            let generation = state.loadGeneration
            let load = Task.detached { try await self.activate(config: config, generation: generation) }
            state.load = load
            return load
        }
        let active = try await load.value
        try Task.checkCancellation()
        guard state.withLock({ $0.coreMLProvider === active.provider }) else { throw CancellationError() }
        return active
    }

    private func activate(config: String, generation: UInt64) async throws -> Activation {
        do {
            try Task.checkCancellation()
            let provider = try CoreMLEmbeddingProvider.bundled(extrasRoot: dataRoot)
            try Task.checkCancellation()
            let probe = try await provider.embedWithEpoch([MemoryEmbeddingEpoch.activationProbeText])
            guard probe.vectors.count == 1, let vector = probe.vectors.first else {
                throw MemoryV2Error.underlying("The memory search model did not return its activation probe vector.")
            }
            try VectorMath.requireUsable(vector, dimensions: provider.dimensions)
            let installed: Result<Void, Error> = withMutation(keyPath: \.runtimeSnapshot) {
                state.withLock { state in
                    Result {
                        guard state.loadGeneration == generation,
                              try Self.readBackendChecked(dataRoot: dataRoot) == config else { throw CancellationError() }
                        state.coreMLProvider = provider
                        state.lastLoadedAt = Date()
                        state.lastLoadError = nil
                        state.loadCount += 1
                    }
                }
            }
            try installed.get()
            let root = dataRoot.standardizedFileURL.path
            Task {
                await DerivedStateInvalidationCenter.shared.publish(DerivedSourceChange(
                    namespace: "embedder", stableID: "resident", operation: .changed, canonicalLocator: root, reason: "embedder_warmed"))
            }
            return Activation(provider: provider, probe: probe)
        } catch {
            recordLoadFailure(error, generation: generation)
            throw error
        }
    }

    private func recordLoadFailure(_ error: Error, generation: UInt64) {
        withMutation(keyPath: \.runtimeSnapshot) {
            state.withLock { state in
                guard state.loadGeneration == generation else { return }
                state.lastLoadError = String(describing: error)
                state.load = nil
            }
        }
    }

    private func writeConfigValue(path: URL, key: String, value: String) async throws {
        try await DurableFiles.withFileLock(path) {
            try await DurableFiles.writeJSON(.object([key: .string(value)]), to: path)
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
