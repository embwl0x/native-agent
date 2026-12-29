import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `MemoryStore+Recall.swift` | `MemoryStore`, `recordRecallHits`, `recall`, `readMemoryRecord`: recall continued after the last memory shown, each page filled with rechecked hits, and delivered-hit credit |

extension MemoryStore {

    @discardableResult
    func reconcileMemoryEmbeddingEpoch() async throws -> MemoryEmbeddingEpochActivationReport? {
        try await ensureCanonicalAttachment()
        guard let embedder else {
            throw MemoryStorageError.searchFailure("No memory search model is attached.",
                code: "memory_search_model_unavailable", instruction: "Inspect Doctor's memory search model findings before searching again.")
        }
        try await warmUpEmbedder()
        while true {
            try Task.checkCancellation()
            let state = try await memoryEmbeddingEpochState()
            let epoch = try embedder.embeddingEpoch.rawValue
            if state.activeEpoch == epoch, state.dimensions == embedder.dimensions { return nil }
            do {
                return try await reindexAllMemoryEmbeddingsForCurrentProvider()
            } catch let error as MemoryStorageError {
                guard case .embeddingActivationInvalid(.corpusDrift, _) = error else { throw error }
            }
        }
    }

    static let recallCorpusConverging = ToolFailureError(
        "Memory search is updating saved memories for the current memory search model.", effects: .none,
        nextCall: ToolFailureError.call("app", ["page": .string("memories")]), code: "memory_search_index_updating",
        instruction: "Check memory search progress before recalling again.", recovery: .inspect
    )

    public func recordRecallHits(ids: [String]) async throws {
        try await ensureCanonicalAttachment()
        guard let storage else { throw MemoryV2Error.storageUnavailable }
        try await storage.recordRecallHits(ids: ids)
    }

    public func recall(
        _ query: MemoryV2RecallRequest,
        recordingUsage: Bool = true
    ) async throws -> MemoryV2RecallResponse {
        let result = try await checkedRecall(query, recordingUsage: recordingUsage) { names in
            MemoryRecallQueryExpansion.rewrite(query.text, names: names)
        }
        return makeRecallResponse(query, storage: result.storage, page: result.page, metrics: result.metrics, recallStarted: result.started)
    }

    func recallPage(_ query: MemoryV2RecallRequest,
                    expansion: @Sendable (MemoryRecallQueryExpansion.Names) -> String?) async throws -> RecallPage {
        try await checkedRecall(query, recordingUsage: false, expansion: expansion).page
    }

    private func checkedRecall(_ query: MemoryV2RecallRequest, recordingUsage: Bool,
                               expansion: @Sendable (MemoryRecallQueryExpansion.Names) -> String?) async throws
        -> (page: RecallPage, storage: MemoryStorage, metrics: RecallTimings, started: Double) {
        guard !query.text.isEmpty else { throw MemoryV2Error.invalidQuery }
        let recallStarted = ProcessInfo.processInfo.systemUptime
        let metrics = RecallTimings()
        try await ensureCanonicalAttachment()
        metrics.timings["attachment_ms"] = metrics.milliseconds(since: recallStarted)
        guard let storage else { throw MemoryV2Error.storageUnavailable }
        try Task.checkCancellation()
        let vectors = try await embedRecallQuery(query, storage: storage, metrics: metrics, expansion: expansion)
        let ranking = try await rankRecallRows(query, storage: storage, vectors: vectors, metrics: metrics)
        let page = try await deliveredRecallPage(query, storage: storage, ranking: ranking, topK: vectors.topK, metrics: metrics,
                                                 recordingUsage: recordingUsage)
        return (page, storage, metrics, recallStarted)
    }

    private final class RecallTimings {
        var timings: [String: Double] = [:]

        func milliseconds(since start: Double) -> Double {
            (ProcessInfo.processInfo.systemUptime - start) * 1_000
        }
    }

    private typealias RecallVectors = (qvec: [Float], rewritten: String?, rewrittenEmbedding: (vector: [Float], epoch: MemoryEmbeddingEpoch)?,
        embedded: MemoryEmbeddingBatch, topK: Int, hasUsableVector: Bool)

