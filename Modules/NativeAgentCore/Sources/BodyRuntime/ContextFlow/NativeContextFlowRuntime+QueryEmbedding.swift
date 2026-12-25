import MindCore
import SenseCore
import Foundation
import NativeAgentCore
import DeskCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `NativeContextFlowRuntime+QueryEmbedding.swift` | `NativeContextFlowRuntime`: actor-owned joined embeddings and epoch-checked cache |

extension NativeContextFlowRuntime {
    public func beginQueryEmbedding(_ text: String, incoming: (turn: Turn, ownWords: String?)?) async -> ContextQueryEmbeddingTicket? {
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
        func namedReading(_ words: String) -> String? {
            guard let incoming, let names else { return nil }
            return MemoryRecallQueryExpansion.rewriteIncoming(words, names: names, turn: incoming.turn)
        }
        let own = (incoming?.ownWords).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty || $0 == query ? nil : $0 }
        let named = incoming?.ownWords == nil ? namedReading(query) : nil
        var asked: [(kind: ContextMemoryRecallScore.Reading, text: String)] = [], unasked = 0
        let wanted: [(kind: ContextMemoryRecallScore.Reading, words: String?)] = [
            (.message, query), (.messageNamed, named), (.ownWords, own), (.ownWordsNamed, own.flatMap { namedReading($0) }),
        ]
        for (kind, words) in wanted {
            guard let words else { continue }
            let passages = await memory.queryPassages(of: words)
            let spread = Self.spread(passages)
            unasked += passages.count - spread.count
            asked += spread.map { (kind: kind, text: $0) }
        }
        guard epoch == semanticQueryEpoch, !Task.isCancelled else {
            return ContextQueryEmbeddingTicket(unavailable: Self.retiredSemanticQueryCause)
        }
        let participants = names.map { [$0.agent, $0.user].compactMap { $0 } } ?? []
        guard let embeddingEpoch = runtime.embeddingEpoch else {
            return ContextQueryEmbeddingTicket(unavailable: "the memory-search model named no vector space")
        }
        let key = ContextStableID.digest(parts: [
            "semantic-query-v3",
            embeddingEpoch,
            normalized,
        ] + asked.flatMap { [$0.kind.rawValue, $0.text] } + ["participants"] + participants)
        if let cached = semanticQueryCache[key] {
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
        let turn = incoming?.turn, passages = asked, skipped = unasked
        semanticQueryTasks[taskID] = Task(priority: .userInitiated) { [weak self, memory] in
            let result: Result<ContextQueryEmbeddingValue, Error>
            var refused = 0
            do {
                let read = try await Self.read(passages.map(\.text), of: memory, epoch: embeddingEpoch)
                func vectors(_ kind: ContextMemoryRecallScore.Reading) -> [[Float]] {
                    zip(passages, read.vectors).compactMap { $0.kind == kind ? $1 : nil }
                }
                refused = read.vectors.count { $0 == nil }
                let value = ContextQueryEmbeddingValue(
                    readings: ContextQueryReadings(message: vectors(.message), messageNamed: vectors(.messageNamed),
                        ownWords: vectors(.ownWords), ownWordsNamed: vectors(.ownWordsNamed)),
                    participants: participants, modelFingerprint: embeddingEpoch, modelID: modelID)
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
        semanticQueryCache[key] = value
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
