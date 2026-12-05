import NativeAgentCore
// Blueprint: | `LLMCall+InspectorThinking.swift` | Call-owned opt-in for Inspector thinking tokens |

private enum InspectorThinkingPart: LLMCallPart { static let unset = false }

extension LLMCall {
    public var inspectorThinkingSummarized: Bool {
        get { self[InspectorThinkingPart.self] }
        set { self[InspectorThinkingPart.self] = newValue }
    }
}
