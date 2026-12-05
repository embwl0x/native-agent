import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import MacNerves
// Blueprint: | `SwiftToolDispatcher+MemoryRecall.swift` | Eligibility, recall projection and paging |


extension SwiftToolDispatcher {
    static func memoryFailure(_ error: any Error) -> JSONValue {
        let cause: any Error
        switch error {
        case let error as MemoryV2Error: cause = error.failure
        case let error as MemoryStorageError: cause = error.failure
        case let error as EmbeddingError: cause = error.failure
        case let error as UserMDGeneratorError: cause = error.failure
        default: cause = error
        }
        let result = ChatToolOutcome.failure(error: cause)
        if case .object(var fields) = result,
           let storage = error as? MemoryStorageError, let evidence = storage.epochEvidence {
            fields["evidence"] = evidence
            return .object(fields)
        }
        return result
    }

    static let maxRecallK: Int = 20
    /// A total content budget bounds recall independently of requested k; later hits remain preview-only.
    static let recallContentBudgetChars: Int = 12_000

    static func cappedRecallK(_ requested: Int) -> Int {
        min(max(1, requested), maxRecallK)
    }

    /// Spend content budget in rank order; once a row does not fit, all later rows remain preview-only.
    static func recallHitsJSON(dataRoot: URL, _ hits: [MemoryRecallHit]) -> [JSONValue] {
        let trust = MemoryDataProvenance.reading(dataRoot: dataRoot, hits.map(\.extras))
        var remainingBudget = recallContentBudgetChars
        var budgetSpent = false
        return hits.map { hit in
            var d: [String: JSONValue] = [
                "preview": .string(hit.preview),
                "score": .double(hit.score),
            ]
            d.merge(MemoryDataProvenance.fields(in: hit.extras, trust: trust)) { _, value in value }
            if let id = memoryHitId(hit) {
                d["id"] = .string(id)
            }
            let temporal = memoryHitTemporalData(hit)
            if !temporal.isEmpty {
                d["temporal"] = .object(temporal)
                d["temporal_note"] = .string(
                    "Recorded validity dates are not a current-status check; observed_at is when evidence was observed.")
            }
            d["provenance"] = .string(MemoryDataProvenance.lead(hit.extras, trust: trust))
            if case .object(let extras)? = hit.extras {
                for key in ["sense_versions", "sense_warning", "origin"] {
                    if let value = extras[key] { d[key] = value }
                }
            }
            if let ts = hit.ts, let recorded = MemoryRecallScoring.parseTimestamp(ts) {
                d["age"] = .string(ContextMemoryLead.ageTag(
                    recordedAt: recorded, now: Date(), calendar: Calendar.current
                ))
            }
            if let content = hit.content {
                let fullCharacterCount = memoryHitFullContentCharacterCount(hit, content: content)
                let upstreamTruncated = fullCharacterCount > Int64(content.count)
                if !budgetSpent, content.count <= remainingBudget {
                    d["content"] = .string(content)
                    remainingBudget -= content.count
                    if upstreamTruncated {
                        d["content_truncated"] = .bool(true)
                        d["full_content_chars"] = .int(fullCharacterCount)
                        d["content_note"] = .string(
                            "Excerpt only — the stored memory exceeds the per-result content limit. "
                            + "A narrower query or lower k does not remove that limit.")
                    }
                } else {
                    budgetSpent = true
                    d["content_truncated"] = .bool(true)
                    d["full_content_chars"] = .int(fullCharacterCount)
                    d["content_note"] = .string(
                        "content omitted — total recall content budget "
                        + "(\(recallContentBudgetChars) chars) spent on higher-ranked hits; "
                        + (upstreamTruncated
                            ? "preview only. Narrow the query or lower k for the bounded excerpt, not the full stored memory."
                            : "preview only. Narrow the query or lower k for full text."))
                }
            }
            if d["content_truncated"] == .bool(true), let id = memoryHitId(hit) {
                d["read_more"] = .object([
                    "tool": .string("recall_memory"), "memory_id": .string(id),
                    "offset": .int(0), "max_characters": .int(Int64(memoryRecallContentCap)),
                ])
            }
            return .object(d)
        }
    }

