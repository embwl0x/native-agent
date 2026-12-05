import NativeAgentCore
// Blueprint: | `LLMCall+PrefixTelemetry.swift` | Call slots for prefix telemetry and Anthropic cache reuse |

private enum PrefixMeasurementPart: LLMCallPart { static let unset: ConversationPrefixTelemetrySink? = nil }
private enum AnthropicReusePart: LLMCallPart { static let unset = false }

extension LLMCall {
    public var prefixMeasurement: ConversationPrefixTelemetrySink? {
        get { self[PrefixMeasurementPart.self] }
        set { self[PrefixMeasurementPart.self] = newValue }
    }
    public var requestShapeUnmeasured: Bool { prefixMeasurement?.marksRequestShapeUnmeasured == true }
    public var withinTurnReuse: Bool {
        get { self[AnthropicReusePart.self] }
        set { self[AnthropicReusePart.self] = newValue }
    }
}
