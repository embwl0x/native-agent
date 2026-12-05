import Foundation
// Blueprint: | `ToolCapabilityReading.swift` | Tool capability evidence and category |

public enum ToolCapabilityCategory: String, Codable, Sendable, Equatable {
    case available
    case configured
    case unavailable
    case unknown
}

public struct ToolCapabilityReading: Codable, Sendable, Equatable {
    public let category: ToolCapabilityCategory
    public let metrics: BodyBeliefMetrics
    public let sourceUnavailable: String?
    public let configured: Bool
    public let liveCapabilityObserved: Bool

    public var compatibilityAvailable: Bool? {
        sourceUnavailable != nil || category == .unknown ? nil : category != .unavailable
    }

    public init(
        generatedAt: Date,
        configured: Bool,
        liveCapabilityObserved: Bool,
        evidence: [BodyEvidenceReference],
        sourceUnavailable: String? = nil
    ) {
        self.sourceUnavailable = sourceUnavailable
        self.configured = configured
        self.liveCapabilityObserved = liveCapabilityObserved
        let liveReceivedAt = evidence
            .filter { $0.evidenceClass == .liveToolCapability }
            .map(\.receivedAt)
            .max()
        let liveFreshness = BodyBeliefMetrics.freshness(
            receivedAt: liveReceivedAt,
            now: generatedAt,
            halfLife: 3 * 60 * 60,
            staleAfter: 6 * 60 * 60
        )
        self.metrics = BodyBeliefMetrics(
            generatedAt: generatedAt,
            estimate: sourceUnavailable == nil ? (liveCapabilityObserved ? 1 : (configured ? 0.6 : 0)) : 0.5,
            uncertainty: sourceUnavailable == nil ? (liveCapabilityObserved ? 0 : (configured ? 0.5 : 0)) : 1,
            freshness: sourceUnavailable == nil ? (liveCapabilityObserved ? liveFreshness : (evidence.isEmpty ? 0 : 1)) : 0,
            evidence: evidence,
            nextMeaningfulExpiry: liveCapabilityObserved
                ? liveReceivedAt?.addingTimeInterval(6 * 60 * 60)
                : nil
        )
        self.category = sourceUnavailable == nil ? Self.derive(
            configured: configured,
            liveCapabilityObserved: liveCapabilityObserved,
            metrics: metrics
        ) : .unknown
    }

    private enum CodingKeys: String, CodingKey {
        case category, metrics, configured, liveCapabilityObserved, sourceUnavailable
    }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let metrics = try container.decode(BodyBeliefMetrics.self, forKey: .metrics)
        let classes = Set(metrics.evidence.map(\.evidenceClass))
        let sourceUnavailable = try container.decodeIfPresent(String.self, forKey: .sourceUnavailable)
        self.sourceUnavailable = sourceUnavailable
        let live = try container.decode(Bool.self, forKey: .liveCapabilityObserved)
            && classes.contains(.liveToolCapability)
        let configured = try container.decode(Bool.self, forKey: .configured)
            && (classes.contains(.toolConfiguration) || live)
        self.metrics = metrics
        self.configured = configured
        self.liveCapabilityObserved = live
        self.category = sourceUnavailable == nil ? Self.derive(configured: configured, liveCapabilityObserved: live, metrics: metrics) : .unknown
    }

    private static func derive(
        configured: Bool,
        liveCapabilityObserved: Bool,
        metrics: BodyBeliefMetrics
    ) -> ToolCapabilityCategory {
        if liveCapabilityObserved { return .available }
        if configured { return .configured }
        return metrics.uncertainty >= 0.75 ? .unknown : .unavailable
    }
}
