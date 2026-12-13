import Foundation
// Blueprint: | `ProviderPathEvidence.swift` | Provider observation outcome and typed evidence |

public enum ProviderPathEvidenceOutcome: String, Codable, Sendable, Equatable {
    case succeeded
    case failed
    case recovered
    case cancelled
    case started
    case expired

    var healthyEstimate: Double? {
        switch self {
        case .succeeded, .recovered: 1
        case .failed: 0
        case .cancelled, .started, .expired: nil
        }
    }
}

public struct ProviderPathEvidence: Sendable, Equatable {
    public let evidenceID: String
    public let observedAt: Date
    public let outcome: ProviderPathEvidenceOutcome
    public let sourceReliability: Double

    public init(
        evidenceID: String,
        observedAt: Date,
        outcome: ProviderPathEvidenceOutcome,
        sourceReliability: Double = 1
    ) {
        self.init(
            canonicalEvidenceID: BodyEvidenceReference.digest(evidenceID),
            observedAt: observedAt,
            outcome: outcome,
            sourceReliability: sourceReliability
        )
    }

    private init(
        canonicalEvidenceID: String,
        observedAt: Date,
        outcome: ProviderPathEvidenceOutcome,
        sourceReliability: Double
    ) {
        self.evidenceID = canonicalEvidenceID
        self.observedAt = observedAt
        self.outcome = outcome
        self.sourceReliability = sourceReliability.finiteClamped01()
    }
}
