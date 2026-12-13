import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ToolResult.swift` | `ToolResult`: parse replies once for core decisions; retain the JSON payload for the model, transcript and trace |

public struct ToolResult: Sendable {
    package static let recordedPermissionCardField = "original_permission_card_up"

    package enum ActivityVerdict: Sendable {
        case waitingOnPermission
        case result(ChatToolOutcome.ExactResultClass)

        package var wireValue: String {
            switch self {
            case .waitingOnPermission: "waiting"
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
        ChatToolOutcome.permissionCardIsUp(payload) ? .waitingOnPermission : .result(result)
    }

    package static let receiptPage = "page"
    package static let receiptLabel = "label"
    package static let receiptOwner = "owner"
    package static let receiptSideEffects = "side_effects"
    package static let receiptUnderlyingCall = "underlying_call"

    private static let wrappedReceiptFields = [receiptPage, receiptLabel, receiptOwner, receiptSideEffects, receiptUnderlyingCall]
    private static let argumentReceiptFields: Set<String> = ["argument_form", "understood"]
    private static let receiptNotes: Set<String> = [
        "guide", "remedy", "next_call", "sense_provenance", "side_effects_not_observed", "decided_by",
    ]
    private static let formEnvelope = argumentReceiptFields.union([
        "action", "result", "status", "execution", "effect", "read_only", "irreversible", "result_class",
    ])
    private static let bareExpectReceiptFields = formEnvelope.union(receiptNotes).subtracting(["result"])
    package static let worldReceiptFields = ["world", "world_evidence", "left_behind"]

    package static func stepAnswer(_ receipt: JSONValue) -> JSONValue {
        stepAnswer(receipt, excluding: receiptNotes, keepingResultContinuation: true)
    }

    package static func bareExpectAnswer(_ receipt: JSONValue) -> JSONValue {
        stepAnswer(receipt, excluding: bareExpectReceiptFields)
    }

    private static func stepAnswer(_ receipt: JSONValue, excluding excluded: Set<String>, keepingResultContinuation: Bool = false) -> JSONValue {
        guard case .object(var fields) = receipt else { return receipt }
        if fields["action"] != nil, fields["argument_form"] != nil, fields.keys.allSatisfy(formEnvelope.contains),
           let result = fields["result"], result.objectValue == nil {
            return result
        }
        for key in argumentReceiptFields { fields.removeValue(forKey: key) }
        var continuation: JSONValue?
        if fields["action"] != nil, let result = fields["result"] {
            for key in wrappedReceiptFields { fields.removeValue(forKey: key) }
            if case .object(let answer) = result {
                fields.removeValue(forKey: "result")
                fields.merge(answer) { _, own in own }
                continuation = answer["next_call"]
            }
        }
        for key in excluded { fields.removeValue(forKey: key) }
        if keepingResultContinuation { fields["next_call"] = continuation }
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
        carriesFailureEvidence = ChatToolOutcome.carriesFailureEvidence(payload)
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
