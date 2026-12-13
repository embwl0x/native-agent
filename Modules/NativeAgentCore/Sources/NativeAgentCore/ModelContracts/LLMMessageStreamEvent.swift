import Foundation
// Blueprint: | `LLMMessageStreamEvent.swift` | Provider stream events and tool boundary reasons |

public enum LLMToolBoundaryReason: String, Sendable, Equatable {
    case repeatedBlock, repeatedAction, fabricatedResult, postCallProse, outputLimit, incompleteCall, interrupted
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
    case toolBoundary(LLMToolBoundaryReason)
    case replyTextSettled(Bool)
    case keepAlive
    case callInput(LLMStreamCallInput)
}
