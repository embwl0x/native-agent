import Foundation
// Blueprint: | `ClockRestoreFence.swift` | Restore subtracts accepted instants and canceled declarations from combined debt and keeps source bindings out of occurrence comparisons |

public enum ClockRestoreFence {
    package static func prepare(current: [String: OneClock.Time], original: [String: OneClock.Time],
                                desk: [String: String]) throws -> Data? {
        let zone = TimeZone.current
        var merged = original
        for time in current.values {
            var target = original[time.id]
            if let stamp = desk[time.id], target?.declarationStamp != stamp,
               (time.declarationStamp == stamp && time.settlement != nil || time.retired?.contains(where: { $0.stamp == stamp }) == true) {
                var declaration = OneClock.Time(id: time.id, next: time.next, declarationStamp: stamp)
                declaration.ended = true
                if let target { declaration.keepSettlements(from: target) }
                target = declaration
            }
            guard var kept = target else { continue }
            kept.keepSettlements(from: time)
            guard kept.sharesDeliveryHistory(with: time) else {
                merged[time.id] = kept
                continue
            }
            if let delivered = time.delivered,
               kept.delivered.map({ $0 < delivered }) ?? true {
                kept.delivered = delivered
            }
            kept.mergeAnswers(time.acceptances, cancelled: time.cancelled, owed: time.owed)
            if !kept.isSourceDriven, kept.cancelled != true {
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
