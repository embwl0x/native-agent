import Foundation
// Blueprint: | `NotificationDeliveryBelief.swift` | Notification delivery evidence and category |

public enum NotificationDeliveryCategory: String, Codable, Sendable, Equatable {
    case unconfigured
    case configured
    case transportAccepted
    case deviceReceived
    case displayed
    case userSeen
    case failed
    case unknown
}

public struct NotificationDeliveryBelief: Codable, Sendable, Equatable {
    public let category: NotificationDeliveryCategory
    public let metrics: BodyBeliefMetrics
    public let sourceUnavailable: String?
    public let transportConfigured: Bool
    public let transportAccepted: Bool
    public let deviceReceived: Bool
    public let displayed: Bool
    public let userSeen: Bool
    public let transportFailed: Bool

    public var compatibilityPathHealthy: Bool? {
        if sourceUnavailable != nil { return nil }
        if transportFailed { return false }
        if deviceReceived && metrics.freshness > 0 { return true }
        return nil
    }

    public init(
        generatedAt: Date,
        transportConfigured: Bool,
        transportAccepted: Bool = false,
        deviceReceived: Bool = false,
        displayed: Bool = false,
        userSeen: Bool = false,
        transportFailed: Bool = false,
        evidence: [BodyEvidenceReference] = [],
        staleAfter: TimeInterval = 36 * 60 * 60,
        sourceUnavailable: String? = nil
    ) {
        self.sourceUnavailable = sourceUnavailable
        let bounded = BodyBeliefMetrics.boundedEvidence(evidence, generatedAt: generatedAt)
        let classes = Set(bounded.map(\.evidenceClass))
        let supportedAccepted = transportAccepted && classes.contains(.apnsAcceptance)
        let supportedReceived = deviceReceived && classes.contains(.deviceProcessReceipt)
        let supportedDisplayed = displayed && classes.contains(.displayReceipt)
        let supportedSeen = userSeen && classes.contains(.explicitUserReaction)
        let supportedFailure = transportFailed && (
            classes.contains(.notificationTransportFailure)
                || classes.contains(.deviceProcessFailure)
        )
        self.transportConfigured = transportConfigured
        self.transportAccepted = supportedAccepted
        self.deviceReceived = supportedReceived
        self.displayed = supportedDisplayed
        self.userSeen = supportedSeen
        self.transportFailed = supportedFailure
        let receivedAt = bounded.first {
            if supportedFailure {
                return $0.evidenceClass == .notificationTransportFailure
                    || $0.evidenceClass == .deviceProcessFailure
            }
            if supportedSeen { return $0.evidenceClass == .explicitUserReaction }
            if supportedDisplayed { return $0.evidenceClass == .displayReceipt }
            if supportedReceived { return $0.evidenceClass == .deviceProcessReceipt }
            if supportedAccepted { return $0.evidenceClass == .apnsAcceptance }
            return $0.evidenceClass == .deliveryAttempt
        }?.receivedAt
        let freshness = BodyBeliefMetrics.freshness(
            receivedAt: receivedAt,
            now: generatedAt,
            halfLife: max(1, staleAfter / 2),
            staleAfter: staleAfter
        )
        let estimate: Double
        let uncertainty: Double
        if sourceUnavailable != nil {
            estimate = 0.5
            uncertainty = 1
        } else if supportedFailure {
            estimate = 0
            uncertainty = 0
        } else if supportedSeen || supportedDisplayed || supportedReceived {
            estimate = 1
            uncertainty = 0
        } else if supportedAccepted {
            estimate = 0.5
            uncertainty = 1
        } else if transportConfigured {
            estimate = 0.5
            uncertainty = 1
        } else {
            estimate = 0
            uncertainty = 0
        }
        self.metrics = BodyBeliefMetrics(
            generatedAt: generatedAt,
            estimate: estimate,
            uncertainty: uncertainty,
            freshness: sourceUnavailable == nil ? freshness : 0,
            evidence: bounded,
            nextMeaningfulExpiry: receivedAt?.addingTimeInterval(staleAfter)
        )
        self.category = sourceUnavailable == nil ? Self.derive(
            transportConfigured: transportConfigured,
            transportAccepted: supportedAccepted,
            deviceReceived: supportedReceived,
            displayed: supportedDisplayed,
            userSeen: supportedSeen,
            transportFailed: supportedFailure,
            metrics: metrics
        ) : .unknown
    }

    private enum CodingKeys: String, CodingKey {
        case category, metrics, transportConfigured, transportAccepted
        case deviceReceived, displayed, userSeen, transportFailed, sourceUnavailable
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let metrics = try container.decode(BodyBeliefMetrics.self, forKey: .metrics)
        let sourceUnavailable = try container.decodeIfPresent(String.self, forKey: .sourceUnavailable)
        self.sourceUnavailable = sourceUnavailable
        let configured = try container.decode(Bool.self, forKey: .transportConfigured)
        let classes = Set(metrics.evidence.map(\.evidenceClass))
        let accepted = try container.decode(Bool.self, forKey: .transportAccepted)
            && classes.contains(.apnsAcceptance)
        let received = try container.decode(Bool.self, forKey: .deviceReceived)
            && classes.contains(.deviceProcessReceipt)
        let displayed = try container.decode(Bool.self, forKey: .displayed)
            && classes.contains(.displayReceipt)
        let seen = try container.decode(Bool.self, forKey: .userSeen)
            && classes.contains(.explicitUserReaction)
        let failed = try container.decode(Bool.self, forKey: .transportFailed)
            && (classes.contains(.notificationTransportFailure) || classes.contains(.deviceProcessFailure))
        self.metrics = metrics
        self.transportConfigured = configured
        self.transportAccepted = accepted
        self.deviceReceived = received
        self.displayed = displayed
        self.userSeen = seen
        self.transportFailed = failed
        self.category = sourceUnavailable == nil ? Self.derive(
            transportConfigured: configured,
            transportAccepted: accepted,
            deviceReceived: received,
            displayed: displayed,
            userSeen: seen,
            transportFailed: failed,
            metrics: metrics
        ) : .unknown
    }

    private static func derive(
        transportConfigured: Bool,
        transportAccepted: Bool,
        deviceReceived: Bool,
        displayed: Bool,
        userSeen: Bool,
        transportFailed: Bool,
        metrics: BodyBeliefMetrics
    ) -> NotificationDeliveryCategory {
        guard transportConfigured else { return .unconfigured }
        if transportFailed { return .failed }
        if userSeen { return .userSeen }
        if displayed { return .displayed }
        if deviceReceived { return .deviceReceived }
        if transportAccepted { return .transportAccepted }
        return metrics.evidence.isEmpty ? .configured : .unknown
    }
}
