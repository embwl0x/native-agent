import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import GRDB
// Blueprint: | `MemoryStore+SelfStanding.swift` | `MemoryStore.hold`, `MemoryStore.rest`: what the agent knows moves between held in mind and recalled, and stays itself |

extension SelfInMind {
    public struct Held: Sendable {
        public struct StillRecalled: Sendable, Equatable {
            public let id: String
            public let why: String
        }

        public let change: Change
        public let graduated: [String]
        public let stillRecalled: [StillRecalled]
    }

    public struct Rested: Sendable {
        public let change: Change
        public let memory: MemoryRecord
        public let heldSince: String
    }

    public struct Passing: Sendable, Equatable {
        public let part: Part
        public let leftAt: String?
        public let leftBy: String?
        public let leftReason: String?

        public var at: String { leftAt ?? part.arrivedAt }
    }

    public enum PassageError: Error, Equatable {
        case empty
        case notHeld
        case heldMoreThanOnce(Int)
    }

    public static let restedMemoryPrefix = "self-rested:"

    static func passageWords(_ passage: String) -> [String] {
        blocks(passage).map(words).filter { !$0.isEmpty }
    }

    static func passageStart(_ wanted: [String], in held: [String]) throws -> Int {
        guard !wanted.isEmpty else { throw PassageError.empty }
        let starts = held.indices.filter { start in
            start + wanted.count <= held.count && Array(held[start..<start + wanted.count]) == wanted
        }
        guard let start = starts.first else { throw PassageError.notHeld }
        guard starts.count == 1 else { throw PassageError.heldMoreThanOnce(starts.count) }
        return start
    }

    static func gap(after block: String) -> Substring {
        block[(block.lastIndex { !$0.isWhitespace }.map { block.index(after: $0) } ?? block.startIndex)...]
    }

    public static func resting(_ passage: String, in text: String) throws -> String {
        let wanted = passageWords(passage)
        var kept = blocks(text)
        let start = try passageStart(wanted, in: kept.map(words))
        let end = start + wanted.count
        let ending = String(gap(after: kept[end - 1]))
        let reachesEnd = end == kept.count
        kept.removeSubrange(start..<end)
        if reachesEnd, start > 0 {
            let last = kept[start - 1]
            kept[start - 1] = String(last.dropLast(gap(after: last).count)) + ending
        }
        return kept.joined()
    }
}

extension MemoryStore {
    public func hold(
        document: String,
        from memories: [String],
        reason: String,
        context: MemoryWriteContext,
        _ change: @Sendable @escaping (_ current: String?) throws -> String?
    ) async throws -> SelfInMind.Held {
        try await ensureCanonicalAttachment()
        guard let storage else { throw MemoryV2Error.storageUnavailable }
        var ids: [String] = []
        for raw in memories {
            let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !id.isEmpty, !ids.contains(id) { ids.append(id) }
        }
        var sources: [(id: String, content: String)] = []
        for id in ids {
            guard let row = try await storage.memory(id: id), row.status == "active",
                  MemoryLifecycle.isRecallEligible(row.lifecycle),
                  !MemoryStorage.metadataFlag(row.metadata, MemoryStorage.pendingAdmissionKey),
                  MemoryRecallScoring.hasStarted(validFrom: row.validFrom, at: Date()) else {
                throw ToolFailureError(
                    "Memory \(id) is not one you recall now, so there is nothing of it to take into mind. Nothing was changed.",
                    argumentPath: "from", effects: .none, code: "memory_not_recalled", status: .refused,
                    instruction: "Name memories you recall now (memory.recall or memory.list gives their ids), or leave from out.",
                    recovery: .correctArguments)
            }
            sources.append((id, row.content))
        }
        let mind = try await MemoryStore.selfStorage(dataRoot: storage.dataRoot)
        let changed = try await mind.changeSelf(
            document: document, by: .agent,
            origin: ids.isEmpty ? nil : ids.map { "memory:" + $0 }.joined(separator: " "),
            reason: reason, change)
        guard !changed.arrived.isEmpty else {
            return SelfInMind.Held(change: changed, graduated: [], stillRecalled: sources.map {
                .init(id: $0.id, why: "nothing new arrived in mind")
            })
        }
        let settled = await Task { () -> (graduated: [String], stillRecalled: [SelfInMind.Held.StillRecalled]) in
            var graduated: [String] = []
            var stillRecalled: [SelfInMind.Held.StillRecalled] = []
            for source in sources {
                do {
                    let patch = MemoryPatch(
                        update: .object(["lifecycle": .string(MemoryLifecycle.graduated)]), embedding: nil, epoch: nil)
                    let updated = try await storage.updateMemory(id: source.id, patch: patch, expectedContent: source.content, onlyIf: {
                        $0.status == "active" && MemoryLifecycle.isRecallEligible($0.lifecycle)
                    }, context: context)
                    if updated != nil {
                        graduated.append(source.id)
                    } else {
                        stillRecalled.append(.init(id: source.id, why: "it changed or was removed while it was being taken into mind"))
                    }
                } catch {
                    stillRecalled.append(.init(id: source.id, why: error.localizedDescription))
                }
            }
            return (graduated, stillRecalled)
        }.value
        return SelfInMind.Held(change: changed, graduated: settled.graduated, stillRecalled: settled.stillRecalled)
    }

