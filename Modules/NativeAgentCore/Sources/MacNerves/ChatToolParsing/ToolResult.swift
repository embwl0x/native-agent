import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ToolResult.swift` | `ToolResult`: parse replies once for core decisions; retain the JSON payload for the model, transcript and trace |

public struct ToolResult: Sendable {
    package static let formEnvelope: Set<String> = ["action", "result", "status", "execution", "argument_form", "understood", "effect", "read_only", "irreversible"]
    package static let worldReceiptFields = ["world", "world_evidence", "left_behind"]

    /// What came back from a call: object results unwrapped, model guidance, remedies, provenance and the agent's own echoed arguments kept out.
    /// A script receives this; a batch's expect and found read it.
    package static func stepAnswer(_ receipt: JSONValue) -> JSONValue {
        guard case .object(var fields) = receipt else { return receipt }
        if fields["action"] != nil, fields["argument_form"] != nil, fields.keys.allSatisfy(formEnvelope.contains),
           let result = fields["result"], result.objectValue == nil {
            return result
        }
        fields.removeValue(forKey: "argument_form")
        fields.removeValue(forKey: "understood")
        if fields["action"] != nil, case .object(let result)? = fields["result"] {
            fields.removeValue(forKey: "result")
            fields.merge(result) { _, own in own }
        }
        for key in ["guide", "remedy", "next_call", "sense_provenance"] { fields.removeValue(forKey: key) }
        return .object(fields)
    }

    public let payload: JSONValue
    /// The shared exact classification from the owner's outcome and failure evidence; effects alone do not establish failure.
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

    package var executionUnconfirmed: Bool {
        outcome == .unknown && said("outcome_unknown") && payload.objectValue?["execution"] == .string("executed")
    }
}
