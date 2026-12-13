import Foundation
import PersistenceCore
// Blueprint: | `NativeAgentNotificationPostResult.swift` | `NativeAgentNotificationPostResult`: confirmed native delivery fields |

struct MacNotificationSettlementFailure: Error, LocalizedError {
    let result: NativeAgentNotificationPostResult
    var errorDescription: String? { result.error }
}

public struct NativeAgentNotificationPostResult: Sendable {
    enum Posting: Sendable {
        case delivery(NotificationDeliveryOutcome)
        case accepted
        case unauthorized(String)
        case cancelled(String)
        case addFailed(String)
        case receiptUnavailable(String)
    }

    private let posting: Posting

    public var notificationOutcome: NotificationDeliveryOutcome {
        switch posting {
        case .delivery(let outcome): outcome
        case .accepted: .delivered
        case .unauthorized(let reason), .cancelled(let reason), .addFailed(let reason): .notDelivered(reason: reason)
        case .receiptUnavailable(let reason): .unknown(sent: true, reason: reason)
        }
    }

    var settlementFailed: Bool {
        if case .receiptUnavailable = posting { return true }
        return false
    }

    func receiptUnavailable(_ cause: any Error) -> Self {
        Self(identifier: identifier, posting: .receiptUnavailable(
            "macOS accepted the banner, but its durable receipt failed: " + cause.localizedDescription
                + ". Repair the experience store before reconciling this notification; do not post it again."),
            visibleAlertsEnabled: visibleAlertsEnabled, authorizationStatus: authorizationStatus,
            alertSetting: alertSetting, soundSetting: soundSetting, badgeSetting: badgeSetting)
    }

    static func from(_ outcome: NotificationDeliveryOutcome, id: String) -> Self {
        Self(identifier: id, posting: .delivery(outcome), visibleAlertsEnabled: false, authorizationStatus: "not_read",
             alertSetting: "not_read", soundSetting: "not_read", badgeSetting: "not_read")
    }

    private var presentation: (status: String, delivery: String) {
        switch posting {
        case .accepted:
            ("completed", visibleAlertsEnabled ? "posted_to_macos_notification_center" : "posted_to_macos_notification_center_alerts_disabled")
        case .unauthorized: ("blocked", "macos_notifications_not_authorized")
        case .cancelled: ("cancelled", "task_cancelled")
        case .addFailed: ("failed", "macos_notification_add_failed")
        case .receiptUnavailable: ("settlement_failed", "macos_notification_receipt_unavailable")
        case .delivery(.delivered): ("completed", "posted_to_macos_notification_center")
        case .delivery(.suppressed): ("suppressed", "notification_channel_disabled")
        case .delivery(.deferred): ("held", AttentionOutcome.Delivery.deferred.rawValue)
        case .delivery(.notDelivered): ("failed", "not_posted")
        case .delivery(.unknown): ("unknown", "macos_notification_unconfirmed")
        }
    }
    public let identifier: String
    public var status: String { presentation.status }
    public var delivery: String { presentation.delivery }
    public var posted: Bool { settlementFailed || notificationOutcome == .delivered }
    public let visibleAlertsEnabled: Bool
    public let authorizationStatus: String
    public let alertSetting: String
    public let soundSetting: String
    public let badgeSetting: String
    public var error: String? {
        switch notificationOutcome {
        case .notDelivered(let reason), .unknown(_, let reason): reason
        case .delivered, .suppressed, .deferred: nil
        }
    }
    public var deferredUntil: Date? {
        if case .deferred(let until) = notificationOutcome { return until }
        return nil
    }

    init(
        identifier: String,
        posting: Posting,
        visibleAlertsEnabled: Bool,
        authorizationStatus: String,
        alertSetting: String,
        soundSetting: String,
        badgeSetting: String
    ) {
        self.identifier = identifier
        self.posting = posting
        self.visibleAlertsEnabled = visibleAlertsEnabled
        self.authorizationStatus = authorizationStatus
        self.alertSetting = alertSetting
        self.soundSetting = soundSetting
        self.badgeSetting = badgeSetting
    }

    public func deliveryFields() -> [String: JSONValue] {
        var obj: [String: JSONValue] = [
            "status": .string(status),
            "delivery": .string(delivery),
            "posted": .bool(posted),
            "visibleAlertsEnabled": .bool(visibleAlertsEnabled),
            "authorizationStatus": .string(authorizationStatus),
            "alertSetting": .string(alertSetting),
            "soundSetting": .string(soundSetting),
            "badgeSetting": .string(badgeSetting),
            "notificationId": .string(identifier),
        ]
        if let error {
            obj["error"] = .string(error)
        }
        if let held = notificationOutcome.deferredFields { obj.merge(held) { _, new in new } }
        return obj
    }
}
