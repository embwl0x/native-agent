import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `UsageAnswer.swift` | Retained model calls by the requested facet with separate measurements per provider, model, input convention and OpenRouter key source |

public struct UsageCounts: Codable, Sendable {
    public let group: String?
    public let lastCallAt: String?
    public let calls: Int64
    public let units: [Unit]

    public struct Unit: Codable, Sendable {
        public let provider: String
        public let model: String
        public let inputIncludesCache: Bool?
        public let ownKey: Bool?
        public let calls: Int64
        public let measured: [String: Int64]
        public let missingFields: [String: Int64]
        public let openRouterCredits: String?
        public let costsReported: Int64?
    }
}

struct UsageGroup {
    private struct Kind: Hashable {
        let provider: String
        let model: String
        let additive: Bool?
        let ownKey: Bool?
    }

    private struct Sums {
        var calls: Int64 = 0
        var measured: [String: Int64] = [:]
        var missing: [String: Int64] = [:]
        var credits: Decimal? = 0
        var costs: Int64 = 0

        private static let measurements = [
            "inputTokens", "cacheReadInputTokens", "cacheCreationInputTokens", "cacheWriteInputTokens",
            "cacheWrite5mInputTokens", "cacheWrite1hInputTokens", "cacheWrite30mInputTokens", "cacheWrite12hInputTokens",
            "outputTokens", "reasoningOutputTokens", "durationMs"
        ].map { ($0, AnswerName($0).stringValue) }

        mutating func add(_ fields: [String: JSONValue], charge: [String: JSONValue]?) throws {
            calls += 1
            for (field, key) in Self.measurements {
                guard let value = try TraceMeasurement.value(fields[field], field: field) else {
                    missing[key, default: 0] += 1
                    continue
                }
                measured[key] = try TraceMeasurement.add(measured[key] ?? 0, value, field: field)
            }
            if let text = charge?["cost"]?.stringValue, text.wholeMatch(of: /[0-9]+(?:\.[0-9]+)?/) != nil,
               let cost = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")), !cost.isNaN {
                costs += 1
                guard let prior = credits else { return }
                let sum = prior + cost
                credits = !sum.isNaN && sum - prior == cost && sum - cost == prior ? sum : nil
            }
        }
    }

    private var sums: [Kind: Sums] = [:]
    private(set) var latest = Date.distantPast
    private(set) var calls: Int64 = 0

    mutating func add(_ fields: [String: JSONValue], at: Date) throws {
        let provider = fields["provider"]?.nonemptyString
        let additive = fields["additiveInputCounters"]?.boolValue ?? provider.map { LLMUsageAccounting.additiveInputCounters(for: $0) }
        let charge = provider == "openrouter" ? fields["openRouterCredits"]?.objectValue : nil
        let kind = Kind(provider: provider ?? "unknown", model: fields["model"]?.nonemptyString ?? "unknown",
                        additive: additive, ownKey: charge?["is_byok"]?.boolValue)
        latest = max(latest, at)
        calls += 1
        try sums[kind, default: Sums()].add(fields, charge: charge)
    }

    func counts(_ group: String? = nil, dated: Bool = false) -> UsageCounts {
        func order(_ value: Bool?) -> Int { value.map { $0 ? 1 : 0 } ?? -1 }
        let units: [UsageCounts.Unit] = sums.map { kind, sum in
            UsageCounts.Unit(provider: kind.provider, model: kind.model, inputIncludesCache: kind.additive.map { !$0 },
                ownKey: kind.ownKey, calls: sum.calls, measured: sum.measured, missingFields: sum.missing,
                openRouterCredits: sum.costs == 0 ? nil : sum.credits.map { NSDecimalNumber(decimal: $0).stringValue },
                costsReported: kind.provider == "openrouter" ? sum.costs : nil)
        }.sorted { left, right in
            if left.provider != right.provider { return left.provider < right.provider }
            if left.model != right.model { return left.model < right.model }
            if left.inputIncludesCache != right.inputIncludesCache { return order(left.inputIncludesCache) < order(right.inputIncludesCache) }
            return order(left.ownKey) < order(right.ownKey)
        }
        return UsageCounts(group: group, lastCallAt: dated ? NativeTimestampFormat.fractionalZulu(latest) : nil, calls: calls, units: units)
    }
}

public struct UsageAnswer: DoorAnswer {
    public let totals: UsageCounts
    public let by: String
    public let groups: [UsageCounts]
    public let groupsOmitted: Int
    public let since: String
    public let until: String
    public let firstRetainedDetailAt: String?
    public let unreadableDetails: Int
    public let limitReached: Bool
    public let coverage: String
    public let measurement: String
}
