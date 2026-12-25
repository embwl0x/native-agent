import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import CryptoKit
// Blueprint: | `MobileNotificationDeliveryReceipt.swift` | CloudKit alert receipts; optional APNs wakes never prove display. |
public struct MobileNotificationDeliveryReceipt: Sendable {
    public let bridgeMessageID: String
    public let apnsReceipts: [APNSReceipt]
    public let apnsErrors: [String]
    public let eventID: String

    public init(bridgeMessageID: String, apnsReceipts: [APNSReceipt],
                apnsErrors: [String], eventID: String) {
        self.bridgeMessageID = bridgeMessageID
        self.apnsReceipts = apnsReceipts
        self.apnsErrors = apnsErrors
        self.eventID = eventID
    }

    public var status: String { "queued" }

    public var notificationOutcome: NotificationDeliveryOutcome {
        .unknown(sent: true, reason: "CloudKit publication accepted; signed phone receipt pending")
    }

    public func deliveryFields() throws -> [String: JSONValue] {
        try NoticeDelivery(delivery: "queued_to_icloud_bridge", notificationId: eventID,
            message: "Queued for the phone. Whether the phone received or showed it is not known yet.",
            bridgeMessageId: bridgeMessageID, apnsAccepted: apnsReceipts.contains { $0.isSuccess },
            apnsErrors: apnsErrors.isEmpty ? nil : apnsErrors)
            .fields().merging(["status": .string(status)]) { own, _ in own }
    }
}
public struct APNSReceipt: Sendable {
    public let apnsId: String
    public let createdAt: String
    public let status: String
    public let httpStatus: Int?
    public let response: String
    public let tokenSuffix: String
    public let deviceId: String
    public let pairedDeviceID: String?
    public let tokenSource: String
    public let tokenUpdatedAt: String?
    public let tokenAgeSeconds: Int?
    public let environment: String
    public let topic: String
    public let error: String?

    public var isSuccess: Bool {
        guard status == "ok", let httpStatus else { return false }
        return (200..<300).contains(httpStatus)
    }
    public func toJSON() -> JSONValue {
        var obj: [String: JSONValue] = [
            "apnsId": .string(apnsId),
            "createdAt": .string(createdAt),
            "status": .string(status),
            "response": .string(response),
            "tokenSuffix": .string(tokenSuffix),
            "deviceId": .string(deviceId),
            "pairedDeviceID": pairedDeviceID.map(JSONValue.string) ?? .null,
            "tokenSource": .string(tokenSource),
            "environment": .string(environment),
            "topic": .string(topic),
        ]
        if let tokenUpdatedAt {
            obj["tokenUpdatedAt"] = .string(tokenUpdatedAt)
        }
        if let tokenAgeSeconds {
            obj["tokenAgeSeconds"] = .int(Int64(tokenAgeSeconds))
        }
        if let httpStatus {
            obj["httpStatus"] = .int(Int64(httpStatus))
        }
        if let error {
            obj["error"] = .string(error)
        }
        return .object(obj)
    }
}
