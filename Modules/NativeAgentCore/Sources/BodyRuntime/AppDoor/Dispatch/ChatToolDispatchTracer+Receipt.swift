import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
import MindCore
import DeskCore
// Blueprint: | `ChatToolDispatchTracer+Receipt.swift` | Select and redact result fields for dispatch receipts and act accounts |

extension ChatToolDispatchTracer {
    static func receiptFields(_ value: JSONValue, forAccount: Bool = false) -> JSONValue {
        switch value {
        case .object(let object):
            var fields: [String: JSONValue] = [:]
            for key in ["world", "id", "receipt_id", "run_id", "runId", "job_id", "message_id", "session_id", "handle",
                        "status", "outcome", "final_status", "preview", "effects", "execution", "read_only", "skill", "would_card", "approver",
                        "ability", "version", "at", "reason", "checker", "detail", "message", "dispatch_receipt_id",
                            "preview_scope", "exit_code", "timed_out",
                        "result_handle", "result_ref", "read_ref", "digest", "sha256", "has_more", "next_offset", "next", "runsPath", "report_id",
                        "index", "model", "model_id", "reasoning_effort", "reasoningEffort", "provider"] {
                if forAccount, case .string(let text)? = object[key] { fields[key] = .string(text) }
                else { fields[key] = object[key].flatMap(receiptScalar) }
            }
            let exchanges = object["exchanges"]?.arrayValue
            let single = exchanges?.count == 1 ? exchanges?.first?.objectValue?["message_facts"] : nil
            if case .object(let facts)? = object["message_facts"] ?? single {
                var kept: [String: JSONValue] = [:]
                for key in ["accepted", "departure", "reached", "read"] {
                    guard case .object(let fact)? = facts[key] else { continue }
                    kept[key] = .object(fact.filter { ["state", "id", "boundary"].contains($0.key) }.compactMapValues(receiptScalar))
                }
                kept["delivered_at"] = facts["delivered_at"].flatMap(receiptScalar)
                kept["standing"] = facts["standing"].flatMap(receiptScalar)
                kept["id"] = facts["id"].flatMap(receiptScalar)
                if case .object(let locator)? = facts["read_with"], let action = locator["action"].flatMap(receiptScalar),
                   case .object(let args)? = locator["args"] {
                    let identity = args.filter { ["agent", "conversation", "exchange", "message_id", "session_id", "job"].contains($0.key) }
                    kept["read_with"] = TurnTraceRedactor.redactValue(.object(["action": action,
                        "args": .object(identity.compactMapValues(receiptScalar))]))
                }
                fields["message_facts"] = .object(kept)
            }
            if forAccount {
                fields["execution"] = nil
                for key in ["changed", "world_evidence", "left_behind", "checks_not_run",
                            "error", "failure_code", "readback_failure", "returned"] {
                    fields[key] = object[key]
                }
                if let side = object["side_effects"]?.objectValue {
                    let observed = side.filter { $0.key != "not_observed" && $0.value != .array([]) }
                    if !observed.isEmpty { fields["side_effects"] = .object(observed) }
                } else {
                    fields["side_effects"] = object["side_effects"]
                }
            } else if case .array(let checks)? = object["checks_not_run"] {
                fields["checks_not_run"] = .array(checks.prefix(8).compactMap { check in
                    guard case .string(let text) = check else { return nil }
                    return .string(ChatSecretRedactor.redactText(String(text.prefix(160))))
                })
                if checks.count > 8 { fields["checks_not_run_omitted"] = .int(Int64(checks.count - 8)) }
            }
            if !forAccount, let ran = object["ran"]?.arrayValue?.compactMap(\.stringValue) ?? MacChatTurnActivityBoundary.called(object["calls"]) {
                fields["ran"] = .array(ran.prefix(24).map { .string(ChatSecretRedactor.redactText(String($0.prefix(120)))) })
            }
            if let remedy = object["remedy"] { fields["remedy"] = TurnTraceRedactor.redactValue(remedy) }
            for key in ["execution", "receipt", "result", "error", "stopped", "detail", "workers", "results", "outputs", "agents", "routing",
                        "synthesis", "next", "ability_run"] {
                if forAccount && key == "error" { continue }
                guard let field = object[key], field.objectValue != nil || field.arrayValue != nil else { continue }
                let kept = receiptFields(field, forAccount: forAccount)
                if !forAccount || kept != .object([:]) { fields[key] = kept }
            }
            return .object(fields)
        case .array(let values): return .array(values.map { receiptFields($0, forAccount: forAccount) })
        default: return .null
        }
    }

    private static func receiptScalar(_ value: JSONValue) -> JSONValue? {
        switch value {
        case .string(let text) where text.utf8.count <= 512: return .string(ChatSecretRedactor.redactText(text))
        case .bool, .int, .double, .null: return value
        default: return nil
        }
    }
}