    public func rest(
        document: String,
        passage: String,
        because: String,
        by author: SelfInMind.Author = .agent,
        context: MemoryWriteContext
    ) async throws -> SelfInMind.Rested {
        try await ensureCanonicalAttachment()
        guard let storage else { throw MemoryV2Error.storageUnavailable }
        let mind = try await MemoryStore.selfStorage(dataRoot: storage.dataRoot)
        let parts = try await mind.selfInMind(persona: SelfInMind.canonical)
            .filter { $0.document == document }.sorted { $0.position < $1.position }
        let wanted = SelfInMind.passageWords(passage)
        let start: Int
        do {
            start = try SelfInMind.passageStart(wanted, in: parts.map { SelfInMind.words($0.text) })
        } catch let error as SelfInMind.PassageError {
            throw Self.passageRefusal(error, document: document)
        }
        let resting = Array(parts[start..<start + wanted.count])
        let leaving = resting.map(\.id)
        let heldSince = resting.map(\.arrivedAt).min() ?? resting[0].arrivedAt
        let id = SelfInMind.restedMemoryPrefix + leaving[0]
        let why = because.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = wanted.joined(separator: "\n\n")
        let memory: MemoryRecord
        if let kept = try await authorityRecord(id: id) {
            guard Self.restedParts(kept) == leaving else {
                throw ToolFailureError(
                    "An earlier rest that did not finish saved part of this passage as memory \(id): \"\(kept.text)\". Nothing was changed.",
                    argumentPath: "passage", effects: .none, code: "passage_rest_unfinished", status: .refused,
                    instruction: "Rest exactly what that memory holds first; then rest the remainder of the passage.",
                    recovery: .correctArguments)
            }
            memory = kept
        } else {
            memory = try await storeWithOutcome(
                content: words,
                source: SelfInMind.restedMemoryPrefix + document,
                metadata: .object([
                    "kind": .string(MemoryKindStamp.genericCommitKind),
                    "valid_from": .string(heldSince),
                    "rested_from": .object([
                        "document": .string(document),
                        "parts": .array(leaving.map { .string($0) }),
                        "held_since": .string(heldSince),
                        "because": .string(why),
                        "words": .string(words),
                    ]),
                ]),
                supersedes: [], corrects: nil, correctionReason: nil, id: id, context: context).record
        }
        guard memory.status == "active", MemoryLifecycle.isRecallEligible(memory.lifecycle) else {
            throw ToolFailureError(
                "Memory does not keep this passage (memory \(memory.id) is not recalled), so it stays held in \(document).",
                argumentPath: "passage", effects: .none, code: "passage_not_kept", status: .refused,
                instruction: "Leave the passage held, or remove it with persona.write if it should not be kept at all.",
                recovery: .terminal)
        }
        guard !MemoryStorage.metadataFlag(memory.extras, MemoryStorage.pendingAdmissionKey) else {
            throw ToolFailureError(
                "The passage is saved as memory \(memory.id), but memory has not finished admitting it, so it stays held in \(document) for now.",
                argumentPath: "passage", effects: .occurred, code: "passage_rest_pending", status: .failed,
                instruction: "Rest the same passage again once memory search is available; the same memory is kept.",
                recovery: .reconcile)
        }
        let changed: SelfInMind.Change
        do {
            changed = try await mind.changeSelf(
                document: document, by: author, reason: "rested as memory \(memory.id)" + (why.isEmpty ? "" : ": " + why),
                leaving: leaving
            ) { current in
                try SelfInMind.resting(passage, in: current ?? "")
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ToolFailureError(
                "The passage is saved as memory \(memory.id), but it did not leave \(document): "
                    + (error is SelfInMind.PassageError ? "the document changed meanwhile." : "\(error)"),
                argumentPath: "passage", effects: .occurred, code: "passage_still_held", status: .failed,
                instruction: "Read \(document) and rest the passage again as it stands now; the same memory is kept.",
                recovery: .reconcile)
        }
        return SelfInMind.Rested(change: changed, memory: memory, heldSince: heldSince)
    }

    private static func restedParts(_ memory: MemoryRecord) -> [String]? {
        guard case .object(let extras)? = memory.extras, case .object(let rested)? = extras["rested_from"],
              case .array(let parts)? = rested["parts"] else { return nil }
        return parts.compactMap { if case .string(let id) = $0 { id } else { nil } }
    }

    private static func passageRefusal(_ error: SelfInMind.PassageError, document: String) -> ToolFailureError {
        switch error {
        case .empty:
            ToolFailureError(
                "The passage has no words. Nothing was changed.", argumentPath: "passage", effects: .none,
                code: "passage_empty", status: .refused, instruction: "Give the paragraph to rest, exactly as \(document) holds it.",
                recovery: .correctArguments)
        case .notHeld:
            ToolFailureError(
                "\(document) does not hold that passage as whole paragraphs. Nothing was changed.", argumentPath: "passage",
                effects: .none, code: "passage_not_held", status: .refused,
                instruction: "Read \(document) and give one paragraph, or consecutive paragraphs, exactly as held.",
                recovery: .correctArguments)
        case .heldMoreThanOnce(let count):
            ToolFailureError(
                "\(document) holds that passage \(count) times. Nothing was changed.", argumentPath: "passage",
                effects: .none, code: "passage_held_more_than_once", status: .refused,
                instruction: "Include the paragraph before or after it so the passage names one place.",
                recovery: .correctArguments)
        }
    }
}

extension MemoryStorage {
    public func selfPassings(persona: String = SelfInMind.canonical, limit: Int) async throws -> [SelfInMind.Passing] {
        try await dbPool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT id, persona, document, position, text, author, origin, arrived_at, left_at, left_by, left_reason
                FROM self_in_mind AS part WHERE persona = ?
                  AND NOT (author = 'account' AND left_at IS NULL AND arrived_at = (
                      SELECT MIN(first.arrived_at) FROM self_in_mind AS first
                      WHERE first.persona = part.persona AND first.document = part.document))
                  AND NOT (origin IS 'genesis' AND left_at IS NULL)
                  AND author <> 'memory' AND left_by IS NOT 'memory'
                ORDER BY COALESCE(left_at, arrived_at) DESC, id DESC LIMIT ?
                """, arguments: [persona, limit]).map { row in
                let author: String = row["author"]
                guard let by = SelfInMind.Author(rawValue: author) else {
                    throw MemoryV2Error.underlying("self_in_mind holds an unknown author: \(author)")
                }
                return SelfInMind.Passing(
                    part: SelfInMind.Part(
                        id: row["id"], persona: row["persona"], document: row["document"], position: row["position"],
                        text: row["text"], author: by, origin: row["origin"], arrivedAt: row["arrived_at"]),
                    leftAt: row["left_at"], leftBy: row["left_by"], leftReason: row["left_reason"])
            }
        }
    }
}
