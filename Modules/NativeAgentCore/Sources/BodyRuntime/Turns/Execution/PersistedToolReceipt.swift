import Foundation
import PersistenceCore
import MacNerves
import NativeAgentCore

// Blueprint: | `PersistedToolReceipt.swift` | `PersistedToolReceipt.project`; `TurnEngine.effect`: the turn program's word for what a round's calls did; `TurnEngine.leavesReading`: whether a call ended on something it read, or changed nothing, so its answer is still to be read |

extension TurnEngine {
    nonisolated static func effect(_ receipt: JSONValue) -> String? {
        let did = ActDid.inOrder(receipt)
        if did.contains(where: { [.kept, .sent, .changed].contains($0) }) { return AppToolExecutor.doorFinal(receipt) ? "irreversible" : "write" }
        return did.contains(.ran) ? "part" : did.isEmpty ? nil : "read"
    }

    nonisolated static func leavesReading(_ receipt: JSONValue) -> Bool {
        let did = ActDid.inOrder(receipt)
        return did.firstIndex { $0 != .looked }.map { did[$0...].contains(.looked) } ?? true
    }
}

enum PersistedToolReceipt {
    nonisolated static func isNerveRefusal(_ value: JSONValue) -> Bool {
        let fields = value.objectValue
        let reason = fields?["reason"] ?? fields?["evidence"]?.objectValue?["reason"]
        return reason == .string("turn_nerve")
    }

    static func asksJudgment(_ value: JSONValue?) -> Bool {
        judgmentRequest(value) != nil
    }

    static func judgmentRequest(_ value: JSONValue?) -> JSONValue? {
        let fields = value?.objectValue
        let returned = fields?["returned"]?.objectValue ?? fields?["result"]?.objectValue?["returned"]?.objectValue
        guard let needs = returned?["needs_me"], needs != .null, needs != .bool(false) else { return nil }
        return needs
    }

