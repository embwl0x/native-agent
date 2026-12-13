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

public struct NotificationDeliveryBelief: Sendable, Equatable {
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
        pathHealthy(at: metrics.generatedAt)
    }

    func pathHealthy(at now: Date) -> Bool? {
        guard hasFreshEvidence(at: now) else { return nil }
        if transportFailed { return false }
        return hasReceipt ? true : nil
    }

    func requiresReceipt(at now: Date) -> Bool {
        switch category {
        case .unconfigured:
            return hasReceipt && !transportFailed && pathHealthy(at: now) != true
        case .configured:
            return false
        case .deviceReceived, .displayed, .userSeen:
            return pathHealthy(at: now) != true
        case .transportAccepted, .failed, .unknown:
            return sourceUnavailable != nil || hasFreshEvidence(at: now)
        }
    }

    private var hasReceipt: Bool { deviceReceived || displayed || userSeen }

    private func hasFreshEvidence(at now: Date) -> Bool {
        guard sourceUnavailable == nil, metrics.freshness > 0,
              let receivedAt = metrics.receivedAt, let expiry = metrics.nextMeaningfulExpiry else { return false }
        return receivedAt.timeIntervalSince(now) <= 5 && now <= expiry
    }

    init(deliverySignal signal: SomaticSignal, received: Bool) {
        self.init(
            generatedAt: signal.occurredAt, transportConfigured: true, deviceReceived: received, transportFailed: !received,
            evidence: [BodyEvidenceReference(
                id: signal.id.uuidString, evidenceClass: received ? .deviceProcessReceipt : .deviceProcessFailure,
                observedAt: signal.occurredAt, receivedAt: signal.occurredAt
            )]
        )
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
