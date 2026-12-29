import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import MacNerves
// Blueprint: | `ToolDispatcher+MemoryRecall.swift` | Eligibility, recall projection and paging |


extension ToolDispatcher {
    static func memoryFailure(_ error: any Error) -> JSONValue {
        let cause: any Error
        switch error {
        case let error as MemoryV2Error: cause = error.failure
        case let error as MemoryStorageError: cause = error.failure
        case let error as EmbeddingError: cause = error.failure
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
    static let recallContentBudgetChars: Int = 12_000

    private static func recallEntries(dataRoot: URL, _ response: MemoryV2RecallResponse, contentBudget: Int, previews: Bool) -> [MemoryEntry] {
        let trust = MemoryDataProvenance.reading(dataRoot: dataRoot, response.scored.map { $0.record.extras })
        let now = Date()
        var remainingBudget = contentBudget
        return zip(response.hits, response.scored).map { hit, scored in
            let record = scored.record
            var entry = MemoryEntry(id: record.id, steered: record.extras, trust: trust)
            if previews || hit.content == nil { entry.preview = hit.preview }
            let extras = hit.extras?.objectValue ?? [:]
            entry.kind = record.memoryKind
            entry.ended = record.hasEnded(at: now) ? record.validTo : nil
            entry.temporal = .init(from: record.validFrom, to: entry.ended == nil ? record.validTo : nil,
                                   observed: record.observedAt == record.validFrom ? nil : record.observedAt)
            entry.senseWarning = extras["sense_warning"]?.stringValue
            entry.origin = .init(extras["origin"])
            entry.closeTo = extras["close_to"]?.stringValue
            if let evidence = record.evidence?.objectValue, let session = evidence["session_id"]?.trimmedString,
               let message = evidence["message_id"]?.trimmedString,
               let place = HistoryPlace(reference: "history:" + session + "/" + message, session: session), place.message == message {
                entry.history = place.locator
            }
            if let content = hit.content {
                let count = content.count, fullCharacterCount = max(count, extras["full_content_chars"]?.exactIntegerValue ?? 0)
                let truncated = fullCharacterCount > count || count > remainingBudget
                let matched = extras["matched_passage"]?.stringValue
                if truncated, let matched, matched.count <= remainingBudget {
                    entry.text = matched
                    entry.note = "Matching passage."
                } else if count <= remainingBudget {
                    entry.text = content
                } else {
                    let shortened = MemoryTextClip.sentenceEndClip(content, cap: remainingBudget)
                    if !shortened.isEmpty { entry.text = shortened }
                }
                remainingBudget -= entry.text?.count ?? 0
                if truncated {
                    entry.truncated = true
                    entry.fullChars = fullCharacterCount
                    entry.readMore = MemoryEntry.recall(record.id)
                }
            }
            if let shown = entry.text, let preview = entry.preview {
                let stem = preview.trimmingCharacters(in: CharacterSet(charactersIn: "… .").union(.whitespacesAndNewlines))
                if shown.contains(stem) { entry.preview = nil }
            }
            return entry
        }
    }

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
        surface: String = "chat",
        reach: Reach = .mind
    ) async throws -> JSONValue {
        if let id = input.memoryID?.id, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard (input.query ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, input.k == nil else {
                throw AutonomyGateError.toolDenied(reason: "Use either query search or memory_id paging, not both.")
            }
            return try await readMemoryPage(id: id, input: input, surface: surface, turn: turn, reach: reach)
        }
        guard (input.expectedContentSHA256 ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            let search = input.query.map { query in
                var args: [String: JSONValue] = ["query": .string(query)]
                args["k"] = input.k?.wire
                args["after"] = input.after.map(JSONValue.string)
                args["max_characters"] = input.maxCharacters?.wire
                return ToolFailureError.call("app", ["action": .string("memory.recall"), "args": .object(args)])
            }
            throw ToolFailureError("expected_content_sha256 requires memory_id.",
                argumentPath: "args.expected_content_sha256", effects: .none,
                nextCall: search, code: "bad_input", status: .refused,
                instruction: "Search with query and omit expected_content_sha256, or supply memory_id and omit query and k.",
                recovery: .correctArguments)
        }
        let after = input.after.trimmedNonEmpty
        guard after.map({ RecallCursor($0) != nil }) ?? true, (input.offset?.wire.exactIntegerValue ?? 0) == 0 else {
            throw AutonomyGateError.toolDenied(reason: "A search continues with after, copied from read_more. offset pages one memory by memory_id.")
        }
        let mostCharacters = reach.isCode ? reach.room / 2 : Self.recallContentBudgetChars
        let contentBudget = min(input.maxCharacters.map { $0.wire.exactIntegerValue ?? 0 } ?? mostCharacters, mostCharacters)
        guard contentBudget > 0 else {
            throw AutonomyGateError.toolDenied(reason: "max_characters must be a positive integer.")
        }
        guard let query = input.query else {
            throw AutonomyGateError.toolDenied(reason: "ToolDispatcher: missing or non-string 'query'")
        }
        let cappedK = reach.ranked(input.k?.wire.exactIntegerValue, usual: 8, most: Self.maxRecallK)
        let response: MemoryV2RecallResponse
        do {
            response = try await memoryV2.recall(MemoryV2RecallRequest(
                text: query,
                topK: cappedK,
                persona: nil,
                surface: surface,
                after: after,
                closeTogether: true,
                past: true
            ), recordingUsage: false)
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
        let entries = Self.recallEntries(dataRoot: dataRoot, response, contentBudget: contentBudget, previews: input.maxCharacters == nil)
        var result = RecallAnswer(hits: entries, count: entries.count, hasMore: response.next != nil, limit: cappedK)
        if response.disclosureFilteredCount > 0 { result.disclosureFilteredCount = response.disclosureFilteredCount }
        if response.capped { result.capped = true }
        else { result.total = response.total }
        if let next = response.next {
            var more: [String: JSONValue] = ["query": .string(query), "k": .int(Int64(cappedK)), "after": .string(next)]
            if input.maxCharacters != nil { more["max_characters"] = .int(Int64(contentBudget)) }
            result.readMore = DoorCall("memory.recall", more)
        }
        result.detail = entries.isEmpty ? "No more memories for this query."
            : "Likely matches. Dates alone don’t establish what still holds. Use memory_id for evidence."
                + (entries.contains { $0.history != nil } ? " context.expand opens history." : "")
        return try result.answer(status: "ok")
    }

    private func readMemoryPage(id: String, input: RecallMemoryArgs, surface: String, turn: Turn, reach: Reach) async throws -> JSONValue {
        func integer(_ value: DoorNumberLiteral?, _ key: String, default omitted: Int) throws -> Int {
            guard let value else { return omitted }
            guard let integer = value.wire.exactIntegerValue else {
                throw AutonomyGateError.toolDenied(reason: "\(key) must be a representable integer.")
            }
            return integer
        }
        let offset = try integer(input.offset, "offset", default: 0)
        let asked = try integer(input.maxCharacters, "max_characters", default: reach.isCode ? .max : memoryRecallContentCap)
        guard offset >= 0, asked > 0 else {
            throw AutonomyGateError.toolDenied(reason: "offset must be nonnegative and max_characters must be positive.")
        }
        let requested = min(asked, reach.isCode ? reach.room / 2 : memoryRecallContentCap)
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
            if try await memoryV2.wasForgotten(id: id, surface: surface) {
                return try RecallAnswer(detail: "Memory id \(id) was forgotten. Nothing of it remains to recall.", id: id, forgotten: true)
                    .answer(status: "ok")
            }
            return .object(["status": .string("not_found"),
                "detail": .string("I can’t recall \(id). Search memory.recall by query or choose an id from memory.list."),
                "next_call": .object(["tool": .string("app"), "input": .object(["action": .string("memory.list")])])])
        }
        let text = MemoryTextClip.memoryDisplayText(record.wording, kind: record.memoryKind)
        let contentHash = SHA256Hex.of(Data(text.utf8))
        if let expectedHash, expectedHash != contentHash {
            return .object([
                "status": .string("record_changed"), "id": .string(record.id),
                "content_sha256": .string(contentHash), "restart_at": .int(0),
                "note": .string("The memory text changed. Discard earlier pages and restart at offset 0; do not combine versions."),
            ])
        }
        let fullCount = text.count
        let start = min(offset, fullCount)
        let content = String(text.dropFirst(start).prefix(requested))
        let next = start + content.count
        var result = RecallAnswer(count: content.count, total: fullCount, hasMore: next < fullCount, id: record.id, content: content,
            contentTruncated: start > 0 || next < fullCount, contentSha256: contentHash, offset: start,
            nextOffset: next < fullCount ? next : nil, unit: "characters")
        if next < fullCount {
            result.readMore = DoorCall("memory.recall", [
                "memory_id": .string(record.id),
                "offset": .int(Int64(next)), "max_characters": .int(Int64(requested)),
                "expected_content_sha256": .string(contentHash),
            ])
        }
        if offset > 0, expectedHash == nil {
            result.consistencyNote = "I couldn’t check the version. Match content_sha256 before joining pages. Follow read_more next."
        }
        let trust = MemoryDataProvenance.reading(dataRoot: dataRoot, [record.extras])
        var memory = MemoryEntry(record, trust: trust)
        memory.origin = .init(MemoryMoments.recallOrigin(source: record.sourceRunId, metadata: record.extras, dataRoot: dataRoot))
        memory.temporal = .init(from: record.validFrom, to: record.validTo, observed: record.observedAt)
        let now = Date()
        let hasStarted = MemoryRecallScoring.hasStarted(validFrom: record.validFrom, at: now)
        let hasNotExpired = MemoryRecordDisclosurePolicy.isTemporallyEligible(validTo: record.validTo, at: now)
        let historical = !hasNotExpired || !MemoryLifecycle.isRecallEligible(record.lifecycle)
        if historical || !hasStarted,
           let replacement = try await memoryV2.currentReplacement(for: record, surface: surface) {
            memory.replacedBy = replacement.id
            memory.changesToCurrent = replacement.changes
            memory.temporalNote = "This is the earlier understanding. Memory \(replacement.id) is the current replacement."
        } else if historical {
            memory.ended = record.hasEnded(at: now) ? record.validTo : nil
            memory.temporalNote = memory.ended == nil ? "This memory is no longer current." : "This is over; it held until the date in ended."
        } else if !hasStarted {
            memory.temporalNote = "This memory is not yet current."
        }
        result.memory = memory
        if !turn.untrustedSteering, offset == 0,
           let ending = MemoryEnding.fromTheWorld(in: record.extras) ?? MemoryEnding.broke(in: record.extras),
           let id = ending.record, let index = ending.source,
           let letters = try await ExperienceStore.at(dataRoot).experience(id)?.happening?.letters, letters.indices.contains(index) {
            result.readOriginal = NativeCognitionRuntime.mailRead(letters[index])
        }
        var evidenceTruncated = false
        if let projected = Self.memoryEvidenceProjection(record.evidence, truncated: &evidenceTruncated) {
            result.evidence = projected
            result.evidenceTruncated = evidenceTruncated
            result.evidenceNote = "I recorded this with the memory. It may be unverified."
        } else {
            result.evidenceNote = "I have no stored evidence for this memory."
        }
        if !turn.untrustedSteering, let ask = record.evidence?.objectValue?["ask"]?.stringValue {
            result.ask = try await Met.told(ask, dataRoot: dataRoot)
        }
        return try result.answer(status: "ok")
    }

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
