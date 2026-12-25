import PersistenceCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import SenseCore
import CoreData
// Blueprint: | `MacSyncMobileNotificationRelay.swift` | Sole registration writer; immutable publication intents keyed by the canonical event |

public struct MacSyncMobileNotificationRelay: Sendable {
    unowned let sync: DeviceSync

    static func pushTokens(at path: URL) -> Kept<[String: JSONValue]> { .at(path, empty: [:], form: .object(pretty: true)) }

    static func pushTokens(dataRoot: URL) -> Kept<[String: JSONValue]> {
        pushTokens(at: dataRoot.appendingPathComponent("notifications/push_tokens.json"))
    }

    static func storePushToken(
        deviceId: String,
        pairedDeviceID: String,
        token: String,
        environment: String,
        bundleId: String,
        dataRoot: URL = PersistenceCore.defaultDataRoot()
    ) async throws {
        _ = try APNSSender.Environment.checked(environment)
        try pushTokens(dataRoot: dataRoot).edit { root in
            root = root.filter { existingDeviceID, value in
                existingDeviceID == deviceId || value.objectValue?["token"]?.stringValue != token
            }
            var entry = root[deviceId]?.objectValue ?? [:]
            entry["deviceId"] = .string(deviceId)
            entry["pairedDeviceID"] = .string(pairedDeviceID)
            entry["token"] = .string(token)
            entry["environment"] = .string(environment)
            entry["bundleId"] = .string(bundleId)
            entry["lastSeen"] = .string(NativeTimestampFormat.plainZulu(Date()))
            root[deviceId] = .object(entry)
        }
    }

    static func prunePushToken(_ token: String, unregisteredAt: Date, dataRoot: URL) async throws {
        try pushTokens(dataRoot: dataRoot).edit { root in
            for (deviceID, value) in root {
                guard case .object(var entry) = value, entry["token"]?.stringValue == token,
                      let lastSeen = entry["lastSeen"]?.stringValue.flatMap(NativeTimestampFormat.parsePlainISO8601),
                      lastSeen < unregisteredAt else { continue }
                entry.removeValue(forKey: "token")
                root[deviceID] = .object(entry)
            }
        }
    }

    @discardableResult
    public func sendNotification(userInfo: [String: String]) async throws -> MobileNotificationDeliveryReceipt {
        guard !Task.isCancelled else {
            throw NotificationDeliveryFailure(.notDelivered(reason: "cancelled before dispatch"), "cancelled before dispatch")
        }
        let eventID = NativeAgentDeviceEventIdentity.notification(userInfo: userInfo)
        await beginDeliveryPrediction(eventID: eventID, source: userInfo["source"] ?? "notification")
        do {
            return try await sendSignedNotification(userInfo: userInfo, eventID: eventID)
        } catch let unknown as DeviceSyncSendOutcomeUnknown {
            throw NotificationDeliveryFailure(.unknown(sent: true, reason: unknown.localizedDescription), unknown.localizedDescription)
        } catch is CancellationError {
            throw NotificationDeliveryFailure(
                .unknown(sent: true, reason: "Phone publication was cancelled; acceptance unconfirmed"),
                "Phone publication was cancelled; acceptance unconfirmed")
        } catch let failure as ToolFailureError where failure.effects != .none {
            throw NotificationDeliveryFailure(.unknown(sent: true, reason: failure.localizedDescription), failure.localizedDescription)
        } catch {
            await failDeliveryPrediction(eventID: eventID, source: userInfo["source"] ?? "notification")
            throw NotificationDeliveryFailure(.notDelivered(reason: error.localizedDescription), error.localizedDescription)
        }
    }

    private func sendSignedNotification(userInfo: [String: String], eventID: String) async throws -> MobileNotificationDeliveryReceipt {
        var eventInfo = userInfo
        eventInfo["eventId"] = eventID
        let publication = try await retainPublication(userInfo: eventInfo, eventID: eventID)
        var metadata = ["kind": "notification", "title": publication.title, "body": publication.body]
        if let subtitle = publication.subtitle { metadata["subtitle"] = subtitle }
        for (key, value) in publication.userInfo { metadata["userInfo.\(key)"] = value }
        let message = try await sync.bridge.sendChatMessage(
            text: publication.body, metadata: metadata, messageID: eventID, timestamp: publication.timestamp,
            bindNotificationPairing: publication.bindsReplyPairing == true
        )
        let push = await sync.apns.sendNotificationWake(userInfo: publication.userInfo, dataRoot: sync.dataRoot)
        return MobileNotificationDeliveryReceipt(bridgeMessageID: message.id,
            apnsReceipts: push.receipts, apnsErrors: push.errors, eventID: eventID)
    }

    private struct NotificationPublication: Codable, Sendable {
        let title: String
        let subtitle: String?
        let body: String
        let userInfo: [String: String]
        let timestamp: Date
        let bindsReplyPairing: Bool?
    }

    func publishedItem(eventID: String) async throws -> String? {
        guard let info = try await retainedPublication(eventID: eventID)?.userInfo,
              info["source"] != "inbox_digest" else { return nil }
        return info["itemId"]
    }

