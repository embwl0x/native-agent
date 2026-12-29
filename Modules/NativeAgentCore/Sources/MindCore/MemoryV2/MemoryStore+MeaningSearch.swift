import Foundation
import NativeAgentCore
// Blueprint: | `MemoryStore+MeaningSearch.swift` | The installed embedder reads questions and batches source passages in one model epoch |

extension MemoryStore {
    package static func search(at root: URL) -> MeaningSearch.Prepare {
        { try await resolvedOwner(dataRoot: root).search($0) }
    }

    @concurrent package nonisolated func search(_ texts: [String], reading: ContextQueryEmbeddingValue? = nil) async throws -> MeaningSearch {
        guard let embedder = await self.embedder else { throw MemoryV2Error.storageUnavailable }
        try Task.checkCancellation()
        if let managed = embedder as? ManagedEmbeddingProvider { try await managed.warmUp() }
        let parts = texts.map { embedder.queryPassages(of: $0) }
        let queries = parts.flatMap { $0 }
        let batch: MemoryEmbeddingBatch
        if let reading, embedder is ManagedEmbeddingProvider, reading.modelID.utf8.elementsEqual(embedder.modelId.utf8),
           try embedder.embeddingEpoch.rawValue == reading.modelFingerprint {
            let epoch = MemoryEmbeddingEpoch(rawValue: reading.modelFingerprint)
            var vectors = reading.passages
            var needed = Set<Data>()
            let keys = queries.map { Data($0.utf8) }
            let missing = keys.indices.filter { vectors[keys[$0]] == nil && needed.insert(keys[$0]).inserted }
            if !missing.isEmpty {
                let fill = try await embedder.embedQueriesWithEpoch(missing.map { queries[$0] })
                guard fill.epoch == epoch, fill.vectors.count == missing.count else {
                    throw MemoryV2Error.underlying("The search model changed or returned an incomplete reading.")
                }
                for (index, vector) in zip(missing, fill.vectors) { vectors[keys[index]] = vector }
            }
            batch = MemoryEmbeddingBatch(epoch: epoch, vectors: keys.compactMap { vectors[$0] })
        } else {
            batch = try await embedder.embedQueriesWithEpoch(queries)
        }
        try Task.checkCancellation()
        guard batch.vectors.count == queries.count else { throw MemoryV2Error.underlying("The search model missed a question.") }
        let floor = ContextSelectionConfiguration().memorySemanticFloor(forModel: embedder.modelId) ?? 1
        var questions: [MeaningSearch.Question] = []
        var start = 0
        for (text, pieces) in zip(texts, parts) {
            let end = start + pieces.count
            guard end > start else { throw MemoryV2Error.underlying("I couldn't read the search question.") }
            let vectors = Array(batch.vectors[start..<end])
            for vector in vectors { try VectorMath.requireUsable(vector, dimensions: batch.vectors.first?.count) }
            questions.append(.init(text, vectors: vectors, floor: floor))
            start = end
        }
        return MeaningSearch(questions, epoch: batch.epoch.rawValue) { [questions] lines in
            var scores = Array(repeating: Array(repeating: -1.0, count: questions.count), count: lines.count)
            var pieces: [String] = [], owners: [Int] = []
            for (index, text) in lines.enumerated() {
                try Task.checkCancellation()
                let split = embedder.passages(of: text)
                if let split, split.epoch != batch.epoch { throw MemoryV2Error.underlying("The search model changed during the read.") }
                let ranges = split?.ranges ?? []
                let parts = ranges.isEmpty ? [text] : ranges.map { String(text[$0]) }
                for (offset, part) in parts.enumerated() {
                    pieces.append(part)
                    owners.append(index)
                    guard pieces.count == MeaningSearch.batch || index == lines.count - 1 && offset == parts.count - 1 else { continue }
                    try Task.checkCancellation()
                    let result = try await embedder.embedWithEpoch(pieces)
                    guard result.epoch == batch.epoch, result.vectors.count == pieces.count else {
                        throw MemoryV2Error.underlying("The search model changed or returned an incomplete reading.")
                    }
                    for (owner, vector) in zip(owners, result.vectors) {
                        try VectorMath.requireUsable(vector, dimensions: batch.vectors.first?.count)
                        for i in questions.indices {
                            scores[owner][i] = max(scores[owner][i], questions[i].similarity(vector))
                        }
                    }
                    pieces.removeAll(keepingCapacity: true)
                    owners.removeAll(keepingCapacity: true)
                }
            }
            return scores
        }
    }
}