    private func embedRecallQuery(_ query: MemoryV2RecallRequest, storage: MemoryStorage, metrics: RecallTimings,
                                  expansion: @Sendable (MemoryRecallQueryExpansion.Names) -> String?) async throws -> RecallVectors {
        let epochStarted = ProcessInfo.processInfo.systemUptime
        guard let residentEpoch = try residentEmbeddingEpoch() else {
            requestEmbeddingEpochReconcile()
            let failed = embeddingRuntimeSnapshot()?.lastLoadError.map { " Its last load failed: \($0)." } ?? ""
            throw MemoryStorageError.searchFailure("The memory search model is not loaded.\(failed)",
                code: "memory_search_model_not_loaded",
                    instruction: "It loads on its own; recall again shortly. If it keeps failing, Doctor names the load error.")
        }
        let epochState = try await memoryEmbeddingEpochState()
        guard epochState.activeEpoch == residentEpoch.rawValue, epochState.dimensions == embedder?.dimensions else {
            requestEmbeddingEpochReconcile()
            throw Self.recallCorpusConverging
        }
        metrics.timings["epoch_ms"] = metrics.milliseconds(since: epochStarted)
        let embeddingStarted = ProcessInfo.processInfo.systemUptime
        let storeDirectory = storage.path.deletingLastPathComponent()
        let rewritten = expansion(try MemoryRecallQueryExpansion.names(storeDirectory: storeDirectory))
        guard let embedder else {
            throw MemoryStorageError.searchFailure("No memory search model is attached.",
                code: "memory_search_model_unavailable", instruction: "Inspect Doctor's memory search model findings before searching again.")
        }
        let embedded = try await embedder.embedQueriesWithEpoch([query.text] + (rewritten.map { [$0] } ?? []))
        guard let qvec = embedded.vectors.first else {
            throw MemoryStorageError.searchFailure("The memory search model returned no query vectors.",
                code: "memory_search_vectors_missing", instruction: "Inspect Doctor's model findings; repair the missing query vectors before searching again.")
        }
        try Task.checkCancellation()
        let topK = max(1, query.topK)
        let hasUsableVector = !qvec.isEmpty && qvec.contains { $0 != 0 && $0.isFinite }
        let rewrittenEmbedding: (vector: [Float], epoch: MemoryEmbeddingEpoch)? = rewritten != nil
            && embedded.vectors.count > 1 ? (embedded.vectors[1], embedded.epoch) : nil
        metrics.timings["embedding_ms"] = metrics.milliseconds(since: embeddingStarted)
        try Task.checkCancellation()
        return (qvec, rewritten, rewrittenEmbedding, embedded, topK, hasUsableVector)
    }

    private func rankRecallRows(_ query: MemoryV2RecallRequest, storage: MemoryStorage, vectors: RecallVectors,
                                metrics: RecallTimings) async throws -> [MemoryStorage.RankedMemory] {
        let retrievalStarted = ProcessInfo.processInfo.systemUptime
        guard vectors.hasUsableVector else {
            throw MemoryStorageError.searchFailure("The memory search model returned no usable query vector.",
                code: "memory_search_vector_unusable", instruction: "Inspect Doctor's model findings; repair the unusable query vector before searching again.")
        }
        let candidates: MemoryStorage.RecallCache
        do {
            candidates = try await storage.recallCandidates(queryEpoch: vectors.embedded.epoch)
        } catch let error as MemoryStorageError {
            guard case .embeddingEpochMismatch = error else { throw error }
            requestEmbeddingEpochReconcile()
            throw Self.recallCorpusConverging
        }
        var readings: [(embedding: [Float], text: String?)] = [(vectors.qvec, query.text)]
        if let rewritten = vectors.rewritten, let other = vectors.rewrittenEmbedding, other.vector.contains(where: { $0 != 0 && $0.isFinite }) {
            readings.append((other.vector, rewritten))
        }
        let ranked = try MemoryStorage.rankedRecall(readings: readings, persona: query.persona, surface: query.surface,
                                                    past: query.past == true, cache: candidates)
        metrics.timings["retrieval_ms"] = metrics.milliseconds(since: retrievalStarted)
        metrics.timings["candidates"] = Double(ranked.count)
        try Task.checkCancellation()
        return ranked
    }

    private func deliveredRecallPage(_ query: MemoryV2RecallRequest, storage: MemoryStorage, ranking: [MemoryStorage.RankedMemory],
                                     topK: Int, metrics: RecallTimings, recordingUsage: Bool) async throws -> RecallPage {
        let selectionStarted = ProcessInfo.processInfo.systemUptime
        let mark = query.closeTogether == true
            ? embedder.flatMap { ContextSelectionConfiguration().memoryRetoldMarks[$0.modelId] } : nil
        var walk = RecallWalk(ranking: ranking, surface: query.surface, persona: query.persona, past: query.past == true, closeMark: mark)
        while true {
            try Task.checkCancellation()
            var page = walk.page(after: query.after.flatMap(RecallCursor.init), places: topK)
            let checked = try await storage.checkedRecallRows(page.hits.map(\.memory), surface: query.surface, persona: query.persona,
                                                              past: query.past == true)
            guard checked.count == page.hits.count else {
                let current = Set(checked.map(\.record.id))
                walk.gone.formUnion(page.hits.map(\.memory.record.id).filter { !current.contains($0) })
                continue
            }
            for index in checked.indices { page.hits[index].memory = checked[index] }
            if recordingUsage { try await storage.recordRecallHits(ids: page.hits.map(\.memory.record.id)) }
            metrics.timings["selection_ms"] = metrics.milliseconds(since: selectionStarted)
            metrics.timings["results"] = Double(page.hits.count)
            return page
        }
    }

