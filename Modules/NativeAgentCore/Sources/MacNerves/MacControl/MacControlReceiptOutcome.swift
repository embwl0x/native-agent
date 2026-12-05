import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacControlReceiptOutcome.swift` | Project operation and verification status into a Mac receipt outcome |

public enum MacControlReceiptOutcome: String, Sendable, Equatable {
    case running
    case succeeded
    case failed
    case refused
    case cancelled
    case timedOut = "timed_out"
    case effectUnconfirmed = "effect_unconfirmed"

    public var sentence: String {
        switch self {
        case .running: return "Still running"
        case .succeeded: return "Completed"
        case .failed: return "Failed"
        case .refused: return "Refused"
        case .cancelled: return "Cancelled"
        case .timedOut: return "Timed out"
        case .effectUnconfirmed: return "Outcome unknown; inspect the affected app before another action"
        }
    }

    public static func projecting(
        state: MacControlOperationState?,
        verification: MotorVerificationState?
    ) -> MacControlReceiptOutcome? {
        guard let state else { return nil }
        switch state {
        case .accepted, .started, .cancelRequested: return .running
        case .cancelAcknowledged: return .cancelled
        case .timedOut: return .timedOut
        case .outcomeUnknown: return .effectUnconfirmed
        case .failed: return .failed
        case .blocked, .refused: return .refused
        case .completed:
            switch verification {
            case .failed: return .failed
            case .unverified: return .effectUnconfirmed
            default: return .succeeded
            }
        }
    }

    /// Return nil for envelopes without a Mac operation record so unrelated tool results retain their own classification.
    public static func projecting(envelope: JSONValue) -> MacControlReceiptOutcome? {
        guard case .object(let fields) = envelope,
              case .string(let rawState)? = fields["operationState"],
              let state = MacControlOperationState(rawValue: rawState)
        else { return nil }
        let verification: MotorVerificationState? = {
            guard case .string(let raw)? = fields["verification"] else { return nil }
            return MotorVerificationState(rawValue: raw)
        }()
        return projecting(state: state, verification: verification)
    }
}
