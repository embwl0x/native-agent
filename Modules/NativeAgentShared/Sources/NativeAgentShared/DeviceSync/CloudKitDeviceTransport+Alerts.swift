import CloudKit
import Foundation
import OSLog
// Blueprint: | `CloudKitDeviceTransport+Alerts.swift` | What wakes a device: the subscriptions iCloud holds for it, each with its dated outcome, and the record a phone's alert is shown from, which says only what iOS shows and whose letter it belongs to |

extension CloudKitDeviceTransport {
    public func registerPush(_ kinds: [DevicePushRegistration], pairing secret: Data?) async -> [DevicePushRegistration: DevicePushReading] {
        var readings: [DevicePushRegistration: DevicePushReading] = [:]
        for kind in kinds {
            do {
                switch kind {
                case .messages:
                    guard let secret else { continue }
                    try await watchZone(ZoneName.zone(pairing: secret))
                    try await leaveOldRoad(pairing: secret)
                case .alerts: try await subscribeToVisibleNotifications()
                }
                readings[kind] = DevicePushReading(at: Date(), failure: nil)
            } catch {
                devicePushLog.error("""
                    Push registration failed kind=\(kind.rawValue, privacy: .public) \
                    role=\(self.role.rawValue, privacy: .public): \
                    \(String(describing: error), privacy: .public)
                    """)
                readings[kind] = DevicePushReading(at: Date(), failure: error.localizedDescription)
            }
        }
        return readings
    }

    public func postAlert(for message: BridgeMessage, pairing secret: Data, agentName: String) async throws {
        try refuseUnlessHoldingPairing()
        try await withDeviceCKOperation("CloudKitDeviceTransport.postAlert", onFailure: accountFailureReporter) {
            let alert = PhoneAlert(name: agentName, letter: message)
            let record = CKRecord(recordType: NADeviceSyncRecordType.notification, recordID: CKRecord.ID(recordName: message.id))
            record["direction"] = NAChatDirection.mac2ios.rawValue as CKRecordValue
            record["kind"] = "notification" as CKRecordValue
            record["text"] = alert.body as CKRecordValue
            record["createdAt"] = NativeTimestampFormat.fractionalZulu(message.timestamp) as CKRecordValue
            record["senderDevice"] = BridgeMessage.pairingFingerprint(secret).map { $0 as CKRecordValue }
            record["notificationTitle"] = alert.title as CKRecordValue
            record["notificationScreen"] = message.metadata?["userInfo.screen"].map { $0 as CKRecordValue }
            record["notificationEventId"] = message.metadata?["userInfo.eventId"].map { $0 as CKRecordValue }
            do { try await self.saveRecord(record, policy: .ifServerRecordUnchanged) }
            catch DeviceSyncError.conflict {}
        }
    }
}