    private func makeRecallResponse(_ query: MemoryV2RecallRequest, storage: MemoryStorage, page: RecallPage,
                                    metrics: RecallTimings, recallStarted: Double) -> MemoryV2RecallResponse {
        let current = page.hits.map(\.memory)
        let trust = MemoryDataProvenance.reading(dataRoot: storage.dataRoot, current.map { $0.record.extras })
        let hits: [MemoryRecallHit] = page.hits.map { sr, passage, closeTo in
            let canonicalText = MemoryTextClip.memoryDisplayText(
                sr.record.wording,
                kind: sr.record.memoryKind
            )
            let names = MemoryPersonNames.read(metadata: sr.record.extras, evidence: sr.record.evidence, text: sr.record.text)
            let displayText = MemorySenseProvenance.presentation("", metadata: sr.record.extras)
                + MemoryPersonNames.additionalNames(names, in: canonicalText, evidence: sr.record.evidence) + canonicalText
            let content = MemoryTextClip.sentenceClip(displayText, cap: closeTo == nil ? memoryRecallContentCap : memoryRecallPreviewCap)
            var extras: [String: JSONValue] = ["id": .string(sr.record.id)]
            if case .object(let metadata)? = sr.record.extras, let roots = metadata[MemoryRoot.key] { extras[MemoryRoot.key] = roots }
            if let origin = MemoryMoments.recallOrigin(
                source: sr.record.sourceRunId, metadata: sr.record.extras, dataRoot: storage.dataRoot) {
                extras["origin"] = origin
            }
            if let warning = MemorySenseProvenance.warning(in: sr.record.extras) {
                extras["sense_warning"] = .string(warning)
            }
            if case .object(let metadata)? = sr.record.extras, let versions = metadata["sense_versions"] {
                extras["sense_versions"] = versions
            }
            if let closeTo { extras["close_to"] = .string(closeTo) }
            let excerpt = passage.map { sr.record.wording(of: $0) }
            if let excerpt { extras["matched_passage"] = .string(excerpt) }
            if content.count < displayText.count {
                extras["content_truncated"] = .bool(true)
                extras["full_content_chars"] = .int(Int64(displayText.count))
            }
            if let kind = sr.record.memoryKind?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !kind.isEmpty {
                extras["kind"] = .string(kind)
            }
            if let value = sr.record.validFrom { extras["valid_from"] = .string(value) }
            if let value = sr.record.validTo { extras["valid_to"] = .string(value) }
            if let value = sr.record.observedAt { extras["observed_at"] = .string(value) }
            return MemoryRecallHit(
                score: sr.score,
                sessionId: sr.record.sourceRunId,
                role: nil,
                ts: MemoryDataProvenance.firstKnown(sr.record.extras, trust: trust),
                preview: MemoryTextClip.sentenceClip(excerpt ?? displayText, cap: memoryRecallPreviewCap),
                content: content,
                source: "swift-native",
                extras: .object(extras)
            )
        }
        metrics.timings["total_ms"] = metrics.milliseconds(since: recallStarted)
        return MemoryV2RecallResponse(
            hits: hits,
            scored: current,
            total: current.count,
            disclosureFilteredCount: page.withheld,
            timings: metrics.timings,
            capped: query.after != nil || page.next != nil,
            next: page.next?.text
        )
    }

    public func readMemoryRecord(id: String, surface: String) async throws -> MemoryRecord? {
        try await readMemoryRecord(id: id, surface: surface, includingNoncurrent: false)
    }

    package func wasForgotten(id: String, surface: String) async throws -> Bool {
        guard MemoryRecordDisclosurePolicy.localPrivateSurfaces.contains(MemoryRecordDisclosurePolicy.canonicalSurface(surface)) else { return false }
        try await ensureCanonicalAttachment()
        guard let storage else { throw MemoryV2Error.storageUnavailable }
        return try !storage.forgottenMemoryIDs(matching: [id]).isEmpty
    }

    package func readMemoryRecord(id: String, surface: String, includingNoncurrent: Bool) async throws -> MemoryRecord? {
        guard let id = Self.exactRecallID(id) else {
            throw ToolFailureError("Memory id must contain 1–512 UTF-8 bytes.", argumentPath: "memory_id",
                accepted: "an existing memory id, at most 512 UTF-8 bytes", effects: .none,
                nextCall: ToolFailureError.call("app", ["action": .string("memory.list")]),
                code: "memory_id_invalid", status: .refused,
                instruction: "Correct memory_id in the original call.", recovery: .correctArguments)
        }
        try await ensureCanonicalAttachment()
        guard let storage else { throw MemoryV2Error.storageUnavailable }
        try Task.checkCancellation()
        let record = try await storage.exactRecallRecord(id: id, surface: surface, includingNoncurrent: includingNoncurrent)
        try Task.checkCancellation()
        return record
    }

    package func currentReplacement(for record: MemoryRecord, surface: String) async throws -> (id: String, changes: Int)? {
        guard let id = MemoryReplacement.id(in: record.extras),
              Self.exactRecallID(id) == id, id != record.id else { return nil }
        guard let storage else { throw MemoryV2Error.storageUnavailable }
        try Task.checkCancellation()
        return try await storage.currentReplacement(of: record.id, first: id, surface: surface)
    }

    private static func exactRecallID(_ id: String) -> String? {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed.utf8.count <= 512 ? trimmed : nil
    }
}
