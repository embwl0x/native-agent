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
        // A cancelled request says nothing about path health. An unresolved start and its later expiry are likewise unknown, not failures.
        case .cancelled, .started, .expired: nil
        }
    }
}

/// Payload-free evidence about a provider path. The initializer hashes the supplied reference into `evidenceID`; provider output, prompts, account ids, and
/// credentials therefore cannot survive in the typed evidence value.
public struct ProviderPathEvidence: Codable, Sendable, Equatable {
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

    private enum CodingKeys: String, CodingKey {
        case evidenceID, observedAt, outcome, sourceReliability
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawID = try container.decode(String.self, forKey: .evidenceID)
        guard Self.isCanonicalDigest(rawID) else {
            throw DecodingError.dataCorruptedError(forKey: .evidenceID, in: container,
                debugDescription: "Provider evidence requires its canonical SHA-256 identity")
        }
        let observedAt = try container.decode(Date.self, forKey: .observedAt)
        let outcome = try container.decode(ProviderPathEvidenceOutcome.self, forKey: .outcome)
        let reliability = try container.decode(Double.self, forKey: .sourceReliability)
        self.init(
            canonicalEvidenceID: rawID,
            observedAt: observedAt,
            outcome: outcome,
            sourceReliability: reliability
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

    static func isCanonicalDigest(_ value: String) -> Bool {
        value.count == 64 && value.unicodeScalars.allSatisfy {
            (48...57).contains($0.value) || (97...102).contains($0.value)
        }
    }
}
