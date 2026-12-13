import Foundation
// Blueprint: | `ClockRestoreFence.swift` | Restore preserves timed consumption and its owed instants and keeps source bindings out of occurrence comparisons |

public enum ClockRestoreFence {
    package static func prepare(current: [String: OneClock.Time], original: [String: OneClock.Time]) throws -> Data? {
        let zone = TimeZone.current
        var merged = original
        for time in current.values where time.isPending || time.delivered != nil {
            guard var kept = merged[time.id] else {
                guard let delivered = time.delivered else { continue }
                var ended = time
                ended.next = delivered
                ended.ended = true
                merged[time.id] = ended
                continue
            }
            guard kept.sharesDeliveryHistory(with: time) else { continue }
            if let delivered = time.delivered,
               kept.delivered.map({ $0 < delivered }) ?? true {
                kept.delivered = delivered
            }
            let owed = Set((kept.owed ?? []) + (time.owed ?? [])).sorted()
            kept.owed = owed.isEmpty ? nil : owed
            if !kept.isSourceDriven {
                if kept.isPending {
                    try kept.mergePendingOccurrence(from: time, in: zone)
                } else if let delivered = kept.delivered {
                    kept.next = delivered
                }
            }
            merged[time.id] = kept
        }
        guard merged != original else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(merged.values.sorted { $0.id < $1.id })
    }
}