    private static func memoryHitId(_ hit: MemoryRecallHit) -> String? {
        hit.extras?.objectValue?["id"]?.trimmedString
    }

    private static func memoryHitFullContentCharacterCount(_ hit: MemoryRecallHit, content: String) -> Int64 {
        guard case .object(let extras)? = hit.extras,
              case .int(let count)? = extras["full_content_chars"],
              count >= Int64(content.count) else { return Int64(content.count) }
        return count
    }

    /// Keep meaningful canonical dates without restoring storage timestamp, session, or retrieval-backend noise. Never forward arbitrary extras or truncate an
    /// invalid date into something that looks authoritative.
    static func memoryHitTemporalData(_ hit: MemoryRecallHit) -> [String: JSONValue] {
        guard case .object(let extras)? = hit.extras else { return [:] }
        var temporal: [String: JSONValue] = [:]
        for key in ["valid_from", "valid_to", "observed_at"] {
            guard case .string(let value)? = extras[key],
                  value.utf8.count <= 64,
                  MemoryRecallScoring.parseTimestamp(value) != nil else { continue }
            temporal[key] = .string(value)
        }
        return temporal
    }

    /// One telling as the agent states it: a stated way, a name matching MemoryRoot.nameForm, and an ISO-8601 date-time or local day
    /// up to now. Nothing stated is nil. A time with no how is kept from then. MemoryRoot validates names for safe use in model-facing lines.
    static func telling(how rawHow: JSONValue?, by rawBy: JSONValue?, since rawSince: JSONValue?,
                        names: (how: String, by: String, since: String)) throws -> MemoryRoot.Telling? {
        func text(_ value: JSONValue?, _ name: String) throws -> String? {
            switch value {
            case nil, .null?: return nil
            case .string(let raw)?: return raw
            default: throw ToolFailureError("\(name) must be text.", argumentPath: name, effects: .none, status: .refused, recovery: .correctArguments)
            }
        }
        return try telling(how: text(rawHow, names.how), by: text(rawBy, names.by), since: text(rawSince, names.since), names: names)
    }

    static func telling(how rawHow: String?, by rawBy: String?, since rawSince: String?,
                               names: (how: String, by: String, since: String)) throws -> MemoryRoot.Telling? {
        let ways = MemoryRoot.How.stated.map(\.rawValue).joined(separator: ", ")
        let by = rawBy.trimmedNonEmpty, since = rawSince.trimmedNonEmpty, stated = rawHow.trimmedNonEmpty
        if stated == nil, by != nil {
            throw ToolFailureError("\(names.by) goes with \(names.how).", argumentPath: names.how, accepted: ways, effects: .none,
                code: "memory_provenance_required", status: .refused, instruction: "Name how you know it in \(names.how), with \(names.by).",
                recovery: .correctArguments)
        }
        guard stated != nil || since != nil else { return nil }
        var how = MemoryRoot.How.kept
        if let stated {
            guard let parsed = MemoryRoot.How(rawValue: stated.lowercased()), MemoryRoot.How.stated.contains(parsed) else {
                throw ToolFailureError("\(names.how) must be one of \(ways).", argumentPath: names.how, accepted: ways, effects: .none,
                    code: "memory_provenance_invalid", status: .refused, instruction: "Correct \(names.how).", recovery: .correctArguments)
            }
            how = parsed
        }
        if let by, MemoryRoot.validName(by) == nil {
            throw ToolFailureError("\(names.by) must be \(MemoryRoot.nameForm).",
                argumentPath: names.by, accepted: MemoryRoot.nameForm, effects: .none, code: "memory_provenance_by_invalid",
                status: .refused, instruction: "Correct \(names.by).", recovery: .correctArguments)
        }
        var date: Date?
        if let since {
            let now = Date()
            guard let parsed = NativeTimestampFormat.dateWordWindow(since, now: now)?.start
                ?? MemoryRecallScoring.parseTimestamp(since) ?? NativeTimestampFormat.parseCalendarDay(since), parsed <= now else {
                throw ToolFailureError("\(names.since) must be a local date word, ISO-8601 date-time or date, no later than now.",
                    argumentPath: names.since, accepted: "a local date word, ISO-8601 date-time or date, no later than now", effects: .none, code: "memory_since_invalid",
                    status: .refused, instruction: "Correct \(names.since), or omit it for what you learn now.", recovery: .correctArguments)
            }
            date = parsed
        }
        return MemoryRoot.Telling(how: how, by: by, since: date)
    }


