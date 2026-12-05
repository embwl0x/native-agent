import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
import Synchronization
// Blueprint: | `SwiftNativeMemoryV2+EmbeddingRuntime.swift` | Memory-owned backend convergence and action-index updates |

extension SwiftNativeMemoryV2 {
    public func installActionIndex(paths: [URL], notifications: [Notification.Name],
                                   source: @escaping @Sendable () async throws -> [String]) {
        guard !embeddingConvergenceStopped, actionIndexSource == nil else { return }
        actionIndexSource = source
        actionIndexWatcher = FileChangeWatcher(paths: paths) { [weak self] _ in
            Task { await self?.requestActionIndexUpdate() }
        }
        actionIndexObservers = ObservationNotifications(names: notifications) { [weak self] in
            Task { await self?.requestActionIndexUpdate() }
        }
        requestActionIndexUpdate()
    }

    /// Coalesce owner changes, including changes arriving while a batch embeds. No request waits for an epoch rebuild and no timer drives this work.
    public func requestActionIndexUpdate() {
        guard !embeddingConvergenceStopped, actionIndexSource != nil else { return }
        actionIndexDirty = true
        guard actionIndexUpdate == nil else { return }
        actionIndexUpdate = Task(priority: .utility) {
            defer { actionIndexUpdate = nil }
            while !embeddingConvergenceStopped, !Task.isCancelled, actionIndexDirty {
                actionIndexDirty = false
                do {
                    guard let source = actionIndexSource else { return }
                    let texts = try await source()
                    try checkEmbeddingConvergence()
                    try await fillActionIndex(texts)
                    try checkEmbeddingConvergence()
                    actionIndexFailure = nil
                } catch {
                    guard !embeddingConvergenceStopped, !Task.isCancelled else { return }
                    actionIndexFailure = error.localizedDescription
                    nativeLog("[action-index] update failed: %@", error.localizedDescription)
                }
            }
        }
    }

    /// Close admission and passive observation before draining. The flight handles remain owned until their bodies (including detached fills) exit; the
    /// engine's existing bounded termination wait never releases them early.
    public func shutdownEmbeddingConvergence() async {
        embeddingConvergenceStopped = true
        actionIndexSource = nil
        actionIndexDirty = false
        embeddingEpochDirty = false
        actionIndexWatcher?.cancel()
        actionIndexWatcher = nil
        actionIndexObservers?.cancel()
        actionIndexObservers = nil
        actionIndexUpdate?.cancel()
        embeddingEpochReconcile?.cancel()
        await actionIndexUpdate?.value
        _ = await embeddingEpochReconcile?.value
    }

    func checkEmbeddingConvergence() throws {
        try Task.checkCancellation()
        guard !embeddingConvergenceStopped else { throw CancellationError() }
    }

    private static func actionTextHash(_ text: String) -> String {
        actionHashes.withLock { actionHashes in
            if let known = actionHashes[text] { return known }
            let hash = SHA256Hex.of(Data(text.utf8))
            if actionHashes.count >= 4096 { actionHashes.removeAll(keepingCapacity: true) }
            actionHashes[text] = hash
            return hash
        }
    }
    private static let actionHashes = Mutex<[String: String]>([:])

    public static let actionIndexMissesEmbeddedWithAsk = 16

    /// Request unresolved fills without awaiting them; return named per-text failures. Refuse incomplete search when misses exceed the ask's allowance or the
    /// model is not resident.
    public func indexedActionVectors(_ texts: [String], turn: Turn?) async throws -> (epoch: MemoryEmbeddingEpoch, vectors: [[Float]?], unembeddable: [Int: String]) {
        try await ensureCanonicalAttachment(preview: turn?.doorPreview != nil)
        guard let storage else { throw MemoryV2Error.storageUnavailable }
        guard let epoch = try residentEmbeddingEpoch() else {
            if turn?.doorPreview == nil { requestActionIndexUpdate() }
            throw MemoryV2Error.underlying(actionIndexFailure ?? "Action search awaits the memory search model.")
        }
        let index = try await storage.actionEmbeddingIndex(epoch: epoch)
        let dimensions = embedder?.dimensions
        let vectors = texts.map { index.vectors[Self.actionTextHash($0)].flatMap { $0.count == dimensions ? $0 : nil } }
        let unembeddable = Dictionary(uniqueKeysWithValues: texts.indices.compactMap { offset -> (Int, String)? in
            guard let reason = index.failures[Self.actionTextHash(texts[offset])] else { return nil }
            return (offset, reason)
        })
        let misses = vectors.indices.filter { vectors[$0] == nil && unembeddable[$0] == nil }.count
        if misses > 0, turn?.doorPreview == nil { requestActionIndexUpdate() }
        guard misses > Self.actionIndexMissesEmbeddedWithAsk else { return (epoch, vectors, unembeddable) }
        if let actionIndexFailure {
            throw MemoryV2Error.underlying("Action search index could not be built: \(actionIndexFailure)\nEpoch evidence: \(epoch.rawValue)")
        }
        throw MemoryV2Error.underlying("""
            Action search index is incomplete (\(misses) of \(texts.count) entries not yet indexed).\nEpoch evidence: \
            \(epoch.rawValue)
            """)
    }

