import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
import Synchronization
// Blueprint: | `MemoryStore+EmbeddingRuntime.swift` | Memory-owned backend convergence and action-index updates |

extension MemoryStore {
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

    public func indexedActionVectors(_ texts: [String], turn: Turn?) async throws -> (epoch: MemoryEmbeddingEpoch, vectors: [[Float]?]) {
        try await ensureCanonicalAttachment(preview: turn?.doorPreview != nil)
        guard let storage else { throw MemoryV2Error.storageUnavailable }
        guard let epoch = try residentEmbeddingEpoch() else {
            if turn?.doorPreview == nil { requestActionIndexUpdate() }
            throw MemoryV2Error.underlying(actionIndexFailure ?? "Action search awaits the memory search model.")
        }
        let index = try await storage.actionEmbeddingIndex(epoch: epoch)
        let dimensions = embedder?.dimensions
        let vectors = texts.map { text in
            index.vectors[Self.actionTextHash(text)].flatMap { $0.count == dimensions ? $0 : nil }
        }
        let misses = vectors.count { $0 == nil }
        if misses > 0, turn?.doorPreview == nil { requestActionIndexUpdate() }
        guard misses > Self.actionIndexMissesEmbeddedWithAsk else { return (epoch, vectors) }
        if let actionIndexFailure {
            throw MemoryV2Error.underlying("Action search index could not be built: \(actionIndexFailure)\nEpoch evidence: \(epoch.rawValue)")
        }
        throw MemoryV2Error.underlying("""
            Action search index is incomplete (\(misses) of \(texts.count) entries not yet indexed).\nEpoch evidence: \
            \(epoch.rawValue)
            """)
    }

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
            try await self.checkEmbeddingConvergence()
            let missing = byHash.keys.filter { indexed[$0] == nil }.sorted()
            for start in stride(from: 0, to: missing.count, by: 8) {
                let hashes = Array(missing[start..<min(start + 8, missing.count)])
                let texts = try hashes.map { hash in
                    guard let text = byHash[hash] else {
                        throw MemoryV2Error.underlying("An action index source is missing for \(hash).")
                    }
                    return text
                }
                let batch = try await embedder.embedWithEpoch(texts)
                try await self.checkEmbeddingConvergence()
                guard batch.epoch == epoch, try embedder.embeddingEpoch == epoch else {
                    await self.requestActionIndexUpdate()
                    throw MemoryV2Error.underlying("The MemoryV2 action index changed epoch while updating.")
                }
                try await disk.writeActionEmbeddings(Dictionary(uniqueKeysWithValues: zip(hashes, batch.vectors)), epoch: epoch)
                try await self.checkEmbeddingConvergence()
            }
            try await disk.writeActionEmbeddings([:], epoch: epoch, retaining: Set(indexed.keys).union(byHash.keys))
        }
        try await withTaskCancellationHandler {
            try await fill.value
        } onCancel: {
            fill.cancel()
        }
    }

    public func warmUpEmbeddingsAtLaunch() async {
        defer { requestActionIndexUpdate() }
        do {
            try await warmUpEmbedder()
            OrganPulse.record("embedding_warmup", .worked, note: "provider ready")
        } catch {
            nativeLog("[embedding-warmup] FAILED: \(error.localizedDescription)")
            OrganPulse.record("embedding_warmup", error is CancellationError ? .stopped : .failed, note: error.localizedDescription)
        }
    }

    package func measureEmbeddingProvider() async throws -> MemoryEmbeddingBatch {
        guard let embedder else { throw MemoryV2Error.storageUnavailable }
        if let managed = embedder as? ManagedEmbeddingProvider {
            return try await managed.activationProbe(fresh: true)
        }
        return try await embedder.embedWithEpoch([MemoryEmbeddingEpoch.activationProbeText])
    }

    public func configureEmbeddingBackendAndReindex(enabled: Bool) async throws {
        try await ensureCanonicalAttachment()
        guard let managed = embedder as? ManagedEmbeddingProvider else {
            throw MemoryV2Error.underlying("embedding runtime is not configurable")
        }
        let candidate = try await managed.prepareBackend(enabled: enabled)
        _ = try await reindexMemoryEmbeddings(using: candidate.provider, preparedProbe: candidate.probe)
        try await managed.setBackend(enabled: enabled)
        if enabled { requestEmbeddingEpochReconcile() }
        requestActionIndexUpdate()
    }
}
