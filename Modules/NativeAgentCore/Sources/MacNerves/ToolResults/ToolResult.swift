import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ToolResult.swift` | `ToolResult`: parse replies once for core decisions and own the names of a receipt's plumbing (the door's stamp, a process run's proof); retain the JSON payload for the transcript and trace |

public struct ToolResult: Sendable {
    package static let recordedPermissionCardField = "original_permission_card_up"

    package enum ActivityVerdict: Sendable {
        case waitingOnPermission, underWay
        case result(ChatToolOutcome.ExactResultClass)

        package var wireValue: String {
            switch self {
            case .waitingOnPermission: "waiting"
            case .underWay: "under_way"
            case .result(let result): result.rawValue
            }
        }
    }

    package var activityVerdict: ActivityVerdict {
        activityVerdict(result: outcome)
    }

    package var recordedActivityVerdict: ActivityVerdict {
        guard let recorded = ChatToolOutcome.recordedResultClass(payload) else { return activityVerdict }
        if payload.objectValue?[Self.recordedPermissionCardField] == .bool(true) { return .waitingOnPermission }
        return activityVerdict(result: recorded)
    }

    private func activityVerdict(result: ChatToolOutcome.ExactResultClass) -> ActivityVerdict {
        if ChatToolOutcome.permissionCardIsUp(payload) { return .waitingOnPermission }
        return result == .succeeded && status.map(ChatToolOutcome.inProgressStatuses.contains) == true ? .underWay : .result(result)
    }

    package static let receiptPage = "page"
    package static let receiptLabel = "label"
    package static let receiptOwner = "owner"
    package static let receiptSideEffects = "side_effects"
    package static let receiptUnderlyingCall = "underlying_call"

    package static let wrappedReceiptFields = [receiptPage, receiptLabel, receiptOwner, receiptSideEffects, receiptUnderlyingCall]
    private static let argumentReceiptFields: Set<String> = ["argument_form", "understood"]
    package static let answeredReceiptFields = argumentReceiptFields.union(["dispatch_receipt_id", "dispatch_receipt_source"])
    package static let kindReceiptFields = [ActDid.key, "effect", "read_only", "irreversible"]
    package static let doorReceiptFields = answeredReceiptFields.union(kindReceiptFields + [ActCame.key, "action", "execution", "decided_by"])
    package static let processReceiptFields: Set<String> = [
        "tool", "run_id", "runId", "process_exit_code", "duration_ms", "durationMs", "timeout_seconds_effective", "timed_out", "ran", "sandboxed", "sandbox_mode",
        "outer_sandbox_policy", "audit_path", "summary",
    ]
    private static let receiptNotes: Set<String> = [
        "guide", "remedy", "next_call", "sense_provenance", "side_effects_not_observed", "decided_by",
    ]
    private static let formEnvelope = argumentReceiptFields.union([
        "action", "result", "status", "execution", "result_class", "hand", ActCame.key,
        WhoseWords.key, WhoseWords.sightKey,
    ] + kindReceiptFields)
    package static let bodyReceiptFields = ["ok", "success", "operation_id", "operation_state", "verification", "verified"]
    package static let worldReceiptFields = ["world", "world_evidence", "left_behind"]

    package static func cutShort(_ fields: [String: JSONValue]) -> Bool {
        fields["full_result_retained"] == .bool(false) || fields["reply_truncated"] == .bool(true)
            || (fields["omitted_bytes"]?.integerValue ?? 0) > 0
            || fields.contains { key, value in
                (key == "truncated" || key.hasSuffix("_truncated")) && (value == .bool(true) || value.arrayValue?.isEmpty == false)
            }
    }

    package static func stepAnswer(_ receipt: JSONValue) -> JSONValue {
        guard case .object(var fields) = receipt else { return receipt }
        if fields["said"]?.objectValue?["stands"] != nil { fields["said"] = nil }
        if fields["action"] != nil, fields["argument_form"] != nil, fields.keys.allSatisfy(formEnvelope.contains),
           let result = fields["result"], result.objectValue == nil {
            return result
        }
        for key in argumentReceiptFields.union(fields["action"] == nil ? [ActDid.key] : kindReceiptFields) { fields.removeValue(forKey: key) }
        if fields[ActCame.key] == ActCame(.done).json { fields.removeValue(forKey: ActCame.key) }
        var continuation: JSONValue?
        if fields["action"] != nil, let result = fields["result"] {
            for key in wrappedReceiptFields { fields.removeValue(forKey: key) }
            if case .object(let answer) = result {
                fields.removeValue(forKey: "result")
                fields.merge(answer) { _, own in own }
                continuation = answer["next_call"]
            }
        }
        for key in receiptNotes { fields.removeValue(forKey: key) }
        fields["next_call"] = continuation
        return .object(fields)
    }

    public let payload: JSONValue
    public let outcome: ChatToolOutcome.ExactResultClass
    public let status: String?
    public let effects: ToolFailureError.Effects?
    public let failure: String?
    public let remedy: JSONValue?
    public let isOpen: Bool
    public let isWaitingInteraction: Bool
    public let carriesFailureEvidence: Bool

    public init(_ payload: JSONValue) {
        self.payload = payload
        let outcome = ChatToolOutcome.exactResultClass(payload)
        self.outcome = outcome
        let fields: [String: JSONValue] = if case .object(let fields) = payload { fields } else { [:] }
        status = (fields["status"] ?? fields["state"])?.stringValue?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        effects = fields["effects"]?.stringValue.flatMap(ToolFailureError.Effects.init(rawValue:))
        failure = switch fields["error"] {
        case .string(let text)? where !text.isEmpty: text
        case .object(let error)?: error["message"]?.stringValue ?? error["detail"]?.stringValue
        default: nil
        }
        remedy = fields["remedy"]
        isOpen = ChatToolOutcome.saysOutcomeOpen(payload)
        isWaitingInteraction = ChatToolOutcome.isWaitingInteraction(payload, verdict: outcome)
        carriesFailureEvidence = outcome.isFailure
    }

    public func hasReadEvidence(completeOnly: Bool = false) -> Bool {
        ChatToolOutcome.hasReadEvidence(payload, completeOnly: completeOnly, verdict: outcome)
    }

    public func said(_ word: String) -> Bool { status == word }

    package var explicitlyUnconfirmed: Bool {
        outcome == .unknown && (said("unknown") || said("outcome_unknown")
            || payload.objectValue?["result_class"] == .string(ChatToolOutcome.ExactResultClass.unknown.rawValue))
    }

    package var executionUnconfirmed: Bool {
        outcome == .unknown && said("outcome_unknown") && payload.objectValue?["execution"] == .string("executed")
    }
}
