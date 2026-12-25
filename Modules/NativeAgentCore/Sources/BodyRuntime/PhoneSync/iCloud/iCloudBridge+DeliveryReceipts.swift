import Foundation
import SenseCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `iCloudBridge+DeliveryReceipts.swift` | Signed phone receipts accept their matter's phone obligation at arrival; what each send and arrival says of itself to `PhoneReceipts` |

extension iCloudBridge {
    typealias ChatDeliveryReceipt = (fields: [String: JSONValue], status: ChatDeliveryReceiptStatus)

    public enum ReplyVerdict: String, Sendable {
        case completed
        case sentUnconfirmed = "sent_unconfirmed"
        case reserved
        case owed
    }

    nonisolated static func replyVerdict(matching receipts: [ChatDeliveryReceipt]) -> ReplyVerdict? {
        let statuses = receipts.map { $0.status }
        if statuses.contains(.acceptedByTransport) || statuses.contains(.confirmedByPeer) { return .completed }
        if statuses.contains(.submissionUnknown) { return .sentUnconfirmed }
        return statuses.contains(.dispatchReserved) ? .reserved : nil
    }

    nonisolated private static func record(_ receipt: ChatDeliveryReceipt, dataRoot: URL) async -> Bool {
        do {
            try await PhoneReceipts.at(dataRoot).record(receipt)
            return true
        } catch {
            nativeLog("[iCloudBridge] a delivery receipt was not saved: %@", error.localizedDescription)
            return false
        }
    }

    @discardableResult
    nonisolated static func appendChatDeliveryReceipt(
        _ message: BridgeMessage,
        direction: String,
        transport: String,
        status: ChatDeliveryReceiptStatus,
        secret: Data,
        dataRoot: URL,
        detail: String? = nil
    ) async -> Bool {
        var fields: [String: JSONValue] = [
            "at": .string(NativeTimestampFormat.plainZulu(Date())),
            "sentAt": .string(NativeTimestampFormat.fractionalZulu(message.timestamp)),
            "messageId": .string(message.id),
            "correlationId": message.correlationID.map { .string($0) } ?? .null,
            "sessionId": message.sessionID.map { .string($0) } ?? .null,
            "sender": .string(message.sender),
            "direction": .string(direction),
            "transport": .string(transport),
            "deliveryConfirmed": .bool(status.deliveryConfirmed),
            "signatureVerified": .bool(message.verifySignature(secret: secret)),
            "kind": message.metadata?["kind"].map { .string($0) } ?? .string("reply"),
            "targetSourceKey": message.metadata?["targetSourceKey"].map { .string($0) } ?? .null,
            "textPreview": .string(String(message.text.prefix(240))),
            "attachmentCount": .int(Int64(message.attachments?.count ?? 0)),
            "assistantRunId": message.metadata?["assistantRunId"].map(JSONValue.string) ?? message.correlationID.map(JSONValue.string) ?? .null,
        ]
        if let eventID = message.metadata?["userInfo.eventId"] ?? message.metadata?["eventId"] {
            fields["eventId"] = .string(eventID)
        }
        if let run = message.metadata?["canonicalAnswerRunId"] { fields["canonicalAnswerRunId"] = .string(run) }
        if let session = message.metadata?["canonicalAnswerSessionId"] { fields["canonicalAnswerSessionId"] = .string(session) }
        if let detail { fields["outcomeDetail"] = .string(detail) }
        return await record((fields, status), dataRoot: dataRoot)
    }