    static func project(tool: String, value: JSONValue, json: String, maximumCharacters: Int) -> String? {
        let length = json.count
        guard length > maximumCharacters else { return nil }
        let reply = ToolResult(value)
        let read = ["read_page", "read_file", "list_dir"].contains(tool) && value.objectValue != nil
        var fields: [String: JSONValue] = [
            "original_result_class": .string(reply.outcome.rawValue),
            "original_characters": .int(Int64(length)),
            "transcript_projection": .string(read ? "bounded_read_receipt" : "bounded_tool_receipt"),
            "full_result_in_transcript": .bool(false),
        ]
        if case .waitingOnPermission = reply.activityVerdict {
            fields[ToolResult.recordedPermissionCardField] = .bool(true)
        }
        let original = value.objectValue ?? [:]
        var messageSize = 0
        if !read, let facts = ChatTranscriptEvidenceRendering.receiptField("message_facts", in: value)?.objectValue,
           case .string(let id)? = facts["id"].flatMap(safeScalar), case .string(let word)? = facts["standing"].flatMap(safeScalar),
           !id.isEmpty, !word.isEmpty {
            let message = JSONValue.object(["id": .string(id), "standing": .string(word)])
            if let size = try? JSONValue.object(["message_facts": message]).serialize(pretty: false).count, size <= 1_000 {
                fields["message_facts"] = message
                messageSize = size
            }
        }
        var omitted: [String] = []
        var evidence: [String: JSONValue] = [:]
        if read {
            let rootKeys = ["status", "reason", ActCame.key, "ok", "id", "created_at", "createdAt", "url", "path", "version", "snapshot",
                            "offset", "bytes", "returned_bytes", "count", "total_visible", "total_matching",
                            "has_more", "truncated", "name_contains", "case_sensitive"]
            let coverageKeys = ["complete", "extraction_status", "http_status", "response_complete",
                                "body_truncated", "text_truncated", "retained_body_bytes", "observed_body_bytes",
                                "body_byte_limit", "extracted_characters", "requested_url", "final_url", "content_type",
                                "declared_charset", "decoded_encoding", "encoding_source", "discarded_terminal_bytes", "encoding_error"]
            evidence = selectScalars(original, keys: rootKeys, budget: 1_500, prefix: "", omitted: &omitted)
            if case .object(let coverage)? = original["coverage"] {
                evidence["coverage"] = .object(selectScalars(coverage, keys: coverageKeys, budget: 2_000,
                                                            prefix: "coverage.", omitted: &omitted))
            } else if let coverage = original["coverage"], let value = safeScalar(coverage) {
                evidence["coverage"] = value
            }
            if case .object(let source)? = original["source_receipt"] {
                evidence["source_receipt"] = .object(selectScalars(source,
                    keys: ["path", "purpose", "source_id", "contents", "retention", "read_tool", "access"],
                    budget: 1_500, prefix: "source_receipt.", omitted: &omitted))
            }
            if case .object(let selection)? = original["selection"] {
                evidence["selection"] = .object(selectScalars(selection,
                    keys: ["mode", "find", "paragraphs_around", "matching_paragraphs", "returned_match_paragraphs",
                           "has_more_matches", "next_after", "whole_text_returned", "returned_characters", "note"],
                    budget: 1_000, prefix: "selection.", omitted: &omitted))
            }
            if let next = original["next"], next != .null {
                if ChatTranscriptEvidenceRendering.historicalContinuationIsExact(next) {
                    evidence["next"] = next
                    evidence["continuation_note"] = .string("""
                        Historical read continuation. Access and source-version checks depend on the reader; changed source content may require a \
                        fresh read.
                        """)
                } else {
                    omitted.append("next")
                    evidence["continuation_note"] = .string("""
                        Historical continuation unavailable: oversized, redacted or invalid. Read the source afresh; do not reconstruct this \
                        continuation.
                        """)
                }
            }
            fields.merge([
                "evidence": .object(evidence),
                "evidence_fields_omitted": .array(omitted.map(JSONValue.string)),
                "verification_scope": .string("historical_tool_response_not_current_source_state"),
                "note": .string("""
                    Result truncated in transcript. Evidence fields describe the original read; the preview is incomplete. This receipt does \
                    not promise that the full source is still retained. Do not repeat an action merely to recover its output.
                    """),
            ]) { _, selected in selected }
        } else {
            for key in ["status", "ok", "success", "isError", "is_error", "failed", "refused", "timed_out", "timeout",
                        "partial", "streamClosed", "exit_code", "operation_state", "operationState", "verification",
                        "detail", "message", "reason", "error", "remedy", "next_step", "summary", "effects", ActCame.key] {
                guard let value = original[key] else { continue }
                let safe: JSONValue
                if case .string(let text) = value {
                    safe = .string(String(ChatSecretRedactor.redactText(text).prefix(600)))
                    if text.count > 600 { omitted.append(key) }
                } else {
                    guard let encoded = try? value.serialize(pretty: false), encoded.count <= 1_000,
                          let redacted = try? JSONValue.parse(Data(ChatSecretRedactor.redactText(encoded).utf8)) else {
                        omitted.append(key)
                        continue
                    }
                    safe = redacted
                }
                var candidate = fields
                candidate[key] = safe
                guard let encoded = try? JSONValue.object(candidate).serialize(pretty: false),
                      encoded.count <= maximumCharacters - 1_000 else { omitted.append(key); continue }
                fields = candidate
            }
            fields["bounded_fields"] = .array(omitted.map(JSONValue.string))
        }
        func asked(_ value: JSONValue?) -> String? {
            guard let needs = Self.judgmentRequest(value),
                  let text = needs.stringValue ?? (try? needs.serialize(pretty: false)) else { return nil }
            return String(ChatSecretRedactor.redactText(text).prefix(300))
        }
        var asks = asked(.object(original)).map { [$0] } ?? []
        for key in ["receipts", "calls", "steps", "results"] {
            for (index, step) in (original[key]?.arrayValue ?? []).enumerated() {
                if let ask = asked(step) { asks.append("step \(index + 1): " + ask) }
            }
        }
        if !asks.isEmpty { fields["asked_for_judgment_then"] = .string(String(asks.joined(separator: " | ").prefix(600))) }
        var previewLimit = max(0, maximumCharacters / 2 - messageSize)
        while true {
            fields["preview"] = .string(String(ChatSecretRedactor.redactText(String(json.prefix(previewLimit + 512))).prefix(previewLimit)))
            guard let serialized = try? JSONValue.object(fields).serialize(pretty: false) else { return nil }
            if serialized.count <= maximumCharacters { return serialized }
            if previewLimit == 0 {
                guard read, let key = ["coverage", "source_receipt", "selection"].first(where: { evidence[$0] != nil }) else { return nil }
                evidence.removeValue(forKey: key)
                omitted.append(key)
                fields["evidence"] = .object(evidence)
                fields["evidence_fields_omitted"] = .array(omitted.map(JSONValue.string))
                continue
            }
            previewLimit /= 2
        }
    }

    private static func selectScalars(
        _ object: [String: JSONValue], keys: [String], budget: Int, prefix: String, omitted: inout [String]
    ) -> [String: JSONValue] {
        var result: [String: JSONValue] = [:]
        for key in keys {
            guard let raw = object[key] else { continue }
            guard let value = safeScalar(raw) else { omitted.append(prefix + key); continue }
            var candidate = result
            candidate[key] = value
            guard let encoded = try? JSONValue.object(candidate).serialize(pretty: false), encoded.count <= budget else {
                omitted.append(prefix + key)
                continue
            }
            result = candidate
        }
        return result
    }

    private static func safeScalar(_ value: JSONValue) -> JSONValue? {
        switch value {
        case .string(let text):
            guard text.count <= 512 else { return nil }
            return .string(ChatSecretRedactor.redactText(text))
        case .int, .double, .bool, .null: return value
        case .object, .array: return nil
        }
    }
}