    func impl_recall_memory(
        turn: Turn,
        input: RecallMemoryArgs,
        surface: String = "chat"
    ) async throws -> JSONValue {
        if let id = input.memoryID, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard (input.query ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, input.k == nil else {
                throw AutonomyGateError.toolDenied(reason: "Use either query search or memory_id paging, not both.")
            }
            return try await readMemoryPage(id: id, input: input, surface: surface)
        }
        guard input.maxCharacters == nil, (input.expectedContentSHA256 ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            let search = input.query.map { query in
                var args: [String: JSONValue] = ["query": .string(query)]
                args["k"] = input.k?.wire
                args["offset"] = input.offset?.wire
                return ToolFailureError.call("app", ["action": .string("memory.recall"), "args": .object(args)])
            }
            throw ToolFailureError("max_characters and expected_content_sha256 require memory_id.",
                argumentPath: input.maxCharacters == nil ? "args.expected_content_sha256" : "args.max_characters", effects: .none,
                nextCall: search, code: "bad_input", status: .refused,
                instruction: "Search with query and omit both paging fields, or supply memory_id and omit query and k.", recovery: .correctArguments)
        }
        let offset = input.offset.map { $0.wire.exactIntegerValue ?? -1 } ?? 0
        guard offset >= 0 else {
            throw AutonomyGateError.toolDenied(reason: "offset must be a nonnegative representable integer from next_offset.")
        }
        guard let query = input.query else {
            throw AutonomyGateError.toolDenied(reason: "SwiftToolDispatcher: missing or non-string 'query'")
        }
        let k = input.k?.wire.exactIntegerValue ?? 5
        let cappedK = Self.cappedRecallK(k)
        let response: MemoryV2RecallResponse
        let hits: [MemoryRecallHit]
        let disclosureFilteredCount: Int
        do {
            response = try await memoryV2.recall(MemoryV2RecallRequest(
                text: query,
                topK: cappedK,
                // Slot id → MemoryV2 persona vocabulary; resident recalls unfiltered for every persona slot.
                persona: nil,
                surface: surface,
                requiresRelevance: true,
                offset: offset
            ), turn: turn)
            hits = response.hits
            disclosureFilteredCount = response.disclosureFilteredCount
            TurnTraceBus.fireFromContext(kind: "memory.recall", surface: surface,
                payload: .object(response.timings.mapValues { .double($0) }), turn: turn)
        } catch {
            try Task.checkCancellation()
            if case .object(var failure) = Self.memoryFailure(error) {
                failure["memory_available"] = .bool(false)
                failure["hits"] = .array([])
                return .object(failure)
            }
            throw error
        }
        let arr = Self.recallHitsJSON(dataRoot: dataRoot, hits)
        var result: [String: JSONValue] = [
            "status": .string("ok"),
            "memory_available": .bool(true),
            "disclosure_filtered_count": .int(Int64(disclosureFilteredCount)),
            "hits": .array(arr),
            "count": .int(Int64(hits.count)),
            "offset": .int(Int64(offset)),
            "limit": .int(Int64(cappedK)),
            "has_more": .bool(response.hasMore),
            "next_offset": response.nextOffset.map { .int(Int64($0)) } ?? .null,
        ]
        if response.capped { result["capped"] = .bool(true) }
        else { result["total"] = .int(Int64(response.total)) }
        if let next = response.nextOffset {
            result["read_more"] = .object(["tool": .string("recall_memory"), "query": .string(query),
                "k": .int(Int64(cappedK)), "offset": .int(Int64(next))])
            // has_more means memories not yet judged, not hits held back.
            result["detail"] = .string("These are the relevant ones among the \(next) likeliest memories; "
                + "the rest have not been judged yet. read_more judges the next ones.")
        }
        if hits.isEmpty, disclosureFilteredCount == 0, !response.hasMore {
            result["detail"] = .string("No relevant saved memory found for this query.")
        }
        return .object(result)
    }

