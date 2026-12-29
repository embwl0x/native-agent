import CloudKit
import Foundation
import NativeAgentShared
import UserNotifications
// Blueprint: | `MobileNotificationRouting.swift` | Phone notification category, what a locked phone says in place of the words, and where an alert leads, read from its letter in the conversation |

enum MobileNotificationRouting {
    static let approvalCategory = "nativeagent.mobile.approval"
    static let messageCategory = "nativeagent.mobile.message"
    static let askCategory = "nativeagent.mobile.ask"
    static let noteCategory = "nativeagent.mobile.note"
    static let approve = "nativeagent.mobile.approve"
    static let deny = "nativeagent.mobile.deny"
    static let reply = "nativeagent.mobile.reply"
    static let replyEnvelopeKey = "notificationReplyEnvelope"

    static func register() {
        let quiet = [(askCategory, "I'm asking you for something"), (noteCategory, "I have something for you")].map { id, words in
            UNNotificationCategory(identifier: id, actions: [], intentIdentifiers: [], hiddenPreviewsBodyPlaceholder: words, options: [])
        }
        UNUserNotificationCenter.current().setNotificationCategories(nativeAgentNotificationCategories(
            approvalCategory: approvalCategory, messageCategory: messageCategory,
            approve: approve, deny: deny, reply: reply, replyPlaceholder: "Message your agent"
        ).union(quiet))
    }

    static func plain(_ source: String, name: String? = nil) -> UNMutableNotificationContent {
        let alert = PhoneAlert(name: name, info: ["source": source])
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.body
        content.categoryIdentifier = noteCategory
        content.userInfo = ["screen": "activity", "source": source]
        return content
    }

    static func resolvingCloudKitRouting(_ content: UNNotificationContent) async throws -> (content: UNNotificationContent, pairing: String?) {
        guard let query = CKNotification(fromRemoteNotificationDictionary: content.userInfo) as? CKQueryNotification,
              let recordID = query.recordID,
              let containerID = Bundle.main.object(forInfoDictionaryKey: "NativeAgentICloudContainerID") as? String,
              DeviceCloudKitPreflight.hasCloudKitEntitlement(),
              DeviceCloudKitPreflight.entitlementGrantsContainer(containerID) else {
            throw NSError(domain: "NativeAgentNotification", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "The CloudKit notification or its container is unavailable."])
        }
        let record = try await CKContainer(identifier: containerID).privateCloudDatabase.record(for: recordID)
        guard record.recordType == NADeviceSyncRecordType.notification, let pairing = nonEmpty(record["senderDevice"] as? String),
              let envelope = try await letter(recordID.recordName, pairing: pairing, container: containerID),
              envelope.sender == "mac", let metadata = envelope.metadata, metadata["kind"] == "notification" else {
            throw NSError(domain: "NativeAgentNotification", code: 2,
                userInfo: [NSLocalizedDescriptionKey: "The alert's letter is not in the conversation."])
        }
        return (try routed(envelope, pairing: pairing, metadata: metadata, sound: content.sound), pairing)
    }

    static func routed(_ envelope: BridgeMessage, pairing: String, metadata: [String: String],
                       sound: UNNotificationSound? = nil) throws -> UNMutableNotificationContent {
        let alert = PhoneAlert(name: CommunicationNotification.name(for: pairing), letter: envelope)
        let copy = UNMutableNotificationContent()
        copy.userInfo[BridgeMessage.notificationPairingKey] = pairing
        copy.userInfo["notificationSentAt"] = envelope.timestamp.timeIntervalSince1970
        copy.sound = sound
        copy.title = alert.title
        copy.body = alert.body
        copy.categoryIdentifier = noteCategory
        for key in ["itemId", "approvalId", "sessionId", "originSessionId", "screen", "source", "eventId", "correlationId", "taskId"] {
            if let value = nonEmpty(metadata["userInfo.\(key)"]) { copy.userInfo[key] = value }
        }
        if metadata["userInfo.source"] == "approval", copy.userInfo["approvalId"] == nil {
            copy.userInfo["approvalId"] = copy.userInfo["itemId"]
        }
        if copy.userInfo["approvalId"] != nil {
            copy.userInfo[replyEnvelopeKey] = try replyEnvelope(envelope)
        } else if metadata["userInfo.screen"] == PhoneRequest.alertScreen {
            copy.categoryIdentifier = askCategory
        } else if let session = replySession(metadata) {
            copy.userInfo["sessionId"] = session
            copy.userInfo["screen"] = "chat"
            copy.userInfo[replyEnvelopeKey] = try replyEnvelope(envelope)
            copy.categoryIdentifier = messageCategory
        }
        return copy
    }

    static func letter(_ id: String, pairing: String, container: String) async throws -> BridgeMessage? {
        let transport = try DeviceSyncTransportResolver.makeCloudKitTransport(role: .ios, containerIdentifier: container)
        let zone = ZoneName.zone(fingerprint: pairing)
        guard let letter = try await transport.zoneThing(ZoneName.letter(id), in: zone) else { return nil }
        return try await ZoneLetter.message(in: letter, through: transport, zone: zone)
    }

    private static func replyEnvelope(_ message: BridgeMessage) throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return String(decoding: try encoder.encode(message), as: UTF8.self)
    }

    static func decodeReplyEnvelope(_ payload: String) throws -> BridgeMessage {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(BridgeMessage.self, from: Data(payload.utf8))
    }

    static func replySession(_ metadata: [String: String]) -> String? {
        guard metadata["kind"] == "notification", nonEmpty(metadata[BridgeMessage.notificationPairingKey]) != nil,
              metadata["userInfo.source"] != "approval", nonEmpty(metadata["userInfo.approvalId"]) == nil else { return nil }
        if let session = nonEmpty(metadata["userInfo.sessionId"]) { return session }
        let screen = nonEmpty(metadata["userInfo.screen"])
        return screen == nil || screen == "activity" ? nonEmpty(metadata["userInfo.originSessionId"]) : nil
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let clean = value?.trimmingCharacters(in: .whitespacesAndNewlines), !clean.isEmpty else { return nil }
        return clean
    }
}
