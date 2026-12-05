import Foundation
// Blueprint: | `LLMMessageStreamEvent.swift` | Provider stream events and tool boundary reasons |

public enum LLMToolBoundaryReason: String, Sendable, Equatable {
    case repeatedBlock, repeatedAction, fabricatedResult, postCallProse, outputLimit, incompleteCall, interrupted
    /// The provider's safety layer stopped the reply (stop_reason refusal).
    case refusal

    public init?(stopReason: String?) {
        switch stopReason {
        case "max_tokens": self = .outputLimit
        case "refusal": self = .refusal
        default: return nil
        }
    }
}

public enum LLMMessageStreamEvent: Sendable, Equatable {
    case textDelta(String)
    case toolCall(LLMStreamToolCall)
    /// Complete calls survive; the tail after them was withheld by the client.
    case toolBoundary(LLMToolBoundaryReason)
    /// Presentation only: the message ended, but the response remains open.
    case replyTextSettled(Bool)
    /// Provider activity advances liveness without adding user-visible reply content.
    case keepAlive
    case callInput(LLMStreamCallInput)
}
