import Foundation
import CloudKit
import Intents
import NativeAgentShared
import UIKit
import UserNotifications
// Blueprint: | `CommunicationNotification.swift` | Verified remote notification fields and communication presentation |

enum NativeAgentRemoteNotificationPayload {
    static func string(
        directKey: String,
        cloudKitRecordKey: String,
        in userInfo: [AnyHashable: Any]
    ) -> String? {
        if let direct = nonEmpty(userInfo[directKey] as? String) {
            return direct
        }
        if let query = CKNotification(fromRemoteNotificationDictionary: userInfo) as? CKQueryNotification,
           let value = nonEmpty(query.recordFields?[cloudKitRecordKey] as? String) {
            return value
        }
        return nil
    }

    static func eventID(in userInfo: [AnyHashable: Any]) -> String? {
        let direct = string(directKey: "eventId", cloudKitRecordKey: "notificationEventId", in: userInfo)
        let nested = (userInfo["nativeagent"] as? [String: Any])?["eventId"] as? String
        return [direct, nested].compactMap { nonEmpty($0) }
            .first { NativeAgentDeviceEventIdentity.isCanonical($0) }?.lowercased()
    }

    static func matches(_ request: UNNotificationRequest, events: Set<String>) -> Bool {
        let id = request.identifier, prefix = "nativeagent.event."
        if events.contains(id) || (id.hasPrefix(prefix) && events.contains(String(id.dropFirst(prefix.count)))) { return true }
        return eventID(in: request.content.userInfo).map { events.contains($0) } == true
    }

    private static func nonEmpty(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }
}

enum CommunicationNotification {
    private static var defaults: UserDefaults? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "NativeAgentNotificationGroup") as? String else { return nil }
        return UserDefaults(suiteName: group)
    }

    static func name(for pairing: String) -> String? {
        guard let sender = defaults?.dictionary(forKey: "sender") as? [String: String], sender["pairing"] == pairing else { return nil }
        return sender["name"]
    }

    static func remember(name: String, pairing: String) {
        defaults?.set(["name": name, "pairing": pairing], forKey: "sender")
    }

    static func forget() { defaults?.removeObject(forKey: "sender") }

    static func decorate(_ content: UNNotificationContent, pairing: String?) async throws -> UNNotificationContent {
        guard let pairing, let name = Self.name(for: pairing) else {
            throw NSError(domain: "CommunicationNotification", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "No matching paired sender identity has synced to this phone."])
        }
        let avatar = UIImage(named: "AgentAvatar")?.pngData().map { INImage(imageData: $0) }
        let sender = INPerson(personHandle: INPersonHandle(value: "agent-\(pairing)", type: .unknown),
            nameComponents: nil, displayName: name, image: avatar, contactIdentifier: nil,
            customIdentifier: "agent-\(pairing)")
        let session = content.userInfo["sessionId"] as? String ?? "direct"
        let intent = INSendMessageIntent(recipients: nil, outgoingMessageType: .outgoingMessageText,
            content: content.body, speakableGroupName: nil,
            conversationIdentifier: "\(pairing)-\(session)", serviceName: nil, sender: sender, attachments: nil)
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = .incoming
        try await interaction.donate()
        return try content.updating(from: intent)
    }
}
