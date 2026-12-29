import MindCore
import SenseCore
import Foundation
import NativeAgentCore
import DeskCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `NativeContextFlowRuntime+QueryEmbedding.swift` | `NativeContextFlowRuntime`: actor-owned joined embeddings and epoch-checked cache |

extension NativeContextFlowRuntime {
    public func beginQueryEmbedding(_ text: String, incoming: Turn?) async -> ContextQueryEmbeddingTicket? {
        let epoch = semanticQueryEpoch
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        let configuration: NativeContextFlowConfiguration
        do { configuration = try resolvedConfiguration().get() }
        catch { return ContextQueryEmbeddingTicket(unavailable: error.localizedDescription) }
        guard lifecycle == nil else {
            return configuration.mode == .active
                ? ContextQueryEmbeddingTicket(unavailable: "memory search is still starting")
                : nil
        }
        guard let coordinator else {
            return configuration.mode == .active
                ? ContextQueryEmbeddingTicket(unavailable: "memory search is still starting")
                : nil
        }
        guard await coordinator.mode == .active,
              let memory = memoryRuntime else { return nil }
        guard epoch == semanticQueryEpoch, lifecycle == nil, self.coordinator === coordinator,
              !Task.isCancelled else {
            return ContextQueryEmbeddingTicket(unavailable: Self.retiredSemanticQueryCause)
        }
        guard let runtime = await memory.embeddingRuntimeSnapshot() else {
            return ContextQueryEmbeddingTicket(unavailable: "the memory-search runtime is unavailable")
        }
        guard runtime.effectiveBackend != ManagedEmbeddingProvider.failClosedBackend else {
            return ContextQueryEmbeddingTicket(unavailable: runtime.lastLoadError
                ?? "the memory-search backend is unavailable")
        }
        guard runtime.coreMLLoaded
                || runtime.effectiveBackend == ManagedEmbeddingProvider.mockBackend else {
            return ContextQueryEmbeddingTicket(unavailable: runtime.lastLoadError
                ?? "the memory-search model is not loaded")
        }
        guard epoch == semanticQueryEpoch, lifecycle == nil, self.coordinator === coordinator,
              !Task.isCancelled else {
            return ContextQueryEmbeddingTicket(unavailable: Self.retiredSemanticQueryCause)
        }
        let normalized = query.split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .lowercased()
        let names: MemoryRecallQueryExpansion.Names?
        do {
            names = try incoming.map { _ in
                try MemoryRecallQueryExpansion.names(
                    storeDirectory: dataRoot.appendingPathComponent("memory", isDirectory: true))
            }
        } catch {
            return ContextQueryEmbeddingTicket(
                unavailable: "Saved identity is unreadable: \(error.localizedDescription). \(PersonaCompiler.profileRepairInstruction)")
        }
        let whole = await memory.queryPassages(of: query)
        let asked = Self.spread(whole), unasked = whole.count - asked.count
        guard epoch == semanticQueryEpoch, !Task.isCancelled else {
            return ContextQueryEmbeddingTicket(unavailable: Self.retiredSemanticQueryCause)
        }
        let participants = names.map { [$0.agent, $0.user].compactMap { $0 } } ?? []
        guard let embeddingEpoch = runtime.embeddingEpoch else {
            return ContextQueryEmbeddingTicket(unavailable: "the memory-search model named no vector space")
        }
        let key = ContextStableID.digest(parts: [
            "semantic-query-v4",
            embeddingEpoch,
            normalized,
        ] + asked + ["participants"] + participants)
        if var cached = semanticQueryCache[key] {
            for (passage, vector) in zip(asked, cached.readings.message) { cached.passages[Data(passage.utf8)] = vector }
            touchSemanticQueryCacheKey(key)
            let ticket = ContextQueryEmbeddingTicket()
            ticket.publish(cached)
            return ticket
        }
        if let pending = semanticQueryTickets[key] { return pending }

        guard semanticQueryTasks.count < Self.maximumConcurrentSemanticQueries else {
            return ContextQueryEmbeddingTicket(unavailable: "\(Self.maximumConcurrentSemanticQueries) query embeddings are already in flight")
        }
        let ticket = ContextQueryEmbeddingTicket()
        semanticQueryTickets[key] = ticket
        let modelID = runtime.modelId
        let taskID = UUID()
        let turn = incoming, passages = asked, skipped = unasked
        semanticQueryTasks[taskID] = Task(priority: .userInitiated) { [weak self, memory] in
            let result: Result<ContextQueryEmbeddingValue, Error>
            var refused = 0
            do {
                let keys = passages.map { Data($0.utf8) }
                var seen = Set<Data>()
                let unique = keys.indices.filter { seen.insert(keys[$0]).inserted }
                let read = try await Self.read(unique.map { passages[$0] }, of: memory, epoch: embeddingEpoch)
                var byText: [Data: [Float]] = [:]
                for (index, vector) in zip(unique, read.vectors) { byText[keys[index]] = vector }
                let ordered = keys.map { byText[$0] }
                refused = ordered.count { $0 == nil }
                var value = ContextQueryEmbeddingValue(
                    readings: ContextQueryReadings(message: ordered.compactMap { $0 }),
                    participants: participants, modelFingerprint: embeddingEpoch, modelID: modelID)
                value.passages = byText
                guard value.isUsable else {
                    throw NativeSemanticQueryError(detail: read.refusal ?? "The query batch contains malformed readings.")
                }
                if refused + skipped > 0 {
                    TurnTraceBus.fireFromContext(kind: "context.query.coverage", payload: .object([
                        "passages": .int(Int64(passages.count + skipped)), "refused": .int(Int64(refused)), "notAsked": .int(Int64(skipped)),
                        "cause": read.refusal.map(JSONValue.string) ?? .null]), turn: turn)
                }
                result = .success(value)
            } catch { result = .failure(error) }
            await self?.completeSemanticQuery(key: key, taskID: taskID, epoch: epoch, whole: refused == 0, result: result)
        }
        return ticket
    }