    private func readMemoryPage(id: String, input: RecallMemoryArgs, surface: String) async throws -> JSONValue {
        func integer(_ value: DoorNumberLiteral?, _ key: String, default omitted: Int) throws -> Int {
            guard let value else { return omitted }
            guard let integer = value.wire.exactIntegerValue else {
                throw AutonomyGateError.toolDenied(reason: "\(key) must be a representable integer.")
            }
            return integer
        }
        let offset = try integer(input.offset, "offset", default: 0)
        let requested = try integer(input.maxCharacters, "max_characters", default: memoryRecallContentCap)
        guard offset >= 0, requested > 0 else {
            throw AutonomyGateError.toolDenied(reason: "offset must be nonnegative and max_characters must be positive.")
        }
        let expectedHash: String?
        if let value = input.expectedContentSHA256, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard value.utf8.count == 64,
                  value.lowercased().utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                throw AutonomyGateError.toolDenied(reason: "expected_content_sha256 must be a 64-character hexadecimal hash from a previous page.")
            }
            expectedHash = value.lowercased()
        } else {
            expectedHash = nil
        }
        guard let record = try await memoryV2.readMemoryRecord(
            id: id, surface: surface, includingNoncurrent: true
        ) else {
            // Missing, inactive, tombstoned and disallowed IDs stay indistinguishable; KG must not bypass this exact-record gate.
            return .object(["status": .string("not_found"),
                "detail": .string("""
                    Memory id \(id) was not found for this recall. Call memory.recall with query to find matching ids, or memory.list to list \
                    ids.
                    """)])
        }
        let text = MemoryTextClip.memoryDisplayText(record.text, kind: record.memoryKind)
        let contentHash = SHA256Hex.of(Data(text.utf8))
        // Eligibility was checked before exposing any version information. The hash describes exactly the normalized display text whose Character offsets are
        // paged, not storage bookkeeping timestamps.
        if let expectedHash, expectedHash != contentHash {
            return .object([
                "status": .string("record_changed"), "id": .string(record.id),
                "content_sha256": .string(contentHash), "restart_at": .int(0),
                "note": .string("The memory text changed. Discard earlier pages and restart at offset 0; do not combine versions."),
            ])
        }
        let fullCount = text.count
        let start = min(offset, fullCount)
        let content = String(text.dropFirst(start).prefix(min(requested, memoryRecallContentCap)))
        let next = start + content.count
        var result: [String: JSONValue] = [
            "status": .string("ok"), "id": .string(record.id),
            "content_sha256": .string(contentHash),
            "content": .string(content), "offset": .int(Int64(start)),
            "count": .int(Int64(content.count)), "total": .int(Int64(fullCount)),
            "has_more": .bool(next < fullCount),
            "full_content_chars": .int(Int64(fullCount)),
            "content_truncated": .bool(start > 0 || next < fullCount),
            "next_offset": next < fullCount ? .int(Int64(next)) : .null,
        ]
        if next < fullCount {
            result["read_more"] = .object([
                "tool": .string("recall_memory"), "memory_id": .string(record.id),
                "offset": .int(Int64(next)), "max_characters": .int(Int64(min(requested, memoryRecallContentCap))),
                "expected_content_sha256": .string(contentHash),
            ])
        }
        if offset > 0, expectedHash == nil {
            result["consistency_note"] = .string("""
                This continuation was not version-verified. Compare content_sha256 with earlier pages before combining them; use read_more to \
                keep subsequent pages bound to this version.
                """)
        }
        let trust = MemoryDataProvenance.reading(dataRoot: dataRoot, [record.extras])
        result["provenance"] = .string(MemoryDataProvenance.lead(record.extras, trust: trust))
        result["roots"] = MemoryDataProvenance.rootsJSON(record.extras, trust: trust)
        result.merge(MemoryDataProvenance.fields(in: record.extras, trust: trust)) { _, value in value }
        if let origin = MemoryMoments.recallOrigin(source: record.sourceRunId, metadata: record.extras, dataRoot: dataRoot) {
            result["origin"] = origin
        }
        if let warning = MemorySenseProvenance.warning(in: record.extras) {
            result["sense_warning"] = .string(warning)
        }
        if case .object(let extras)? = record.extras, let versions = extras["sense_versions"] {
            result["sense_versions"] = versions
        }
        let temporal = ["valid_from": record.validFrom, "valid_to": record.validTo, "observed_at": record.observedAt]
            .compactMapValues { $0.map(JSONValue.string) }
        if !temporal.isEmpty { result["temporal"] = .object(temporal) }
        let now = Date()
        let hasStarted = MemoryRecallScoring.hasStarted(validFrom: record.validFrom, at: now)
        let hasNotExpired = MemoryRecordDisclosurePolicy.isTemporallyEligible(validTo: record.validTo, at: now)
        if !hasStarted {
            result["temporal_note"] = .string("This memory is not yet current.")
        } else if !hasNotExpired {
            result["temporal_note"] = .string("This memory is no longer current.")
        } else if !temporal.isEmpty {
            result["temporal_note"] = .string("Recorded validity dates are not a current-status check; observed_at is when evidence was observed.")
        }
        if !hasStarted || !hasNotExpired || !MemoryLifecycle.isRecallEligible(record.lifecycle),
           let replacementID = try await memoryV2.currentReplacementID(for: record, surface: surface) {
            result["replaced_by"] = .string(replacementID)
        }
        var evidenceTruncated = false
        if let projected = Self.memoryEvidenceProjection(record.evidence, truncated: &evidenceTruncated) {
            result["evidence"] = projected
            result["evidence_present"] = .bool(true)
            // Always present when evidence is: the note points at this field, so its absence must not be the only way to read "nothing was cut".
            result["evidence_truncated"] = .bool(evidenceTruncated)
            result["evidence_note"] = .string("""
                Recorded at write time, as recorded, bounded for display; evidence_truncated says whether anything was cut — the memory's own \
                claim about its source, not independent verification.
                """)
        } else {
            result["evidence_present"] = .bool(false)
            result["evidence_note"] = .string("No evidence was recorded with this memory. Its text is an assertion with no stored source.")
        }
        return .object(result)
    }

    /// A bounded, shape-preserving view of the stored evidence. The column is free-form JSON lifted from the write's metadata, so it is clamped (strings,
    /// breadth, depth) rather than reinterpreted: inventing a schema here would misreport what was actually recorded. Returns nil when there is nothing
    /// recorded, so the caller can say so explicitly.
    static func memoryEvidenceProjection(
        _ value: JSONValue?, depth: Int = 0, truncated: inout Bool
    ) -> JSONValue? {
        guard let value, value != .null else { return nil }
        switch value {
        case .string(let text):
            guard text.count > 400 else { return .string(text) }
            truncated = true
            return .string(String(text.prefix(400)) + "…")
        case .array(let items):
            guard depth < 3 else { truncated = true; return .string("…") }
            if items.count > 6 { truncated = true }
            return .array(items.prefix(6).compactMap {
                memoryEvidenceProjection($0, depth: depth + 1, truncated: &truncated)
            })
        case .object(let object):
            guard depth < 3 else { truncated = true; return .string("…") }
            let keys = object.keys.sorted()
            if keys.count > 12 { truncated = true }
            var out: [String: JSONValue] = [:]
            for key in keys.prefix(12) {
                if let projected = memoryEvidenceProjection(object[key], depth: depth + 1, truncated: &truncated) {
                    out[key] = projected
                }
            }
            return out.isEmpty ? nil : .object(out)
        default:
            return value
        }
    }
}
