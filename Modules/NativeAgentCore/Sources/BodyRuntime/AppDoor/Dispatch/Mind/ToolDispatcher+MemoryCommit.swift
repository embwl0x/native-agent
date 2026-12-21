import Foundation
import MindCore
import struct MindCore.MemoryRecord
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ToolDispatcher+MemoryCommit.swift` | Commit, correction, agreement and trace evidence |

extension ToolDispatcher {
    private func memoryTemporalData(_ record: MemoryRecord) -> [String: JSONValue] {
        let extras: [String: JSONValue] = [
            "valid_from": record.validFrom.map(JSONValue.string) ?? .null,
            "valid_to": record.validTo.map(JSONValue.string) ?? .null,
            "observed_at": record.observedAt.map(JSONValue.string) ?? .null,
        ]
        return Self.memoryHitTemporalData(MemoryRecallHit(score: 0, preview: "", extras: .object(extras)))
    }

    func impl_commit_memory(turn: Turn, invocation: ChatToolInvocation, input: CommitMemoryArgs) async throws -> JSONValue {
        let tellers = try PeerDataTaintDispatcher.commitTellers(input.provenanceArguments, turn: turn)
        let commit = try memoryCommitRequest(input, attested: tellers != nil)
        let supersedes = commit.supersedes, kind = commit.kind, text = commit.text, validatedTopics = commit.validatedTopics
        let telling = commit.telling, since = commit.since
        let meta = memoryCommitMetadata(turn: turn, input: input, commit: commit)

        let outcome: MemoryStore.WriteOutcome
        let corrects = input.corrects
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        let correctionReason = input.correctionReason
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        do {
            outcome = try await memoryV2.storeWithOutcome(
                content: text,
                source: "chat.commit_memory",
                metadata: .object(meta),
                supersedes: supersedes,
                corrects: corrects,
                correctionReason: correctionReason,
                context: .init(turn: turn, senseReads: invocation.senseRead?.senseReads ?? invocation.senseReads,
                               telling: tellers == nil ? (telling ?? MemoryRoot.Telling(how: .kept)) : nil, tellers: tellers)
            )
        } catch {
            return Self.memoryFailure(error)
        }

        let record = outcome.record
        invocation.reportCommittedID?("commit_memory", record.id)
        await emitMemoryCommitTrace(
            turn: turn,
            id: record.id,
            kind: record.memoryKind ?? kind ?? MemoryKindStamp.defaultKind,
            source: "chat.commit_memory",
            textLength: text.count
        )
        for id in outcome.superseded {
            await invocation.preparedContext?.recordAppliedMemoryCorrection(recordID: id, replacementID: record.id)
        }

        let trust = MemoryDataProvenance.reading(dataRoot: dataRoot, [record.extras])
        let firstKnown = MemoryDataProvenance.firstKnown(record.extras, trust: trust)
        var payload: [String: JSONValue] = [
            "status": .string("ok"),
            "effects": .string("occurred"),
            "id": .string(record.id),
            "layer": .string(record.layer ?? "semantic"),
            "kind": .string(record.memoryKind ?? kind ?? MemoryKindStamp.defaultKind),
            "since": firstKnown.map(JSONValue.string) ?? .null,
            "provenance": .string(MemoryDataProvenance.lead(record.extras, trust: trust)),
            "roots": MemoryDataProvenance.rootsJSON(record.extras, trust: trust),
        ]
        payload.merge(MemoryDataProvenance.fields(in: record.extras, trust: trust)) { current, _ in current }
        if input.validFrom != nil || input.validTo != nil {
            payload.merge(memoryTemporalData(record)) { current, _ in current }
        }
        let first = firstKnown.flatMap(MemoryRecallScoring.parseTimestamp)
        if let since, first.map({ abs($0.timeIntervalSince(since)) >= 1 }) != false {
            payload["since_note"] = .string("""
                These words were already kept, so they keep that memory's first time (\(firstKnown ?? "unreadable")); a time moves back only \
                for words no untrusted agent steered.
                """)
        }
        var archived = false
        switch outcome.disposition {
        case .saved: break
        case .pendingVector(let note): payload[MemoryStore.vectorPendingKey] = .string(note)
        case .archived:
            archived = true
            payload["archived"] = .bool(true)
        }
        if let corrects, !supersedes.contains(corrects) {
            let applied = outcome.superseded.contains(corrects)
            let pending = outcome.pendingSupersessions.contains(corrects)
            if applied || pending {
                payload["correction"] = .object([
                    "corrected_id": .string(corrects), "applied": .bool(applied), "pending_admission": .bool(pending),
                    "note": .string(applied
                        ? "Old memory marked corrected. It leaves ranked recall and what comes to mind; its record stays readable by id as history."
                        : "Replacement saved pending vector admission. Correction will apply atomically if the target still matches when admitted."),
                ])
            }
        }
        if !supersedes.isEmpty {
            let applied = outcome.superseded.filter { supersedes.contains($0) }
            let pending = outcome.pendingSupersessions.filter { supersedes.contains($0) }
            if !applied.isEmpty { payload["superseded"] = .array(applied.map(JSONValue.string)) }
            if !pending.isEmpty { payload["supersedes_once_admitted"] = .array(pending.map(JSONValue.string)) }
        } else if let validatedTopics {
            let agreements = await memoryExistingAgreements(turn: turn, record: record, validatedTopics: validatedTopics)
            payload.merge(agreements) { _, new in new }
        }
        if supersedes.isEmpty, corrects == nil, kind == "correction" || kind == "instruction" {
            let matches = await memoryPossibleMatches(turn: turn, record: record, text: text)
            payload.merge(matches) { _, new in new }
        }
        let savedTopics = Set(JSONValue.trimmedStringArray(Self.memoryMetadataValue(record.extras, key: "context_topics")).map { $0.lowercased() })
        let savedKind = record.memoryKind ?? kind
        let isAgreement = savedKind.map { MemoryKindStamp.agreementKinds.contains($0) } == true
        if let validatedTopics {
            let supplied = validatedTopics.compactMap(\.stringValue)
            let unsaved = supplied.filter { !savedTopics.contains($0.lowercased()) }
            if !unsaved.isEmpty {
                if isAgreement { payload["unsaved_context_topics"] = .array(unsaved.map(JSONValue.string)) }
                else { payload["unsaved_context_topic_count"] = .int(Int64(unsaved.count)) }
            }
            if isAgreement {
                let accepted = supplied.filter { savedTopics.contains($0.lowercased()) }
                payload["comes_to_mind_for"] = .array(accepted.map(JSONValue.string))
            }
        }
        if let savedKind, isAgreement, savedTopics.isEmpty, !archived {
            payload["scope_note"] = .string("""
                Without context_topics this \(savedKind) comes to mind when a message comes close to its own words. To have it \
                surface reliably on a topic, save it with context_topics naming that topic.
                """)
        }
        if let kind, MemoryKindStamp.agreementKinds.contains(kind), let savedKind = record.memoryKind, savedKind != kind,
           Self.memoryMetadataValue(record.extras, key: "pinned") == .bool(true) {
            payload["kind_note"] = .string("These words are a pinned memory, so they keep their kind \(savedKind); the save added its provenance.")
        }
        return .object(payload)
    }

    private func memoryCommitRequest(_ input: CommitMemoryArgs, attested: Bool) throws -> MemoryCommitRequest {
        var problems: [String] = []
        let ids = (input.supersedes ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        if ids.contains("") { problems.append("'supersedes' must be an array of non-empty memory ids") }
        let supersedes = Set(ids).sorted()
        let kind = input.kind
        let text = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { problems.append("'text' must be a non-empty string") }

        var validatedTopics: [JSONValue]?
        if let topics = input.contextTopics {
            do { validatedTopics = try MemoryCommitArguments.contextTopics(.array(topics.map(JSONValue.string)), kind: kind) }
            catch { problems.append(error.localizedDescription) }
        }
        func numeric(_ value: Double?, _ key: String, omitted: Double) -> Double {
            guard let value else { return omitted }
            guard value.isFinite, (0...1).contains(value) else {
                problems.append("'\(key)' must be a finite number in 0...1")
                return omitted
            }
            return value
        }
        let confidence = numeric(input.confidence, "confidence", omitted: 0.8)
        let importance = numeric(input.importance, "importance", omitted: 0.5)
        var telling: MemoryRoot.Telling?
        do {
            if !attested {
                telling = try Self.telling(how: input.provenance, by: input.provenanceBy, since: input.since,
                                           names: ("provenance", "provenance_by", "since"))
            }
        } catch let failure as ToolFailureError where !problems.isEmpty {
            problems.append(failure.message)
        }
        let since = telling?.since
        func validityDate(_ value: String?) -> Date? {
            guard let value, value.utf8.count <= 64 else { return nil }
            return MemoryRecallScoring.parseTimestamp(value)
        }
        let validFrom = validityDate(input.validFrom)
        let validTo = validityDate(input.validTo)
        if input.validFrom != nil, validFrom == nil { problems.append("'valid_from' must be an ISO-8601 date-time") }
        if input.validTo != nil, validTo == nil { problems.append("'valid_to' must be an ISO-8601 date-time") }
        if let validFrom, let validTo, validTo < validFrom { problems.append("'valid_to' must not precede 'valid_from'") }
        let hasCorrectionTarget = input.corrects.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } == true
        if let validFrom, validFrom > Date(), !supersedes.isEmpty || hasCorrectionTarget {
            problems.append("'valid_from' must have begun when replacing an existing memory")
        }

        guard problems.isEmpty else {
            throw ToolFailureError("memory.commit rejected \(problems.count) argument problem(s): " + problems.joined(separator: "; "),
                argumentPath: "args", effects: .none, status: .refused, recovery: .correctArguments)
        }
        return MemoryCommitRequest(supersedes: supersedes, kind: kind, text: text, validatedTopics: validatedTopics, confidence: confidence,
            importance: importance, telling: telling, since: since)
    }

    private func memoryCommitMetadata(turn: Turn, input: CommitMemoryArgs, commit: MemoryCommitRequest) -> [String: JSONValue] {
        let confidence = commit.confidence, importance = commit.importance, kind = commit.kind, since = commit.since
        let validatedTopics = commit.validatedTopics, text = commit.text
        let tags = (input.tags ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }

        var meta: [String: JSONValue] = [
            "confidence": .double(confidence),
            "importance": .double(importance),
        ]
        if let kind { meta["kind"] = .string(kind) }
        if !tags.isEmpty {
            meta["tags"] = .array(tags.map { .string($0) })
        }
        meta.merge(MemoryDataProvenance.turnMetadata(turnId: turn.id, origin: turn.afterTurnOrigin)) { current, _ in current }
        let origin = turn.afterTurnOrigin
        meta.merge(MemoryDataProvenance.sourceMetadata(sessionId: origin?.sessionId, messageId: origin?.messageId,
            turnId: turn.id, at: since ?? origin?.occurredAt ?? Date(), speaker: "self", words: nil)) { current, _ in current }
        if input.validFrom != nil || input.validTo != nil {
            meta[MemoryStorage.explicitValidityKey] = .bool(true)
            meta["valid_from"] = input.validFrom.map(JSONValue.string)
            meta["valid_to"] = input.validTo.map(JSONValue.string)
        }
        if let validatedTopics {
            meta["context_topics"] = .array(validatedTopics)
        }
        if kind == "correction" {
            meta["lesson"] = .string(MemoryRecoveryReadout.lesson(metadata: .object(meta), text: text))
        }
        return meta
    }

    private func memoryExistingAgreements(turn: Turn, record: MemoryRecord, validatedTopics: [JSONValue]) async -> [String: JSONValue] {
        var payload: [String: JSONValue] = [:]
        let topics = Set(validatedTopics.compactMap { value -> String? in
            guard case .string(let topic) = value else { return nil }
            return topic.lowercased()
        })
        do {
            try Task.checkCancellation()
            let records = try await memoryV2.listMemory(kind: nil)
            try Task.checkCancellation()
            let now = Date()
            let existing = records.filter { row in
                guard row.id != record.id, (row.status ?? "active") == "active",
                      MemoryLifecycle.isRecallEligible(row.lifecycle),
                      !MemoryStorage.metadataFlag(row.extras, MemoryStorage.pendingAdmissionKey),
                      MemoryRecallScoring.hasStarted(validFrom: row.validFrom, at: now),
                      let disclosure = MemoryRecordDisclosurePolicy.classify(row, at: now),
                      disclosure.permits(surface: turn.runtime?.surface ?? "chat", personaID: record.personaId)
                else { return false }
                let rowTopics = Set(JSONValue.trimmedStringArray(Self.memoryMetadataValue(row.extras, key: "context_topics")).map { $0.lowercased() })
                return !rowTopics.isEmpty && rowTopics == topics
            }.sorted {
                let left = MemoryRecallScoring.parseTimestamp($0.updatedAt ?? $0.createdAt) ?? .distantPast
                let right = MemoryRecallScoring.parseTimestamp($1.updatedAt ?? $1.createdAt) ?? .distantPast
                return left == right ? $0.id < $1.id : left > right
            }
            var remaining = Self.recallContentBudgetChars
            let agreementTrust = MemoryDataProvenance.reading(dataRoot: dataRoot, Array(existing.prefix(8)).map(\.extras))
            payload["existing_agreements"] = .array(existing.prefix(8).map { row in
                var fields: [String: JSONValue] = ["id": .string(row.id), "recorded_at": .string(row.createdAt)]
                fields["provenance"] = .string(MemoryDataProvenance.lead(row.extras, trust: agreementTrust))
                if let origin = MemoryMoments.recallOrigin(source: row.sourceRunId, metadata: row.extras, dataRoot: dataRoot) { fields["origin"] = origin }
                if row.text.count <= remaining {
                    fields["text"] = .string(row.text)
                    fields.merge(MemoryDataProvenance.fields(in: row.extras, trust: agreementTrust)) { _, value in value }
                    remaining -= row.text.count
                } else {
                    fields["content_omitted"] = .bool(true)
                    fields["full_content_chars"] = .int(Int64(row.text.count))
                }
                fields["read_more"] = .object(["action": .string("memory.recall"), "memory_id": .string(row.id)])
                return .object(fields)
            })
            payload["existing_agreements_count"] = .int(Int64(existing.count))
            if existing.count > 8 {
                payload["existing_agreements_more"] = .object([
                    "action": .string("memory.recall"), "query": .string(topics.sorted().joined(separator: " ")),
                ])
            }
            if !existing.isEmpty {
                payload["agreement_note"] = .string("""
                    These active records declare the same subject/scope; they are not automatically replacements. If the new decision \
                    explicitly changes one, use its id with supersedes or corrects. The old rule then stays in history and leaves automatic \
                    context. Similarity and age grant no authority.
                    """)
            }
        } catch {
            payload["existing_agreements_error"] = Self.memoryPostSaveLookupError("existing-agreement lookup", error)
        }
        return payload
    }

    private func memoryPossibleMatches(turn: Turn, record: MemoryRecord, text: String) async
        -> [String: JSONValue] {
        var payload: [String: JSONValue] = [:]
        do {
            try Task.checkCancellation()
            let recalled = try await memoryV2.recall(MemoryV2RecallRequest(text: text, topK: 6, surface: turn.runtime?.surface ?? "chat"),
                                                     recordingUsage: false, turn: turn)
            try Task.checkCancellation()
            let near = recalled.scored.map(\.record).filter {
                $0.id != record.id && ($0.status ?? "active") == "active" && MemoryLifecycle.isRecallEligible($0.lifecycle)
                    && !MemoryStorage.metadataFlag($0.extras, MemoryStorage.pendingAdmissionKey)
            }
            var remaining = Self.recallContentBudgetChars
            let nearTrust = MemoryDataProvenance.reading(dataRoot: dataRoot, near.map(\.extras))
            payload["possible_matches"] = .array(near.map { row in
                var fields: [String: JSONValue] = ["id": .string(row.id), "recorded_at": .string(row.createdAt),
                                                   "kind": row.memoryKind.map(JSONValue.string) ?? .null]
                fields.merge(MemoryDataProvenance.fields(in: row.extras, trust: nearTrust)) { _, value in value }
                fields["provenance"] = .string(MemoryDataProvenance.lead(row.extras, trust: nearTrust))
                if row.text.count <= remaining {
                    fields["text"] = .string(row.text)
                    remaining -= row.text.count
                } else {
                    fields["content_omitted"] = .bool(true)
                    fields["read_more"] = .object(["action": .string("memory.recall"), "memory_id": .string(row.id)])
                }
                return .object(fields)
            })
            if !near.isEmpty {
                payload["detail"] = .string("""
                    These are possible matches from recall. If you judge that the new wording explicitly replaces an older memory, repeat \
                    this save with the same text and scope and put that memory's ID in corrects. This save retired nothing.
                    """)
            }
        } catch {
            payload["possible_matches_error"] = Self.memoryPostSaveLookupError("possible-match lookup", error)
        }
        return payload
    }

    private static func memoryPostSaveLookupError(_ lookup: String, _ error: Error) -> JSONValue {
        .string(error is CancellationError
            ? "Saved. The \(lookup) was interrupted."
            : "Saved. The \(lookup) failed (\(error)).")
    }

    private static func memoryMetadataValue(_ extras: JSONValue?, key: String) -> JSONValue? {
        guard case .object(let fields)? = extras else { return nil }
        return fields[key]
    }

    private func emitMemoryCommitTrace(
        turn: Turn,
        id: String,
        kind: String,
        source: String,
        textLength: Int
    ) async {
        let payload: JSONValue = .object([
            "id": .string(id),
            "kind": .string(kind),
            "source": .string(source),
            "textLength": .int(Int64(textLength)),
            "turnId": .string(turn.id),
        ])
        let event = TurnTraceEvent(kind: "memory.commit", title: "commit_memory", status: "ok",
            payload: payload, createdAt: ISO8601DateFormatter().string(from: Date()), turnId: turn.id, turn: turn)
        if TurnTraceContext.turnId != nil { TurnTraceBus.fire(event, on: TurnTraceContext.bus ?? .shared) }
        else { await TurnTracePersistLane(dataRootOverride: dataRoot).append(event) }
    }
}

private final class MemoryCommitRequest {
    let supersedes: [String]
    let kind: String?
    let text: String
    let validatedTopics: [JSONValue]?
    let confidence: Double
    let importance: Double
    let telling: MemoryRoot.Telling?
    let since: Date?

    init(supersedes: [String], kind: String?, text: String, validatedTopics: [JSONValue]?, confidence: Double, importance: Double,
        telling: MemoryRoot.Telling?, since: Date?) {
        self.supersedes = supersedes; self.kind = kind; self.text = text; self.validatedTopics = validatedTopics
        self.confidence = confidence; self.importance = importance; self.telling = telling; self.since = since
    }
}