    private static let maximumPassages = 24
    private static let batchPassages = 8

    private static func spread(_ passages: [String]) -> [String] {
        guard passages.count > maximumPassages else { return passages }
        return (0..<maximumPassages).map { passages[$0 * (passages.count - 1) / (maximumPassages - 1)] }
    }

    private nonisolated static func read(_ texts: [String], of memory: MemoryStore, epoch: String) async throws
        -> (vectors: [[Float]?], refusal: String?) {
        var vectors: [[Float]?] = [], refusal: String?
        var parts = stride(from: 0, to: texts.count, by: batchPassages).map { Array(texts[$0...].prefix(batchPassages)) }[...]
        while let part = parts.popFirst() {
            try Task.checkCancellation()
            let batch: MemoryEmbeddingBatch
            do { batch = try await memory.embedQueriesWithEpoch(part) }
            catch is CancellationError { throw CancellationError() }
            catch {
                refusal = error.localizedDescription
                if part.count == 1 { vectors.append(nil) } else { parts = (part.map { [$0] } + parts)[...] }
                continue
            }
            guard batch.epoch.rawValue == epoch, batch.vectors.count == part.count else {
                throw NativeSemanticQueryError(detail: "The query batch has incomplete readings or a changed vector space.")
            }
            vectors += batch.vectors.map { vector -> [Float]? in
                guard !vector.isEmpty, vector.allSatisfy(\.isFinite) else {
                    refusal = "The memory-search model returned a malformed reading."
                    return nil
                }
                return vector
            }
        }
        return (vectors, refusal)
    }

    private func completeSemanticQuery(
        key: String, taskID: UUID, epoch: UInt64, whole: Bool,
        result: Result<ContextQueryEmbeddingValue, Error>
    ) {
        semanticQueryTasks[taskID] = nil
        guard epoch == semanticQueryEpoch else { return }
        let ticket = semanticQueryTickets.removeValue(forKey: key)
        switch result {
        case .failure(let error):
            ticket?.fail("Query embedding failed: \(error.localizedDescription)")
        case .success(let value):
            if whole { cacheSemanticQuery(value, key: key) }
            ticket?.publish(value)
        }
    }

    private func cacheSemanticQuery(_ value: ContextQueryEmbeddingValue, key: String) {
        var cached = value
        cached.passages = [:]
        semanticQueryCache[key] = cached
        touchSemanticQueryCacheKey(key)
        while semanticQueryCacheOrder.count > 32 {
            let evicted = semanticQueryCacheOrder.removeFirst()
            semanticQueryCache[evicted] = nil
        }
    }

    private func touchSemanticQueryCacheKey(_ key: String) {
        semanticQueryCacheOrder.removeAll { $0 == key }
        semanticQueryCacheOrder.append(key)
    }
}

extension NativeContextFlowRuntime {
    public func selected(_ candidates: [ContextAtomDraft], hearing words: String, rarity: [String: Double], reading: ContextQueryEmbeddingValue) async throws -> Set<ContextAtomID> {
        guard let coordinator else { throw ContextTurnPreparationError.coordinatorNotStarted }
        return try await coordinator.selected(candidates, hearing: words, rarity: rarity, reading: reading)
    }
}
