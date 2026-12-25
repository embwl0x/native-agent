import Foundation
import GRDB
import HashTreeCollections
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MemoryStorage+Recall.swift` | `MemoryStorage`: the recall snapshot, ranking by a memory's best passage in one score-then-id order, and the canonical recheck of what is delivered |

extension MemoryStorage {
    func currentReplacement(of origin: String, first: String, surface: String) async throws -> (id: String, changes: Int)? {
        do {
            return try await dbPool.read { db -> (id: String, changes: Int)? in
                let now = Date()
                var next: String? = first, seen: Set<String> = [origin], changes = 0
                while let id = next, changes < 32, seen.insert(id).inserted {
                    changes += 1
                    guard let row = try Row.fetchOne(db, sql: """
                        SELECT \(Self.memoryProjectionColumns) FROM memories WHERE id = ?
                          AND NOT \(Self.tombstoneExistsSQL(hash: "memory_tombstone_hash(memories.content)"))
                        """, arguments: [id]) else { return nil }
                    let record = MemoryRecord(stored: try Self.decodeMemoryProjection(row))
                    guard record.id == id, MemoryRecordDisclosurePolicy.classify(record, at: now, includingNoncurrent: true)?
                        .permits(surface: surface, personaID: nil) == true,
                          MemoryCandidateQuality.isDurableCandidate(text: record.text),
                          !Self.metadataFlag(record.extras, Self.pendingAdmissionKey) else { return nil }
                    if MemoryRecallScoring.hasStarted(validFrom: record.validFrom, at: now),
                       MemoryRecordDisclosurePolicy.classify(record, at: now)?.permits(surface: surface, personaID: nil) == true {
                        return (record.id, changes)
                    }
                    next = MemoryReplacement.id(in: record.extras)
                }
                return nil
            }
        } catch where !(error is CancellationError) {
            throw MemoryStorageError.databaseUnavailable("The replacement memory could not be checked.")
        }
    }

    func exactRecallRecord(id: String, surface: String, includingNoncurrent: Bool) async throws -> MemoryRecord? {
        try await dbPool.read { db -> MemoryRecord? in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT \(Self.memoryProjectionColumns) FROM memories WHERE id = ?
                """, arguments: [id]) else { return nil }
            let record = MemoryRecord(stored: try Self.decodeMemoryProjection(row))
            let now = Date()
            guard record.id == id, includingNoncurrent || MemoryRecallScoring.hasStarted(validFrom: record.validFrom, at: now),
                  let disclosure = MemoryRecordDisclosurePolicy.classify(record, at: now, includingNoncurrent: includingNoncurrent),
                  disclosure.permits(surface: surface, personaID: nil),
                  MemoryCandidateQuality.isDurableCandidate(text: record.text),
                  try !Self.isTombstoned(content: record.text, in: db) else { return nil }
            guard !Self.metadataFlag(record.extras, Self.pendingAdmissionKey) else {
                throw ToolFailureError("This memory is awaiting admission checks and cannot be recalled yet.", effects: .none,
                    nextCall: ToolFailureError.call("app", ["page": .string("memories")]), code: "memory_admission_pending",
                    instruction: "Check memory admission progress before recalling this record again.", recovery: .inspect)
            }
            return record
        }
    }

    func checkedRecallRows(_ candidates: [ScoredMemoryRecord], surface: String?, persona: String?,
                           past: Bool) async throws -> [ScoredMemoryRecord] {
        guard !candidates.isEmpty else { return [] }
        return try await dbPool.read { db in
            let keys = String(decoding: try JSONEncoder().encode(candidates.map { $0.record.id }), as: UTF8.self)
            let rows = try Row.fetchAll(db, sql: """
                SELECT \(Self.memoryProjectionColumns) FROM memories WHERE id IN (SELECT value FROM json_each(?))
                """, arguments: [keys]).map(Self.decodeMemoryProjection)
            let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, MemoryRecord(stored: $0)) })
            let now = Date()
            return candidates.compactMap { candidate -> ScoredMemoryRecord? in
                guard let record = byID[candidate.record.id], record.text == candidate.record.text,
                      record.memoryKind == candidate.record.memoryKind, record.evidence == candidate.record.evidence,
                      MemoryPersonNames.read(metadata: record.extras, evidence: record.evidence, text: record.text)
                        == MemoryPersonNames.read(metadata: candidate.record.extras, evidence: record.evidence, text: record.text),
                      !Self.metadataFlag(record.extras, Self.pendingAdmissionKey),
                      MemoryRecallScoring.hasStarted(validFrom: record.validFrom, at: now),
                      let disclosure = MemoryRecordDisclosurePolicy.classify(record, at: now, past: past),
                      disclosure.permits(surface: surface, personaID: persona)
                else { return nil }
                return ScoredMemoryRecord(record: record, score: candidate.score)
            }
        }
    }

    struct PassageKey: Hashable, Sendable {
        let row: Int
        let ordinal: Int
    }

    struct RankedMemory: Sendable {
        let memory: StoredMemory
        let similarity: Double
        let passage: String?
    }

    struct RecallCache: Sendable {
        let candidates: [StoredMemory]
        let lexical: MemoryRecallScoring.LexicalIndex
        let disclosure: [MemoryDisclosureClassification?]
        let matrices: [Int: VectorMatrix<Int>]
        let passages: [Int: [String]]
        let passageMatrices: [Int: VectorMatrix<PassageKey>]
        let corpusGeneration: Int64
        let embeddingEpoch: String?
    }

    static func recallGeneration(in db: Database) throws -> Int64 {
        guard let value = try Int64.fetchOne(db, sql:
            "SELECT value FROM memory_metadata WHERE key = 'recall_generation'") else {
            throw MemoryStorageError.databaseUnavailable("Recall generation is missing.")
        }
        return value
    }

    func invalidateRecallCache() {
        recallRead.write { recallCache = nil }
    }

    func recallCandidates(
        queryEpoch: MemoryEmbeddingEpoch?
    ) async throws -> RecallCache {
        let snapshot = try await recallRead.read {
            let (activeEpoch, corpusGeneration) = try await dbPool.read { db in
                let epoch = try Self.embeddingEpochState(in: db).activeEpoch
                let version = try Self.recallGeneration(in: db)
                return (epoch, version)
            }
            let found = if let cache = recallCache,
               cache.corpusGeneration == corpusGeneration,
               cache.embeddingEpoch == activeEpoch {
                cache
            } else {
                try await dbPool.read { db -> RecallCache in
                    let activeEpoch = try Self.embeddingEpochState(in: db).activeEpoch
                    let corpusGeneration = try Self.recallGeneration(in: db)
                    var sql = """
                        SELECT * FROM memories
                        WHERE embedding IS NOT NULL
                          AND status = 'active'
                          AND lifecycle NOT IN \(MemoryLifecycle.recallExcludedSQL)
                    """
                    var arguments: StatementArguments = []
                    if let activeEpoch {
                        sql += " AND embedding_epoch = ?"
                        arguments = [activeEpoch]
                    }
                    sql += " ORDER BY rowid"
                    let rows = try Row.fetchCursor(db, sql: sql, arguments: arguments)
                    var candidates: [StoredMemory] = []
                    while let row = try rows.next() { candidates.append(try Self.decodeMemory(row)) }
                    let documents = candidates.map(MemoryRecallScoring.LexicalDocument.init)
                    let vectors = candidates.enumerated().compactMap { index, candidate -> (Int, VectorReading)? in
                        guard let values = candidate.embedding, let vector = VectorReading(values) else { return nil }
                        return (index, vector)
                    }
                    let told = try Self.passages(in: db)
                    var passages: [Int: [String]] = [:], passageVectors: [(PassageKey, VectorReading)] = []
                    for (index, candidate) in candidates.enumerated() {
                        guard let own = told[candidate.id] else { continue }
                        passages[index] = own.map(\.text)
                        for (ordinal, passage) in own.enumerated() where passage.epoch == candidate.embeddingEpoch {
                            if let vector = VectorReading(passage.vector) { passageVectors.append((PassageKey(row: index, ordinal: ordinal), vector)) }
                        }
                    }
                    return RecallCache(
                        candidates: candidates,
                        lexical: MemoryRecallScoring.LexicalIndex(documents),
                        disclosure: candidates.map { memory in
                            guard !Self.metadataFlag(memory.metadata, Self.pendingAdmissionKey) else { return nil }
                            return MemoryRecordDisclosurePolicy.classify(MemoryRecord(stored: memory), past: true)
                        },
                        matrices: VectorMatrix.grouped(vectors, centering: false),
                        passages: passages,
                        passageMatrices: VectorMatrix.grouped(passageVectors, centering: false),
                        corpusGeneration: corpusGeneration,
                        embeddingEpoch: activeEpoch
                    )
                }
            }
            if let epoch = found.embeddingEpoch, queryEpoch?.rawValue != epoch {
                throw MemoryStorageError.embeddingEpochMismatch(expected: epoch, actual: queryEpoch?.rawValue)
            }
            return found
        } publish: { snapshot in
            recallCache = snapshot.candidates.count <= 50_000 ? snapshot : nil
        }
        return snapshot
    }


    static func rankedRecall(
        readings: [(embedding: [Float], text: String?)],
        persona: String?,
        surface: String?,
        past: Bool,
        cache: RecallCache
    ) throws -> [RankedMemory] {
        let vectors = try readings.map { reading in
            guard let vector = VectorReading(reading.embedding) else {
                throw MemoryStorageError.embeddingActivationInvalid(
                    .unusableCandidate, "semantic recall query has no usable vector"
                )
            }
            return vector
        }
        let now = Date()
        let candidates = cache.candidates.indices.filter { index in
            let memory = cache.candidates[index]
            return (persona == nil || memory.personaId == persona)
                && MemoryRecallScoring.hasStarted(validFrom: memory.validFrom, at: now)
                && (past || MemoryRecordDisclosurePolicy.isTemporallyEligible(validTo: memory.validTo, at: now))
        }
        let readable = candidates.filter { cache.disclosure[$0]?.permits(surface: surface, personaID: persona) == true }
        let lexicalRows = readable.count == cache.candidates.count ? nil : Set(readable)
        let groups = Dictionary(grouping: vectors.indices, by: { vectors[$0].width })
        var best: [String: RankedMemory] = [:]
        for (width, indices) in groups {
            guard let matrix = cache.matrices[width] else { continue }
            let queries = indices.map { vectors[$0] }
            let batch = matrix.score(queries)
            let passageMatrix = cache.passageMatrices[width]
            let passageBatch = passageMatrix?.score(queries)
            for (column, index) in indices.enumerated() {
                try Task.checkCancellation()
                let lexical = cache.lexical.scores(
                    queryTerms: MemoryRecallScoring.lexicalContentTerms(readings[index].text), rows: lexicalRows)
                var nearest: [Int: (ordinal: Int, cosine: Double)] = [:]
                if let passageMatrix, let cosines = passageBatch?.cosines[column] {
                    for row in cosines.indices {
                        let key = passageMatrix.id(at: row)
                        if let held = nearest[key.row], (held.cosine, key.ordinal) >= (cosines[row], held.ordinal) { continue }
                        nearest[key.row] = (key.ordinal, cosines[row])
                    }
                }
                let dense = candidates.compactMap { index -> (index: Int, similarity: Double, passage: String?)? in
                    guard let row = matrix.index[index] else { return nil }
                    let whole = batch.cosines[column][row]
                    guard let part = nearest[index], part.cosine > whole else { return (index, whole, nil) }
                    return (index, part.cosine, cache.passages[index]?[part.ordinal])
                }
                let maximum = lexical.max() ?? 0
                let weight = MemoryRecallScoring.lexicalBoostWeight(denseSimilarities: dense.map(\.similarity))
                for hit in dense {
                    let memory = cache.candidates[hit.index]
                    let boost = maximum > 0 && hit.index < lexical.count ? weight * (lexical[hit.index] / maximum) : 0
                    let decay = MemoryRecallScoring.recallRecencyFactor(
                        kind: MemoryRecallScoring.kind(of: memory.metadata), updatedAt: memory.updatedAt, now: now)
                    let score = (hit.similarity + boost) * decay * MemoryLifecycle.rankingFactor(memory.lifecycle)
                    if let held = best[memory.id], held.similarity >= score { continue }
                    best[memory.id] = RankedMemory(memory: memory, similarity: score, passage: hit.passage)
                }
            }
        }
        return best.values.sorted { ($0.similarity, $1.memory.id) > ($1.similarity, $0.memory.id) }
    }
}
