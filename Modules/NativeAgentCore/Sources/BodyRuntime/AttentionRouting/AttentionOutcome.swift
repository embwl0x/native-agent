import Foundation
import PersistenceCore
import NativeAgentCore
// Blueprint: | `AttentionOutcome.swift` | Carry the observed transport result of attention delivery |

public struct AttentionOutcome: Sendable {
    public let matterID: String
    public let receipt: MobileNotificationDeliveryReceipt?
    let macPost: NativeAgentNotificationPostResult?
    public let destinationOutcomes: [String: NotificationDeliveryOutcome]
    public var suppressed: Bool {
        !destinationOutcomes.isEmpty && destinationOutcomes.values.allSatisfy {
            if case .suppressed = $0 { return true }; return false
        }
    }
    init(
        matterID: String,
        receipt: MobileNotificationDeliveryReceipt?,
        destinationOutcomes: [String: NotificationDeliveryOutcome] = [:],
        macPost: NativeAgentNotificationPostResult? = nil
    ) {
        self.matterID = matterID
        self.receipt = receipt
        self.macPost = macPost
        self.destinationOutcomes = destinationOutcomes
    }

    public enum Delivery: String, Sendable, Equatable {
        case noChannel = "no_channel"
        case deferred
        /// Transport handoff remains unconfirmed at the device.
        case queued
        case accepted
        case failed

    }

    public var destinationProjections: [String: Delivery] {
        destinationOutcomes.mapValues { outcome in
            switch outcome {
            case .delivered: .accepted
            case .suppressed: .noChannel
            case .deferred: .deferred
            case .notDelivered: .failed
            case .unknown: .queued
            }
        }
    }

    /// All unsuppressed destinations must accept; one accepted door cannot settle the others.
    public var deliveryProjection: Delivery {
        let projections = destinationProjections.values
        if projections.contains(.failed) { return .failed }
        if projections.contains(.queued) { return .queued }
        if projections.contains(.deferred) { return .deferred }
        if projections.contains(.accepted) { return .accepted }
        return .noChannel
    }

    public var destinationFields: [String: JSONValue] {
        destinationProjections.mapValues { JSONValue.string($0.rawValue) }
    }

    /// The same recorded hold is projected by Mac, phone, scheduled notices and Desk readouts.
    public var deferredFields: [String: JSONValue]? {
        guard var fields = destinationOutcomes.values.compactMap(\.deferredFields).first else { return nil }
        // A held sibling supplies its instructions, never the verdict or effects of an unconfirmed or refused door.
        if deliveryProjection != .deferred {
            fields = fields.filter { ["deferredUntil", "message", "recorded"].contains($0.key) }
        }
        fields["notificationId"] = .string(matterID)
        return fields
    }

    public func phoneDeliveryFields() throws -> [String: JSONValue] {
        if deliveryProjection == .deferred, let fields = deferredFields { return fields }
        return try requireReceipt().deliveryFields()
    }

    /// A phone-pinned call requires its phone publication receipt; other doors cannot supply one or prove phone display.
    private func requireReceipt() throws -> MobileNotificationDeliveryReceipt {
        if case .suppressed(let preference)? = destinationOutcomes["phone"] {
            throw ToolFailureError("Not sent: this notification channel is off (" + preference + ").", effects: .none,
                owner: preference, code: "notification_suppressed")
        }
        if receipt == nil, case .unknown(_, let reason)? = destinationOutcomes["phone"] {
            throw ToolFailureError("Phone notification outcome is unknown: " + reason, effects: .unknown,
                owner: "experiences", code: "notification_unconfirmed",
                instruction: "Wait for the phone's receipt before requesting another notification.", recovery: .reconcile)
        }
        if case .notDelivered(let reason)? = destinationOutcomes["phone"] {
            throw ToolFailureError("Phone notification was not delivered: " + reason, effects: .none,
                owner: "experiences", code: "notification_not_delivered")
        }
        guard let receipt else {
            throw NSError(domain: "AttentionRouter", code: -503, userInfo: [
                NSLocalizedDescriptionKey:
                    "No paired-device receipt exists; destination outcomes: \(destinationFields)",
            ])
        }
        return receipt
    }
}
