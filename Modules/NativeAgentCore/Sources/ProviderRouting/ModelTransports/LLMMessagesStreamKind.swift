// Blueprint: | `LLMMessagesStreamKind.swift` | Call-scoped message delivery kind |

public enum LLMMessagesStreamKind: String, Sendable {
    case incremental
    @TaskLocal public static var current: LLMMessagesStreamKind?
}
