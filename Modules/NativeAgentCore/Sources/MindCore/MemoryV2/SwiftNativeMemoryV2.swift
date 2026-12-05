import Foundation
import NativeAgentCore
import PersistenceCore
import Synchronization
import NativeAgentShared
// Blueprint: | `SwiftNativeMemoryV2.swift` | Canonical memory actor for store, recall, proposals, projections and embedding convergence |

/// Use shared in production so storage and embedding ownership stay unified.
public actor SwiftNativeMemoryV2 {
    // Optional wiring permits explicit unavailable state; missing storage or embedding must fail closed.
    internal var embedder: (any EmbeddingProvider)?
    internal var storage: MemoryStorage?
    internal var canonicalDataRoot: URL?
    internal var canonicalAttachmentReady: Task<Void, Never>?
    internal var userProjectionBinding: (dataRoot: URL, personaRoot: URL?)?
    internal var memoryProjectionsStopped = false
    var actionIndexSource: (@Sendable () async throws -> [String])?
    var actionIndexWatcher: FileChangeWatcher?
    var actionIndexObservers: ObservationNotifications?
    var actionIndexUpdate: Task<Void, Never>?
    var actionIndexDirty = false
    var actionIndexFailure: String?
    /// Terminal engine lifecycle gate, shared by both convergence flights.
    var embeddingConvergenceStopped = false
    private struct EmbeddingRetryKey: Hashable {
        let epoch: String
        let kind: String
        let id: String
        let contentHash: String

        init(epoch: MemoryEmbeddingEpoch, row: MemoryEmbeddingCorpusRow) {
            self.epoch = epoch.rawValue
            kind = row.kind.rawValue
            id = row.id
            contentHash = row.contentHash
        }
    }
    // Reuse candidates only while their provider epoch and canonical content match.
    private var embeddingRetryItems: [EmbeddingRetryKey: MemoryEmbeddingItem] = [:]
    private var embeddingReindexID: UUID?
    var embeddingEpochReconcile: Task<Bool, Never>?
    var embeddingEpochDirty = false

    internal func emitDiagnostic(_ message: String) {
        nativeLog("%@", message)
    }

    public init() {
        self.embedder = nil
        self.storage = nil
    }

    deinit {
        actionIndexWatcher?.cancel()
        actionIndexUpdate?.cancel()
        embeddingEpochReconcile?.cancel()
    }

    internal init(canonicalDataRoot: URL) {
        self.canonicalDataRoot = canonicalDataRoot
        self.embedder = ManagedEmbeddingProvider(dataRoot: canonicalDataRoot)
        self.storage = nil
    }

    public init(
        embedder: any EmbeddingProvider,
        storage: MemoryStorage
    ) {
        self.embedder = embedder
        self.storage = storage
    }

    public func listMemory(kind: String?) async throws -> [MemoryRecord] {
        try await ensureCanonicalAttachment()
        guard let storage else { throw MemoryV2Error.storageUnavailable }
        return try await storage.listMemoryRecords(kind: kind)
    }


    public func updateMemory(id: String, update: JSONValue, restating: [MemoryRoot.Telling]? = nil,
                             context: MemoryWriteContext) async throws -> (record: MemoryRecord, changed: Bool) {
        try await ensureCanonicalAttachment()
        guard let storage else { throw MemoryV2Error.storageUnavailable }
        var existing: MemoryRecord?
        if case .object(let patch) = update, patch["text"] != nil || patch["content"] != nil {
            guard let row = try await storage.memory(id: id) else {
                throw MemoryV2Error.recordNotFound
            }
            existing = MemoryRecord(stored: row)
        }
        let update = Self.sanitizedMemoryUpdate(
            update, existingKind: existing.flatMap { $0.memoryKind ?? MemoryRecallScoring.kind(of: $0.extras) })
        let newText = Self.patchText(update)
        var newEmbedding: (vector: [Float], epoch: MemoryEmbeddingEpoch)?
        if let newText { newEmbedding = try await residentWriteEmbedding(newText) }
        // Verify new words against forgotten claims before replacing old words; cold-vector replacement could otherwise archive both after a late match.
        if let newText, newEmbedding == nil, newText != existing?.text {
            requestEmbeddingEpochReconcile()
            throw MemoryStorageError.searchFailure("Memory unchanged: the memory search model is not loaded to check new wording against forgotten content.",
                code: "memory_search_model_not_loaded", instruction: "Read Doctor and repair any reported model load error before rewriting.")
        }
        var patch = MemoryPatch(update: update, embedding: newEmbedding?.vector, epoch: newEmbedding?.epoch)
        patch.restating = restating
        guard let updated = try await storage.updateMemory(id: id, patch: patch, context: context) else { throw MemoryV2Error.recordNotFound }
        return (MemoryRecord(stored: updated.memory), updated.changed)
    }

    /// Graduate only the exact source words the user reviewed, checked with lifecycle eligibility in the canonical write transaction.
    public func graduateMemory(id: String, reviewedContent: String, context: MemoryWriteContext) async throws {
        try await ensureCanonicalAttachment()
        guard let storage else { throw MemoryV2Error.storageUnavailable }
        let patch = MemoryPatch(update: .object(["lifecycle": .string(MemoryLifecycle.graduated)]), embedding: nil, epoch: nil)
        guard try await storage.updateMemory(id: id, patch: patch, expectedContent: reviewedContent, onlyIf: {
            $0.status == "active" && (MemoryLifecycle.isRecallEligible($0.lifecycle) || $0.lifecycle == MemoryLifecycle.graduated)
        }, context: context) != nil else {
            throw ToolFailureError("""
                The lesson landed in GROWTH, but source memory \(id) changed or became ineligible. Its graduation remains owed; preserve the lesson.
                """,
                effects: .occurred, code: "memory_graduation_changed", status: .failed,
                instruction: "Review the changed source and repair its graduation before settling the lesson approval.", recovery: .terminal)
        }
    }

    /// Foreground callers that distinguish a missing row use the atomic deletion result. Derived indexes catch up on their own; a turn leaves a retired memory
    /// out of published context.
    public func deleteMemoryIfPresent(id: String) async throws -> Bool {
        try await ensureCanonicalAttachment()
        guard let storage else { throw MemoryV2Error.storageUnavailable }
        let deleted = try await storage.deleteMemory(id: id)
        if deleted { requestEmbeddingEpochReconcile() }
        return deleted
    }

    public func renamePrincipal(_ from: String, to: String, teller: String? = nil) async throws -> Int {
        try await ensureCanonicalAttachment()
        guard let storage else { throw MemoryV2Error.storageUnavailable }
        return try await storage.renamePrincipal(from, to: to, teller: teller)
    }

    public func embeddingEpoch() throws -> MemoryEmbeddingEpoch? { try embedder?.embeddingEpoch }

    /// Writes never load a cold model; nil vectors leave a durable owedVector record.
    func residentWriteEmbedding(_ text: String) async throws -> (vector: [Float], epoch: MemoryEmbeddingEpoch)? {
        guard try residentEmbeddingEpoch() != nil else { return nil }
        return try await embedOneWithEpoch(text)
    }

    /// Request filling only after the vectorless row commits.
    func owedVector(_ record: MemoryRecord) -> MemoryRecord {
        requestEmbeddingEpochReconcile()
        var record = record
        var extras: [String: JSONValue] = [:]
        if case .object(let current)? = record.extras { extras = current }
        extras["vector_pending"] = .string("Saved; memory search cannot find it until the memory search model supplies its vector and admission checks finish.")
        record.extras = .object(extras)
        return record
    }

    func residentEmbeddingEpoch() throws -> MemoryEmbeddingEpoch? {
        guard let managed = embedder as? ManagedEmbeddingProvider else { return try embedder?.embeddingEpoch }
        return try managed.residentEmbeddingEpoch
    }

    /// The resident vector space's identity, or nil while cold. Vectors kept outside memory (the agent's habits' examples) are valid only within it.
    public func warmEmbeddingEpoch() throws -> String? {
        try residentEmbeddingEpoch()?.rawValue
    }

    public func embedIfWarmWithEpoch(_ texts: [String]) async throws -> MemoryEmbeddingBatch? {
        guard let managed = embedder as? ManagedEmbeddingProvider else { return nil }
        return try await managed.embedIfResidentWithEpoch(texts)
    }

    public func managedEmbeddingRuntime() async throws -> ManagedEmbeddingProvider {
        guard let managed = embedder as? ManagedEmbeddingProvider else { throw MemoryV2Error.storageUnavailable }
        return managed
    }

    public func embeddingRuntimeSnapshot() -> EmbeddingRuntimeSnapshot? {
        guard let embedder else { return nil }
        if let managed = embedder as? ManagedEmbeddingProvider {
            return managed.snapshot()
        }
        let epoch: MemoryEmbeddingEpoch?
        let epochError: String?
        do { epoch = try embedder.embeddingEpoch; epochError = nil }
        catch { epoch = nil; epochError = error.localizedDescription }
        let isMock = embedder.modelId == "mock"
        let isFailClosed = epochError != nil
        let coreMLUp = !isMock && !isFailClosed
        return EmbeddingRuntimeSnapshot(
            requestedBackend: isMock ? ManagedEmbeddingProvider.mockBackend : ManagedEmbeddingProvider.coreMLBackend,
            effectiveBackend: isFailClosed ? ManagedEmbeddingProvider.failClosedBackend
                : (isMock ? ManagedEmbeddingProvider.mockBackend : ManagedEmbeddingProvider.coreMLBackend),
            mode: ManagedEmbeddingProvider.performanceMode,
            modelId: embedder.modelId,
            dimensions: embedder.dimensions,
            embeddingEpoch: epoch?.rawValue,
            coreMLResourcesAvailable: coreMLUp,
            coreMLLoaded: coreMLUp,
            modelLoadable: coreMLUp,
            lastLoadedAt: nil,
            lastLoadError: epochError,
            loadCount: coreMLUp ? 1 : 0,
            unloadCount: 0
        )
    }

    public func warmUpEmbedder() async throws {
        guard let embedder else { throw MemoryV2Error.storageUnavailable }
        if let managed = embedder as? ManagedEmbeddingProvider {
            try await managed.warmUp()
        } else {
            _ = try await embedder.embed(["warmup"])
        }
    }

    public func embedForDerivedContext(_ texts: [String]) async throws -> [[Float]] {
        guard let embedder else { throw MemoryV2Error.storageUnavailable }
        guard !texts.isEmpty else { return [] }
        return try await embedder.embed(texts)
    }

    public func embedForDerivedContextWithEpoch(_ texts: [String]) async throws -> MemoryEmbeddingBatch {
        guard let embedder else { throw MemoryV2Error.storageUnavailable }
        guard !texts.isEmpty else {
            return MemoryEmbeddingBatch(epoch: try embedder.embeddingEpoch, vectors: [])
        }
        return try await embedder.embedWithEpoch(texts)
    }

    public func embedForDerivedContextItemsWithEpoch(_ texts: [String]) async throws -> MemoryEmbeddingItemBatch {
        guard let embedder else { throw MemoryV2Error.storageUnavailable }
        return try await embedder.embedItemsWithEpoch(texts)
    }

    /// Use the query form matching vectors from embedForDerivedContextWithEpoch.
    public func embedQueriesWithEpoch(_ texts: [String]) async throws -> MemoryEmbeddingBatch {
        guard let embedder else { throw MemoryV2Error.storageUnavailable }
        guard !texts.isEmpty else {
            return MemoryEmbeddingBatch(epoch: try embedder.embeddingEpoch, vectors: [])
        }
        return try await embedder.embedQueriesWithEpoch(texts)
    }

    public func releaseEmbeddingMemory() {
        guard let managed = embedder as? ManagedEmbeddingProvider else { return }
        managed.release()
    }

    public func memoryEmbeddingEpochState() async throws -> MemoryEmbeddingEpochState {
        try await ensureCanonicalAttachment()
        guard let storage else {
            throw MemoryV2Error.storageUnavailable
        }
        return try await storage.embeddingEpochState()
    }

    /// Build bounded corpus vectors off the chat path and activate atomically; content or provider drift refuses the switch.
    public func reindexAllMemoryEmbeddingsForCurrentProvider() async throws -> MemoryEmbeddingEpochActivationReport {
        guard let embedder else { throw MemoryV2Error.storageUnavailable }
        return try await reindexMemoryEmbeddings(using: embedder)
    }

    /// A prepared provider can build its space without publishing a selection.
    func reindexMemoryEmbeddings(
        using embedder: any EmbeddingProvider
    ) async throws -> MemoryEmbeddingEpochActivationReport {
        try await ensureCanonicalAttachment()
        try Task.checkCancellation()
        guard let concreteStorage = storage else {
            throw MemoryV2Error.storageUnavailable
        }
        let invocation = UUID()
        embeddingReindexID = invocation
        var reusable = embeddingRetryItems
        embeddingRetryItems = [:]
        try Task.checkCancellation()
        let corpus = try await concreteStorage.embeddingCorpusSnapshot()
        try Task.checkCancellation()
        guard corpus.count <= 50_000 else {
            throw MemoryV2Error.underlying("embedding corpus exceeds bounded activation limit")
        }
        let boundedBatch = 64
        var staged: [MemoryEmbeddingStagedRow] = []
        staged.reserveCapacity(corpus.count)
        var candidateEpoch: MemoryEmbeddingEpoch?
        var activationProbe: [Float]?
        let providerEpoch = try embedder.embeddingEpoch
        let liveKeys = Set(corpus.map { EmbeddingRetryKey(epoch: providerEpoch, row: $0) })
        reusable = reusable.filter { liveKeys.contains($0.key) }

        if corpus.isEmpty {
            let probe = try await embedder.embedWithEpoch([MemoryEmbeddingEpoch.activationProbeText])
            try Task.checkCancellation()
            guard probe.vectors.count == 1 else {
                throw MemoryV2Error.underlying("The memory search model did not return its activation probe vector.")
            }
            try VectorMath.requireUsable(probe.vectors[0], dimensions: embedder.dimensions)
            activationProbe = probe.vectors[0]
            candidateEpoch = probe.epoch
        } else {
            let missing = corpus.filter {
                reusable[EmbeddingRetryKey(epoch: providerEpoch, row: $0)] == nil
            }
            var items = reusable
            candidateEpoch = providerEpoch
            for start in stride(from: 0, to: missing.count, by: boundedBatch) {
                try Task.checkCancellation()
                let end = min(missing.count, start + boundedBatch)
                let rows = Array(missing[start..<end])
                let batch = try await embedder.embedItemsWithEpoch(rows.map(\.content))
                try Task.checkCancellation()
                guard batch.items.count == rows.count else {
                    throw MemoryV2Error.underlying(
                        "The memory search model returned \(batch.items.count)/\(rows.count) candidate outcomes."
                    )
                }
                if let candidateEpoch, candidateEpoch != batch.epoch {
                    throw MemoryV2Error.underlying("The memory search model changed vector spaces while building the index.")
                }
                candidateEpoch = batch.epoch
                for (row, item) in zip(rows, batch.items) {
                    if case .vector(let vector) = item { try VectorMath.requireUsable(vector, dimensions: embedder.dimensions) }
                    items[EmbeddingRetryKey(epoch: batch.epoch, row: row)] = item
                }
            }
            staged = try corpus.map { row in
                guard let item = items[EmbeddingRetryKey(epoch: providerEpoch, row: row)] else {
                    throw MemoryV2Error.underlying("A staged memory embedding is missing for \(row.id).")
                }
                return MemoryEmbeddingStagedRow(row: row, result: item)
            }
        }
        guard let candidateEpoch else {
            throw MemoryV2Error.underlying("The memory search model did not identify its vector space.")
        }
        try Task.checkCancellation()
        guard try embedder.embeddingEpoch == candidateEpoch else {
            throw MemoryV2Error.underlying("The memory search model changed vector spaces while building the index.")
        }
        do {
            let report = try await concreteStorage.activateEmbeddingEpoch(candidateEpoch, dimensions: embedder.dimensions, staged: staged,
                activationProbe: activationProbe)
            for item in staged {
                if case .unembeddable(let reason) = item.result {
                    nativeLog("[memory-epoch] unembeddable %@ %@: %@", item.row.kind.rawValue, item.row.id, reason)
                }
            }
            return report
        } catch let error as MemoryStorageError {
            if case .embeddingActivationInvalid(.corpusDrift, _) = error,
               embeddingReindexID == invocation, !Task.isCancelled {
                embeddingRetryItems = Dictionary(uniqueKeysWithValues: staged.map {
                    (EmbeddingRetryKey(epoch: candidateEpoch, row: $0.row), $0.result)
                })
            }
            throw error
        }
    }


    internal func embedOneWithEpoch(
        _ text: String
    ) async throws -> (vector: [Float], epoch: MemoryEmbeddingEpoch) {
        guard let embedder else {
            throw MemoryStorageError.searchFailure("No memory search model is attached.",
                code: "memory_search_model_unavailable", instruction: "Inspect Doctor's memory search model findings before searching again.")
        }
        let batch = try await embedder.embedWithEpoch([text])
        guard let vector = batch.vectors.first else {
            throw MemoryStorageError.searchFailure("The memory search model returned no vectors.",
                code: "memory_search_vectors_missing", instruction: "Inspect Doctor's model findings; repair the missing vectors before writing memory again.")
        }
        return (vector, batch.epoch)
    }

    /// Only a patch carrying new `text`/`content` needs a vector; otherwise the existing embedding stays valid.
    static func patchText(_ update: JSONValue) -> String? {
        guard case .object(let obj) = update else { return nil }
        if case .string(let s)? = obj["text"] { return s }
        if case .string(let s)? = obj["content"] { return s }
        return nil
    }

    private static func sanitizedMemoryUpdate(_ update: JSONValue, existingKind: String?) -> JSONValue {
        guard case .object(var obj) = update else { return update }
        let kind = patchKind(obj) ?? existingKind
        if case .string(let s)? = obj["text"] {
            obj["text"] = .string(MemoryTextClip.memoryDisplayText(s, kind: kind))
        }
        if case .string(let s)? = obj["content"] {
            obj["content"] = .string(MemoryTextClip.memoryDisplayText(s, kind: kind))
        }
        return .object(obj)
    }

    private static func patchKind(_ obj: [String: JSONValue]) -> String? {
        if case .string(let kind)? = obj["kind"] { return kind.trimmedNonEmpty }
        if case .string(let kind)? = obj["memoryKind"] { return kind.trimmedNonEmpty }
        guard case .object(let meta)? = obj["metadata"],
              case .string(let kind)? = meta["kind"] else {
            return nil
        }
        return kind.trimmedNonEmpty
    }
}