    private func retainedPublication(eventID: String) async throws -> NotificationPublication? {
        let path = sync.dataRoot.appendingPathComponent("notifications/publications/\(eventID).json")
        return try await DurableFiles.withFileLock(path) {
            do { return try JSONDecoder().decode(NotificationPublication.self, from: Data(contentsOf: path)) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
        }
    }

    private func retainPublication(userInfo: [String: String], eventID: String) async throws -> NotificationPublication {
        let path = sync.dataRoot.appendingPathComponent("notifications/publications/\(eventID).json")
        do {
            return try await DurableFiles.withFileLock(path) {
                let data: Data
                do { data = try Data(contentsOf: path) }
                catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                    let alert = PhoneAlert(name: NotificationDefaults.agentDisplayName(dataRoot: sync.dataRoot), info: userInfo)
                    let publication = NotificationPublication(title: alert.title, subtitle: nil, body: alert.body, userInfo: userInfo,
                                                               timestamp: Date(), bindsReplyPairing: true)
                    try DurableFiles.writeDataAtomicDurable(try JSONEncoder().encode(publication), to: path)
                    return publication
                }
                let publication = try JSONDecoder().decode(NotificationPublication.self, from: data)
                var expected = userInfo
                if publication.userInfo["messageId"] == nil { expected["messageId"] = nil }
                if expected["source"] == "inbox_digest" {
                    if let item = publication.userInfo["itemId"], ForPerson.phoneEvent(item) == eventID { expected["itemId"] = item }
                    expected["count"] = publication.userInfo["count"]
                    expected["kind"] = publication.userInfo["kind"]
                }
                if expected["source"] == "intention" { expected["due"] = publication.userInfo["due"] }
                if expected["source"] == "phone_request", publication.userInfo["kind"] == nil { expected["kind"] = nil }
                if let approval = publication.userInfo["approvalId"], approval == expected["itemId"], expected["screen"] == "inbox" {
                    expected["screen"] = "approvals"
                    expected["approvalId"] = approval
                }
                guard publication.userInfo == expected else {
                    throw NSError(domain: "NativeAgentMobileNotify", code: 2, userInfo: [
                        NSLocalizedDescriptionKey: """
                            This notification event already has different retained content. Preserve its publication and repair the producer's event \
                            identity; retrying must not replace the original alert.
                            """
                    ])
                }
                return publication
            }
        } catch {
            throw ToolFailureError("Notification publication \(path.path) is unavailable: \(error.localizedDescription)",
                effects: .unknown, owner: "phone notifications",
                nextCall: ToolFailureError.call("app", ["page": .string("connectors")]),
                code: "notification_publication_unavailable",
                instruction: """
                    Preserve the publication bytes and repair their read/write failure or the producer's conflicting event identity before retrying. An \
                    earlier attempt may already have reached the phone.
                    """,
                recovery: .repair)
        }
    }

    public func beginDeliveryPrediction(eventID: String, source: String) async {
        await recordDeliveryPrediction(eventID: eventID, kind: .phoneDeliveryStarted, intensity: 0.30,
                                       valence: nil, detailKey: "source", detail: source)
    }

    func receiveDeliveryPrediction(eventID: String, channel: String) async {
        await recordDeliveryPrediction(eventID: eventID, kind: .phoneDeliveryReceived, intensity: 0.60,
                                       valence: 0.15, detailKey: "channel", detail: channel)
    }

    public func failDeliveryPrediction(eventID: String, source: String) async {
        await recordDeliveryPrediction(eventID: eventID, kind: .phoneDeliveryFailed, intensity: 0.65,
                                       valence: -0.35, detailKey: "source", detail: source)
    }

    private func recordDeliveryPrediction(eventID: String, kind: SomaticSignalKind, intensity: Double,
                                          valence: Double?, detailKey: String, detail: String) async {
        guard NativeAgentDeviceEventIdentity.isCanonical(eventID) else { return }
        await sync.cognition?.ingestOrganismSignal(
            kind: kind,
            sourceOrgan: "phone.\(eventID)",
            intensity: intensity,
            valence: valence,
            metadata: [
                "predictionCorrelationId": .string(eventID),
                "eventId": .string(eventID),
                detailKey: .string(detail),
            ],
            persistSynchronously: false
        )
    }

    @discardableResult
    public func sendICloudReplyPushNotification(
        sessionID: String?,
        correlationID: String,
        kind: String,
        messageID: String? = nil
    ) async -> Bool {
        guard NotificationChannelPreference.push() else { return false }
        let correlation = correlationID.trimmingCharacters(in: .whitespacesAndNewlines)
        let kind = kind.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !correlation.isEmpty, !kind.isEmpty else {
            nativeLog("[iCloudBridge] chat reply notification refused: missing correlation or reply kind")
            return false
        }
        var info = ["screen": "chat", "source": "icloud_chat_reply", "correlationId": correlation,
                    "kind": kind, "dedupKey": "icloud_chat_reply:\(correlation):\(kind)"]
        if let session = sessionID?.trimmingCharacters(in: .whitespacesAndNewlines), !session.isEmpty {
            info["sessionId"] = session
            info["messageId"] = messageID
        }
        if kind == "error" { info["urgency"] = "urgent" }
        do {
            let receipt = try await sendNotification(userInfo: info)
            return receipt.notificationOutcome == .delivered
        } catch {
            nativeLog("[iCloudBridge] chat reply notification remains owed correlation=%@: %@", correlationID, error.localizedDescription)
            return false
        }
    }
}
