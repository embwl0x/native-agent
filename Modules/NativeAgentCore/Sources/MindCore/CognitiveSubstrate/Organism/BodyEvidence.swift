import CryptoKit
import Foundation
import NativeAgentCore
import PersistenceCore

// Blueprint: | `BodyEvidence.swift` | Body evidence classes, secret-free identities and bounded freshness/uncertainty metrics |

public struct OrganismHandPain: Sendable, Equatable {
    public let act: String
    public let cause: String
    public init(act: String, cause: String) {
        func safe(_ text: String, limit: Int) -> String {
            if JSONValueBounding.containsSecretLikeValue(text) { return "[redacted]" }
            let quoted = text.replacingOccurrences(of: "<", with: "[").replacingOccurrences(of: ">", with: "]")
            return String(quoted.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").prefix(limit))
        }
        self.act = safe(act, limit: 80)
        self.cause = safe(cause, limit: 240)
    }
}

public struct OrganismLifeReading: Sendable {
    public let affect: CognitiveAffectState
    public let novelty: Double
    public let careTension: Double
    public let careValence: Double
    public let handPain: [OrganismHandPain]
}

public enum BodyEvidenceClass: String, Codable, Sendable, Equatable, CaseIterable {
    case signedPeerContact
    case apnsAcceptance
    case deliveryAttempt
    case notificationTransportFailure
    case deviceProcessReceipt
    case deviceProcessFailure
    case displayReceipt
    case explicitUserReaction
    case localStorePresence
    case localStoreRead
    case maintenanceReceipt
    case dreamCompletion
    case toolConfiguration
    case liveToolCapability
    case approvalStore
    case processThermalState
    case lowPowerMode
}

public struct BodyEvidenceReference: Sendable, Equatable, Identifiable {
    public let id: String
    public let evidenceClass: BodyEvidenceClass
    public let observedAt: Date
    public let receivedAt: Date
    public let reliability: Double

    public init(
        id: String,
        evidenceClass: BodyEvidenceClass,
        observedAt: Date,
        receivedAt: Date,
        reliability: Double = 1
    ) {
        self.id = Self.digest(id)
        self.evidenceClass = evidenceClass
        self.observedAt = observedAt
        self.receivedAt = receivedAt
        self.reliability = reliability.finiteClamped01(fallback: 0)
    }

    static func digest(_ value: String) -> String {
        let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let bounded = clean.isEmpty ? "anonymous" : String(clean.prefix(512))
        return SHA256.hash(data: Data(bounded.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }
}

public struct BodyBeliefMetrics: Sendable, Equatable {
    public let generatedAt: Date
    public let estimate: Double
    public let uncertainty: Double
    public let freshness: Double
    public let evidence: [BodyEvidenceReference]
    public let observedAt: Date?
    public let receivedAt: Date?
    public let nextMeaningfulExpiry: Date?

    public init(
        generatedAt: Date,
        estimate: Double,
        uncertainty: Double,
        freshness: Double,
        evidence: [BodyEvidenceReference] = [],
        observedAt: Date? = nil,
        receivedAt: Date? = nil,
        nextMeaningfulExpiry: Date? = nil
    ) {
        self.generatedAt = generatedAt
        self.estimate = estimate.finiteClamped01(fallback: 0.5)
        self.uncertainty = uncertainty.finiteClamped01(fallback: 1)
        let bounded = Self.boundedEvidence(evidence, generatedAt: generatedAt)
        self.freshness = evidence.isEmpty || !bounded.isEmpty
            ? freshness.finiteClamped01(fallback: 0)
            : 0
        self.evidence = bounded
        self.observedAt = bounded.map(\.observedAt).max() ?? observedAt
        self.receivedAt = bounded.map(\.receivedAt).max() ?? receivedAt
        self.nextMeaningfulExpiry = nextMeaningfulExpiry
    }

    static func boundedEvidence(
        _ evidence: [BodyEvidenceReference],
        generatedAt: Date,
        maximum: Int = 8
    ) -> [BodyEvidenceReference] {
        var seen = Set<String>()
        return evidence
            .filter { $0.receivedAt.timeIntervalSince(generatedAt) <= 5 }
            .sorted {
                if $0.receivedAt != $1.receivedAt { return $0.receivedAt > $1.receivedAt }
                return $0.id < $1.id
            }
            .filter { seen.insert($0.id).inserted }
            .prefix(max(0, maximum))
            .map { $0 }
    }

    static func freshness(
        receivedAt: Date?,
        now: Date,
        halfLife: TimeInterval,
        staleAfter: TimeInterval
    ) -> Double {
        guard let receivedAt,
              receivedAt.timeIntervalSince(now) <= 5 else { return 0 }
        let age = max(0, now.timeIntervalSince(receivedAt))
        guard age <= max(1, staleAfter) else { return 0 }
        return exp(-log(2) * age / max(1, halfLife))
    }
}
