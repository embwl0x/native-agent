import Foundation
// Blueprint: | `OrganismPredictionRetention.swift` | Prediction receipt retention and restore bounds |

enum OrganismPredictionRetention {
    static func bounded(
        _ rows: [OrganismPrediction],
        maximum: Int
    ) -> [OrganismPrediction] {
        guard maximum > 0 else { return [] }
        let peerWaits = rows.filter { $0.horizon?.peerJobID != nil }
        let predictions = rows.filter { $0.horizon?.peerJobID == nil }
        // Pending horizons rank after operational expectations so calendar rows cannot evict live work.
        let allPending = predictions.filter { $0.status == .pending }
        let pending = allPending.filter { $0.horizon == nil }.sorted(by: recentFirst)
            + allPending.filter { $0.horizon != nil }.sorted(by: recentFirst)
        if pending.count >= maximum { return Array(pending.prefix(maximum)) + peerWaits }

        var result = pending
        var buckets = Dictionary(grouping: predictions.filter { $0.status != .pending }, by: \.kind)
            .mapValues { Array($0.sorted(by: recentFirst).reversed()) }
        let kinds = OrganismPredictionKind.allCases
        while result.count < maximum {
            var appended = false
            for kind in kinds where result.count < maximum {
                guard let prediction = buckets[kind]?.popLast() else { continue }
                result.append(prediction)
                appended = true
            }
            if !appended { break }
        }
        return result + peerWaits
    }

    private static func recentFirst(_ lhs: OrganismPrediction, _ rhs: OrganismPrediction) -> Bool {
        if lhs.lastUpdatedAt != rhs.lastUpdatedAt { return lhs.lastUpdatedAt > rhs.lastUpdatedAt }
        if lhs.uncertainty != rhs.uncertainty { return lhs.uncertainty > rhs.uncertainty }
        return lhs.id < rhs.id
    }
}
