import CoreFoundation
import Foundation
import PersistenceCore
import NativeAgentCore
import os
import SenseCore
// Blueprint: | `LLMUsage.swift` | Provider usage parsing and streaming accumulation |

public struct LLMUsage: Sendable, Equatable {
    public var additiveInputCounters: Bool
    public var inputTokens: Int?
    public var outputTokens: Int?
    public var reasoningOutputTokens: Int?
    public var cacheReadInputTokens: Int?
    public var cacheCreationInputTokens: Int?
    public var cacheWriteInputTokens: Int?
    public var cacheWrite30mInputTokens: Int?
    public var cacheWrite12hInputTokens: Int?
    public var cacheWrite5mInputTokens: Int?
    public var cacheWrite1hInputTokens: Int?

    public init(
        inputTokens: Int? = nil,
        outputTokens: Int? = nil,
        reasoningOutputTokens: Int? = nil,
        cacheReadInputTokens: Int? = nil,
        cacheCreationInputTokens: Int? = nil,
        cacheWriteInputTokens: Int? = nil,
        cacheWrite30mInputTokens: Int? = nil,
        cacheWrite12hInputTokens: Int? = nil,
        cacheWrite5mInputTokens: Int? = nil,
        cacheWrite1hInputTokens: Int? = nil,
        additiveInputCounters: Bool = false
    ) {
        self.cacheWrite5mInputTokens = cacheWrite5mInputTokens
        self.cacheWrite1hInputTokens = cacheWrite1hInputTokens
        self.additiveInputCounters = additiveInputCounters
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.reasoningOutputTokens = reasoningOutputTokens
        self.cacheReadInputTokens = cacheReadInputTokens
        self.cacheCreationInputTokens = cacheCreationInputTokens
        self.cacheWriteInputTokens = cacheWriteInputTokens
        self.cacheWrite30mInputTokens = cacheWrite30mInputTokens
        self.cacheWrite12hInputTokens = cacheWrite12hInputTokens
    }

    public var isEmpty: Bool {
        inputTokens == nil && outputTokens == nil && reasoningOutputTokens == nil
            && cacheReadInputTokens == nil && cacheCreationInputTokens == nil
            && cacheWriteInputTokens == nil && cacheWrite30mInputTokens == nil && cacheWrite12hInputTokens == nil
            && cacheWrite5mInputTokens == nil && cacheWrite1hInputTokens == nil
    }

    public static func persistedAdditiveInputCounters(_ value: JSONValue?, provider: String) -> Bool {
        value?.boolValue ?? LLMUsageAccounting.additiveInputCounters(for: provider)
    }

    public func logicalInputTokens() -> Int? {
        LLMUsageAccounting.logicalInputTokens(input: inputTokens, cacheRead: cacheReadInputTokens,
                                              cacheCreation: cacheCreationInputTokens, additive: additiveInputCounters)
    }

    static func intValue(_ raw: Any?) -> Int? {
        if let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
        if let i = raw as? Int, i >= 0 { return i }
        if let d = raw as? Double, d.isFinite, d >= 0 { return Int(exactly: d) }
        return nil
    }

    public static func fromAnthropic(_ obj: [String: Any]?) -> LLMUsage {
        guard let obj else { return LLMUsage() }
        let created = obj["cache_creation"] as? [String: Any]
        return LLMUsage(
            inputTokens: intValue(obj["input_tokens"]),
            outputTokens: intValue(obj["output_tokens"]),
            reasoningOutputTokens: intValue((obj["output_tokens_details"] as? [String: Any])?["thinking_tokens"]),
            cacheReadInputTokens: intValue(obj["cache_read_input_tokens"]),
            cacheCreationInputTokens: intValue(obj["cache_creation_input_tokens"]),
            cacheWrite5mInputTokens: intValue(created?["ephemeral_5m_input_tokens"]),
            cacheWrite1hInputTokens: intValue(created?["ephemeral_1h_input_tokens"]),
            additiveInputCounters: true
        )
    }

    public static func fromOpenAIResponses(_ obj: [String: Any]?) -> LLMUsage {
        guard let obj else { return LLMUsage() }
        let details = obj["input_tokens_details"] as? [String: Any]
        let writes = details?["cache_write_tokens_details"] as? [String: Any]
        return LLMUsage(
            inputTokens: intValue(obj["input_tokens"]),
            outputTokens: intValue(obj["output_tokens"]),
            reasoningOutputTokens: intValue((obj["output_tokens_details"] as? [String: Any])?["reasoning_tokens"]),
            cacheReadInputTokens: intValue(details?["cached_tokens"]),
            cacheWriteInputTokens: intValue(details?["cache_write_tokens"]),
            cacheWrite30mInputTokens: intValue(writes?["ttl_30m_tokens"]),
            cacheWrite12hInputTokens: intValue(writes?["ttl_12h_tokens"])
        )
    }

    public static func fromOpenAIChatCompletions(_ obj: [String: Any]?) -> LLMUsage {
        guard let obj else { return LLMUsage() }
        let details = obj["prompt_tokens_details"] as? [String: Any]
        return LLMUsage(
            inputTokens: intValue(obj["prompt_tokens"]),
            outputTokens: intValue(obj["completion_tokens"]),
            reasoningOutputTokens: intValue((obj["completion_tokens_details"] as? [String: Any])?["reasoning_tokens"]),
            cacheReadInputTokens: intValue(details?["cached_tokens"]),
            cacheCreationInputTokens: nil,
            cacheWriteInputTokens: intValue(details?["cache_write_tokens"])
        )
    }

    static func fromDeepSeekChatCompletions(_ obj: [String: Any]) -> LLMUsage {
        var usage = fromOpenAIChatCompletions(obj)
        if let hit = intValue(obj["prompt_cache_hit_tokens"]) {
            usage.cacheReadInputTokens = hit
            if usage.inputTokens == nil, let miss = intValue(obj["prompt_cache_miss_tokens"]) {
                let (total, overflow) = hit.addingReportingOverflow(miss)
                if !overflow { usage.inputTokens = total }
            }
        }
        return usage
    }

    public mutating func merge(_ other: LLMUsage) {
        additiveInputCounters = additiveInputCounters || other.additiveInputCounters
        if let v = other.inputTokens { inputTokens = v }
        if let v = other.outputTokens { outputTokens = v }
        if let v = other.reasoningOutputTokens { reasoningOutputTokens = v }
        if let v = other.cacheReadInputTokens { cacheReadInputTokens = v }
        if let v = other.cacheCreationInputTokens { cacheCreationInputTokens = v }
        if let v = other.cacheWriteInputTokens { cacheWriteInputTokens = v }
        if let v = other.cacheWrite30mInputTokens { cacheWrite30mInputTokens = v }
        if let v = other.cacheWrite12hInputTokens { cacheWrite12hInputTokens = v }
        if let v = other.cacheWrite5mInputTokens { cacheWrite5mInputTokens = v }
        if let v = other.cacheWrite1hInputTokens { cacheWrite1hInputTokens = v }
    }
}