    /// Only the background updater fills, in bounded chunks on a detached task, so prediction never occupies this actor; vectors live in SQLite.
    private func fillActionIndex(_ texts: [String]) async throws {
        try await ensureCanonicalAttachment()
        try checkEmbeddingConvergence()
        guard let storage, let embedder else { throw MemoryV2Error.storageUnavailable }
        let disk = storage
        try checkEmbeddingConvergence()
        let fill = Task.detached(priority: .utility) {
            let epoch = try embedder.embeddingEpoch
            let byHash = Dictionary(texts.map { (Self.actionTextHash($0), $0) }, uniquingKeysWith: { first, _ in first })
            let dimensions = embedder.dimensions
            let index = try await disk.actionEmbeddingIndex(epoch: epoch)
            let indexed = index.vectors.filter { $0.value.count == dimensions }
            let failures = index.failures
            try await self.checkEmbeddingConvergence()
            let missing = byHash.keys.filter { indexed[$0] == nil && failures[$0] == nil }.sorted()
            for start in stride(from: 0, to: missing.count, by: 8) {
                let hashes = Array(missing[start..<min(start + 8, missing.count)])
                let texts = try hashes.map { hash in
                    guard let text = byHash[hash] else {
                        throw MemoryV2Error.underlying("An action index source is missing for \(hash).")
                    }
                    return text
                }
                let batch = try await embedder.embedItemsWithEpoch(texts)
                try await self.checkEmbeddingConvergence()
                guard batch.epoch == epoch, try embedder.embeddingEpoch == epoch else {
                    await self.requestActionIndexUpdate()
                    throw MemoryV2Error.underlying("The MemoryV2 action index changed epoch while updating.")
                }
                guard batch.items.count == hashes.count else {
                    throw MemoryV2Error.underlying("Action search received unusable vectors from the memory search model.")
                }
                for (hash, item) in zip(hashes, batch.items) {
                    switch item {
                    case .vector(let vector): try VectorMath.requireUsable(vector, dimensions: dimensions)
                    case .unembeddable(let reason): nativeLog("[action-index] unembeddable %@: %@", hash, reason)
                    }
                }
                // Each chunk lands as it finishes, so an interrupted fill keeps its progress.
                try await disk.writeActionEmbeddings(Dictionary(uniqueKeysWithValues: zip(hashes, batch.items)), epoch: epoch)
                try await self.checkEmbeddingConvergence()
            }
            // Keep all content-addressed vectors in the active epoch so changing action sets cannot discard needed vectors; retire only other epochs.
            try await disk.writeActionEmbeddings([:], epoch: epoch, retaining: Set(indexed.keys).union(failures.keys).union(byHash.keys))
        }
        try await withTaskCancellationHandler {
            try await fill.value
        } onCancel: {
            fill.cancel()
        }
    }

    public func warmUpEmbeddingsAtLaunch() async {
        defer { requestActionIndexUpdate() }
        guard let snapshot = embeddingRuntimeSnapshot() else {
            nativeLog("[embedding-warmup] SKIP: embeddingRuntimeSnapshot() returned nil — memoryV2 actor not initialized yet?")
            OrganPulse.record("embedding_warmup", .held, note: "memory store not attached")
            return
        }
        nativeLog("""
            [embedding-warmup] snapshot: mode=\(snapshot.mode) backend=requested:\(snapshot.requestedBackend)/effective:\(snapshot.effectiveBackend) \
            coreMLLoaded=\(snapshot.coreMLLoaded) modelLoadable=\(snapshot.modelLoadable) resourcesAvailable=\(snapshot.coreMLResourcesAvailable) \
            modelId=\(snapshot.modelId)
            """)
        if snapshot.coreMLLoaded {
            nativeLog("[embedding-warmup] SKIP: already loaded by another path")
            OrganPulse.record("embedding_warmup", .nothing, note: "already loaded")
            return
        }
        // Attempt the actual load rather than treating a disk probe as authority; surface its named failure.
        nativeLog("[embedding-warmup] attempting load — modelLoadable=\(snapshot.modelLoadable)")
        do {
            try await warmUpEmbedder()
            nativeLog("[embedding-warmup] SUCCESS: bge-large-en-v1.5 eagerly warmed for Fast mode")
            OrganPulse.record("embedding_warmup", .worked, note: "embedder loaded")
            let after = embeddingRuntimeSnapshot()
            nativeLog("""
                [embedding-warmup] post-load snapshot: coreMLLoaded=\(after?.coreMLLoaded ?? false) effectiveBackend=\(after?.effectiveBackend ?? "nil")
                """)
        } catch {
            nativeLog("[embedding-warmup] FAILED: \(error.localizedDescription)")
            OrganPulse.record("embedding_warmup", error is CancellationError ? .stopped : .failed, note: error.localizedDescription)
        }
    }

    public func configureEmbeddingBackendAndReindex(enabled: Bool) async throws {
        try await ensureCanonicalAttachment()
        guard let managed = embedder as? ManagedEmbeddingProvider else {
            throw MemoryV2Error.underlying("embedding runtime is not configurable")
        }
        let candidate = try managed.prepareBackend(enabled: enabled)
        _ = try await reindexMemoryEmbeddings(using: candidate)
        // The epoch owner has committed a complete space. Publish selection only now; a failed build never writes configuration to undo later.
        try await managed.setBackend(enabled: enabled)
        requestActionIndexUpdate()
    }
}
