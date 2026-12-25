import Foundation
import NativeAgentShared
// Blueprint: | `NotificationDeliveryOutcome.swift` | One door's delivery, its quiet-hours deferral or its wait for the user to leave without knowing; recorded intent is not transport acceptance |

public enum NotificationDeliveryOutcome: Codable, Sendable, Equatable {
    case delivered
    case deferred(until: Date)
    case waiting
    case notDelivered(reason: String)
    case suppressed(preference: String)
    case unknown(sent: Bool, reason: String)

    public var settled: Bool {
        switch self {
        case .delivered, .suppressed: return true
        case .deferred, .waiting, .notDelivered, .unknown: return false
        }
    }

    public var deferredFields: [String: JSONValue]? {
        guard case .deferred(let until) = self else { return nil }
        let time = NativeTimestampFormat.plainZulu(until)
        return [
            "status": .string("held"), "delivery": .string("deferred"), "ok": .bool(true),
            "effects": .string("occurred"), "recorded": .bool(true), "delivered": .bool(false), "posted": .bool(false),
            "deferredUntil": .string(time),
            "message": .string("Recorded and owed. It goes when the user's quiet hours end at " + time
                + ". Sending it again would notify twice."),
        ]
    }
}

public struct NotificationDeliveryFailure: Error, LocalizedError, Sendable {
    public let outcome: NotificationDeliveryOutcome
    public let errorDescription: String?
    public init(_ outcome: NotificationDeliveryOutcome, _ description: String) {
        self.outcome = outcome
        self.errorDescription = description
    }
}
