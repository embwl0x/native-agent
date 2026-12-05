import Foundation
// Blueprint: | `MemoryLifecycle.swift` | Canonical lifecycle and recall exclusion rules |

public enum MemoryLifecycle {
    public static let confirmed = "confirmed"
    public static let temporary = "temporary"
    public static let inferred = "inferred"
    public static let stale = "stale"
    public static let corrected = "corrected"
    public static let contradicted = "contradicted"
    public static let deleted = "deleted"
    /// A standing lesson approved into GROWTH: kept as history (and in the miss ledger), no longer recalled — the prefix carries it now.
    public static let graduated = "graduated"

    public static let recallExcluded: Set<String> = [corrected, contradicted, deleted, graduated]
    public static let recallExcludedSQL = "(" + recallExcluded.sorted().map { "'\($0)'" }.joined(separator: ", ") + ")"

    public static func normalized(_ value: String?) -> String {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return trimmed.isEmpty ? confirmed : trimmed
    }

    public static func isRecallEligible(_ value: String?) -> Bool {
        !recallExcluded.contains(normalized(value))
    }

    public static func rankingFactor(_ value: String?) -> Double {
        switch normalized(value) {
        case temporary, inferred:
            return 0.85
        case stale:
            return 0.5
        case corrected, contradicted, deleted, graduated:
            return 0.0
        default:
            return 1.0
        }
    }
}
