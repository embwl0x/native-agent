// Blueprint: | `LLMUsageAccounting.swift` | Logical input counts and provider conventions shared by live and persisted usage |

package enum LLMUsageAccounting {
    package static func additiveInputCounters(for provider: String) -> Bool {
        provider.lowercased().contains("anthropic")
    }

    package static func logicalInputTokens(input: Int?, cacheRead: Int?, cacheCreation: Int?, additive: Bool) -> Int? {
        guard let input, input >= 0 else { return nil }
        guard additive else { return input }
        guard let cacheRead, cacheRead >= 0, let cacheCreation, cacheCreation >= 0 else { return nil }
        let (subtotal, firstOverflow) = input.addingReportingOverflow(cacheRead)
        guard !firstOverflow else { return nil }
        let (total, overflow) = subtotal.addingReportingOverflow(cacheCreation)
        return overflow ? nil : total
    }
}
