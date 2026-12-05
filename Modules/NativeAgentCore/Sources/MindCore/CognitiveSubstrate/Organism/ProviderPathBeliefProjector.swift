import Foundation
// Blueprint: | `ProviderPathBeliefProjector.swift` | Weighted inference over recent provider path evidence |

public enum ProviderPathBeliefProjector {
    /// A few seconds of clock skew may occur across local evidence producers; anything farther ahead is not evidence about the present and must not manufacture
    /// maximal freshness or confidence.
    public static let maximumFutureClockSkew: TimeInterval = 5

    public static func project(
        evidence: [ProviderPathEvidence],
        now: Date,
        halfLife: TimeInterval = 2 * 60 * 60,
        staleAfter: TimeInterval = 6 * 60 * 60,
        maximumEvidence: Int = 32
    ) -> ProviderPathEstimate {
        let boundedHalfLife = halfLife.isFinite ? max(1, halfLife) : 2 * 60 * 60
        let boundedStaleAfter = staleAfter.isFinite
            ? max(boundedHalfLife, staleAfter)
            : 6 * 60 * 60
        let ordered = evidence
            .filter { item in
                item.observedAt.timeIntervalSince(now) <= maximumFutureClockSkew
            }
            .sorted {
                if $0.observedAt != $1.observedAt { return $0.observedAt > $1.observedAt }
                return $0.evidenceID < $1.evidenceID
            }
        var seenEvidenceIDs = Set<String>()
        var bounded: [ProviderPathEvidence] = []
        bounded.reserveCapacity(min(max(0, maximumEvidence), ordered.count))
        for item in ordered where bounded.count < max(0, maximumEvidence) {
            guard seenEvidenceIDs.insert(item.evidenceID).inserted else { continue }
            bounded.append(item)
        }

        guard let newest = bounded.first?.observedAt else {
            return ProviderPathEstimate(
                generatedAt: now,
                estimate: 0.5,
                freshness: 0,
                uncertainty: 1,
                evidenceCount: 0,
                newestEvidenceAt: nil
            )
        }

        var weightedEstimate = 0.0
        var totalWeight = 0.0
        for observation in bounded {
            guard let healthyEstimate = observation.outcome.healthyEstimate else { continue }
            let age = max(0, now.timeIntervalSince(observation.observedAt))
            guard age <= boundedStaleAfter else { continue }
            let recency = exp(-log(2) * age / boundedHalfLife)
            let weight = recency * observation.sourceReliability
            weightedEstimate += healthyEstimate * weight
            totalWeight += weight
        }

        let newestAge = max(0, now.timeIntervalSince(newest))
        let freshness = newestAge <= boundedStaleAfter
            ? exp(-log(2) * newestAge / boundedHalfLife)
            : 0
        guard totalWeight > 0, freshness > 0 else {
            return ProviderPathEstimate(
                generatedAt: now,
                estimate: 0.5,
                freshness: freshness,
                uncertainty: 1,
                evidenceCount: bounded.count,
                newestEvidenceAt: newest
            )
        }

        // A weak Beta(1,1) prior keeps one lifecycle observation from masquerading as certainty about the future provider path. Exact success/failure remains
        // owned by provider lifecycle truth.
        let estimate = ((weightedEstimate + 1) / (totalWeight + 2)).clamped01()
        let lowSupport = 1 / sqrt(totalWeight + 1)
        let disagreement = 4 * estimate * (1 - estimate)
        let uncertainty = max(lowSupport, disagreement).clamped01()
        return ProviderPathEstimate(
            generatedAt: now,
            estimate: estimate,
            freshness: freshness,
            uncertainty: uncertainty,
            evidenceCount: bounded.count,
            newestEvidenceAt: newest
        )
    }
}
