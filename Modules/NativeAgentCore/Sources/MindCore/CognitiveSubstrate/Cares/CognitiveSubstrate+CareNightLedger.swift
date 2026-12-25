import Foundation
import PersistenceCore
// Blueprint: | `CognitiveSubstrate+CareNightLedger.swift` | `CareNightSettlement`: which dream's judgments the cares already hold, saved with those cares in one write and kept until that dream's journal is done |

struct CareNightSettlement: Codable, Sendable, Equatable {
    var at: Date
    var changed: [UUID]
    var ready: [UUID]
}

extension CognitiveSubstrate {
    static let nightCaresKind = "night_cares"

    func settledCareNights() async throws -> [String: CareNightSettlement] {
        if let careNights { return careNights }
        guard let store else { throw CognitivePersistenceError.storeUnavailable }
        let epoch = mindEpoch
        let saved = try await store.loadArtifact(kind: Self.nightCaresKind)
        try requireMindEpoch(epoch)
        if let careNights { return careNights }
        var nights: [String: CareNightSettlement] = [:]
        if let saved {
            guard let read = Self.careDecoded([String: CareNightSettlement].self, saved) else {
                throw CognitiveCareNotSaved(detail: "the record of settled care nights is unreadable")
            }
            nights = read
        }
        careNights = nights
        return nights
    }

    func careNightsArtifact(_ nights: [String: CareNightSettlement]) throws -> CognitiveArtifactWrite {
        CognitiveArtifactWrite(kind: Self.nightCaresKind, id: stableArtifactID(Self.nightCaresKind), status: "current", score: 0,
                               payload: try Self.careJSON(nights))
    }
}