    static func appendActionResponseDeliveryReceipt(
        response: [String: String],
        correlationID: String,
        transport: String,
        status: ChatDeliveryReceiptStatus,
        dataRoot: URL
    ) async -> Bool {
        let preview = String((response["message"] ?? response["status"] ?? "").prefix(240))
        let fields: [String: JSONValue] = [
            "at": .string(NativeTimestampFormat.plainZulu(Date())),
            "messageId": response["msgId"].map { .string($0) } ?? .null,
            "correlationId": .string(correlationID),
            "sessionId": .null,
            "sender": .string("mac"),
            "direction": .string("mac_to_ios"),
            "transport": .string(transport),
            "deliveryConfirmed": .bool(status.deliveryConfirmed),
            "signatureVerified": .bool(true),
            "kind": .string("icloud_action_response"),
            "targetSourceKey": .null,
            "textPreview": .string(preview),
            "attachmentCount": .int(0),
        ]
        return await record((fields, status), dataRoot: dataRoot)
    }

    static func appendInboundSuccessReceipt(
        _ message: BridgeMessage,
        transport: String,
        secret: Data,
        dataRoot: URL
    ) async -> Bool {
        return await appendChatDeliveryReceipt(
            message,
            direction: "ios_to_mac",
            transport: transport,
            status: .deliveredToMac,
            secret: secret,
            dataRoot: dataRoot
        )
    }

    static func appendInboundActionSuccessReceipt(
        messageID: String,
        action: String,
        transport: String,
        dataRoot: URL
    ) async -> Bool {
        let fields: [String: JSONValue] = [
            "at": .string(NativeTimestampFormat.plainZulu(Date())),
            "messageId": .string(messageID),
            "correlationId": .string(messageID),
            "sessionId": .null,
            "sender": .string("ios"),
            "direction": .string("ios_to_mac"),
            "transport": .string(transport),
            "deliveryConfirmed": .bool(true),
            "signatureVerified": .bool(true),
            "kind": .string("icloud_action"),
            "targetSourceKey": .null,
            "textPreview": .string(String(action.prefix(240))),
            "attachmentCount": .int(0),
        ]
        return await record((fields, .deliveredToMac), dataRoot: dataRoot)
    }

    @discardableResult
    static func confirmChatDeliveryReceipt(
        direction: String,
        eventID: String,
        channel: String,
        dataRoot: URL
    ) async -> Bool {
        let cleanDirection = direction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanDirection == "mac_to_ios" || cleanDirection == "ios_to_mac" else {
            return false
        }
        let cleanEventID = eventID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanEventID.isEmpty else {
            return false
        }
        let cleanChannel = String(channel.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        let confirmedAt = NativeTimestampFormat.plainZulu(Date())
        let fields: [String: JSONValue] = [
            "at": .string(confirmedAt),
            "messageId": .null,
            "correlationId": .null,
            "sessionId": .null,
            "sender": .string(cleanDirection == "mac_to_ios" ? "mac" : "ios"),
            "direction": .string(cleanDirection),
            "transport": .string("notification_receipt"),
            "deliveryConfirmed": .bool(true),
            "signatureVerified": .bool(true),
            "kind": .string("notification"),
            "targetSourceKey": .null,
            "textPreview": .string(""),
            "attachmentCount": .int(0),
            "eventId": .string(cleanEventID),
            "confirmedAt": .string(confirmedAt),
            "confirmationChannel": .string(cleanChannel),
        ]
        do {
            try await PhoneReceipts.at(dataRoot).confirm((fields, .confirmedByPeer), saying: [
                "direction": .string(cleanDirection),
                "deliveryConfirmed": .bool(true),
                "eventId": .string(cleanEventID),
                "confirmedAt": .string(confirmedAt),
                "confirmationChannel": .string(cleanChannel),
                "kind": .string("notification"),
                "signatureVerified": .bool(true),
            ])
            if cleanDirection == "mac_to_ios", let matter = try await ForPerson.at(dataRoot).matter(phoneEvent: cleanEventID) {
                try await ForPerson.at(dataRoot).accepted(matter.id, .phone,
                    evidence: .init(source: PhoneReceipts.relativePath, id: cleanEventID))
            }
            return true
        } catch {
            nativeLog("Phone notification receipt %@ remains unsettled: %@", cleanEventID, error.localizedDescription)
            return false
        }
    }
}
