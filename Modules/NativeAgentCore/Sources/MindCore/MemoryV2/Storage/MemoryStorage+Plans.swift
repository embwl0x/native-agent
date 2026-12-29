import Foundation
import GRDB
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MemoryStorage+Plans.swift` | `MemoryPlan`: what someone said they will do or are counting on, each with its words, what would end it, who has the move, its day or time if it has one, who said it, when and where, and what broke or ended it; the ones still standing, and the ones something ended on a day |

public struct MemoryPlan: Sendable, Equatable {
    public let id: String
    public let statement: String
    public let words: String
    public let ends: String
    public let move: String?
    public let due: MemoryDueDateStamp.Due?
    package let expires: Date?
    public let speaker: String?
    public let saidAt: Date?
    public let said: String?
    package let broke: MemoryEnding?
    package let ended: MemoryEnding?
}

extension MemoryStorage {
    package func standingPlans(at now: Date = Date(), shownTo surface: String? = nil) async throws -> [MemoryPlan] {
        try await plans { memory in
            guard let surface else { return MemoryRecordDisclosurePolicy.isTemporallyEligible(validTo: memory.validTo, at: now) }
            return MemoryRecallScoring.hasStarted(validFrom: memory.validFrom, at: now)
                && MemoryRecordDisclosurePolicy.classify(MemoryRecord(stored: memory), at: now)?.permits(surface: surface, personaID: nil) == true
        }.filter { $0.due.map { $0.dayEnds > now } != false }
    }

    package func plansEnded(on day: Date, calendar: Calendar) async throws -> [MemoryPlan] {
        try await plans { MemoryRecord(stored: $0).hasEnded() }.filter { $0.ended.map { calendar.isDate($0.at, inSameDayAs: day) } == true }
    }

    static let planPredicate = """
        status = 'active' AND CASE WHEN json_valid(metadata_json) THEN
            \(MemoryStorage.missingRoots) OR json_type(metadata_json, '$.\(MemoryDueDateStamp.dueAtKey)') IS NOT NULL
            OR json_type(metadata_json, '$.\(MemoryDueDateStamp.dueWordsKey)') IS NOT NULL
        ELSE 1 END
        """

    private func plans(where holds: @escaping @Sendable (StoredMemory) -> Bool) async throws -> [MemoryPlan] {
        try await dbPool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT \(Self.memoryProjectionColumns) FROM memories
                WHERE \(Self.planPredicate)
                """).compactMap { row -> MemoryPlan? in
                let memory = try Self.decodeMemoryProjection(row)
                guard MemoryLifecycle.isRecallEligible(memory.lifecycle), !Self.metadataFlag(memory.metadata, Self.pendingAdmissionKey),
                      let fields = memory.metadata?.objectValue, holds(memory) else { return nil }
                let due = MemoryDueDateStamp.due(in: memory.metadata), named = fields[MemoryDueDateStamp.dueWordsKey]?.nonemptyString
                guard due != nil || named != nil else { return nil }
                let evidence = memory.evidence?.objectValue
                let session = evidence?["session_id"]?.nonemptyString, message = evidence?["message_id"]?.nonemptyString
                let words = named ?? memory.content
                return MemoryPlan(id: memory.id, statement: memory.content, words: words,
                    ends: fields[MemoryDueDateStamp.endsKey]?.nonemptyString ?? words, move: fields[MemoryDueDateStamp.moveKey]?.nonemptyString,
                    due: due, expires: memory.validTo.flatMap(MemoryRecallScoring.parseTimestamp), speaker: evidence?["speaker"]?.stringValue,
                    saidAt: memory.observedAt.flatMap(MemoryRecallScoring.parseTimestamp),
                    said: session.map { session in message.map { "message:" + session + "/" + $0 } ?? "chat:" + session },
                    broke: MemoryEnding.broke(in: memory.metadata), ended: MemoryEnding.fromTheWorld(in: memory.metadata))
            }.sorted {
                ($0.due?.at ?? .distantFuture, $1.saidAt ?? .distantPast, $0.id) < ($1.due?.at ?? .distantFuture, $0.saidAt ?? .distantPast, $1.id)
            }
        }
    }
}
