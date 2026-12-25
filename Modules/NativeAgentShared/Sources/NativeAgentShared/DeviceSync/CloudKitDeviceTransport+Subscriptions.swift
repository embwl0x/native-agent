import Foundation
import CloudKit
import OSLog
// Blueprint: | `CloudKitDeviceTransport+Subscriptions.swift` | Visible alerts and pairing, exact registration proof, and what the old road kept in the account, the mailbox's and the pages' subscriptions and each side's own status copy, taken out once |

extension CloudKitDeviceTransport {

    func leaveOldRoad(pairing secret: Data) async throws {
        let left = "NativeAgent.oldRoadLeft." + role.rawValue
        guard !UserDefaults.standard.bool(forKey: left) else { return }
        try await withDeviceCKOperation("CloudKitDeviceTransport.leaveOldRoad", onFailure: accountFailureReporter) {
            for subscription in [DeviceCloudKitSubscriptionID.mailbox, DeviceCloudKitSubscriptionID.status] {
                do { _ = try await self.database.deleteSubscription(withID: subscription) }
                catch let error as CKError where error.code == .unknownItem {}
            }
            for key in self.role == .mac ? ["mobile_snapshot_chat_v1", "mobile_snapshot_faces_v1"] : ["phone.foreground"] {
                let copy = Self.statusRecordName(role: self.role, key: key, pairingSecret: secret)
                do { _ = try await self.database.deleteRecord(withID: CKRecord.ID(recordName: copy)) }
                catch let error as CKError where error.code == .unknownItem {}
            }
        }
        for key in ["NADeviceSync.cursor." + role.rawValue + "." + containerIdentifier, "NativeAgent.iCloud.ckProcessedIDs.v1",
                    "NativeAgent.pairing.otherKeyRecordsDeletedFor", "NativeAgent.pairing.secretVersionLocal",
                    "NativeAgent.mailboxLeft." + role.rawValue, "mobile.icloud.letters"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        UserDefaults.standard.set(true, forKey: left)
    }

    func subscribeToVisibleNotifications() async throws {
        try await withDeviceCKOperation("CloudKitDeviceTransport.subscribeToVisibleNotifications", onFailure: accountFailureReporter) {
            let sub = Self.makeVisibleNotificationSubscription()
            try await self.ensureSubscription(sub)
        }
    }

    static func makeVisibleNotificationSubscription() -> CKQuerySubscription {
        let sub = CKQuerySubscription(
            recordType: NADeviceSyncRecordType.notification,
            predicate: NSPredicate(format: "direction == %@", NAChatDirection.mac2ios.rawValue),
            subscriptionID: DeviceCloudKitSubscriptionID.visibleNotifications,
            options: [.firesOnRecordCreation]
        )
        let info = CKSubscription.NotificationInfo()
        info.shouldSendContentAvailable = true
        info.shouldSendMutableContent = true
        info.alertLocalizationKey = "NATIVEAGENT_CLOUDKIT_NOTIFICATION_BODY_FORMAT"
        info.alertLocalizationArgs = ["text"]
        info.titleLocalizationKey = "NATIVEAGENT_CLOUDKIT_NOTIFICATION_TITLE_FORMAT"
        info.titleLocalizationArgs = ["notificationTitle"]
        info.soundName = "default"
        info.desiredKeys = [
            "notificationScreen",
            "notificationEventId",
            "kind",
        ]
        info.collapseIDKey = "notificationEventId"
        sub.notificationInfo = info
        return sub
    }

    public func subscribeToPairingChanges() async throws {
        try await withDeviceCKOperation("CloudKitDeviceTransport.subscribeToPairingChanges", onFailure: accountFailureReporter) {
            let predicate = NSPredicate(value: true)
            let sub = CKQuerySubscription(
                recordType: NADeviceSyncRecordType.pairingDevice,
                predicate: predicate,
                subscriptionID: DeviceCloudKitSubscriptionID.pairing,
                options: [.firesOnRecordCreation, .firesOnRecordUpdate]
            )
            sub.zoneID = CKRecordZone.default().zoneID
            let info = CKSubscription.NotificationInfo()
            info.shouldSendContentAvailable = true
            sub.notificationInfo = info
            try await self.ensureSubscription(sub)
        }
    }

    func ensureSubscription(_ subscription: CKSubscription) async throws {
        let id = subscription.subscriptionID
        var verified = false
        defer {
            if verified {
                devicePushLog.notice("Subscription verified role=\(self.role.rawValue, privacy: .public) id=\(id, privacy: .public)")
            } else {
                devicePushLog.error("Subscription not verified role=\(self.role.rawValue, privacy: .public) id=\(id, privacy: .public)")
            }
        }
        do {
            let existing = try await database.subscription(for: id)
            if Self.subscription(existing, matches: subscription) {
                verified = true
                return
            }
            let zoneMatches = Self.zone(of: existing) == Self.zone(of: subscription)
            devicePushLog.notice("Subscription repair role=\(self.role.rawValue, privacy: .public) id=\(id, privacy: .public) zoneMatches=\(zoneMatches)")
            nativeLog("[ck-device] repairing stale subscription shape for \(id)")
            do { _ = try await database.deleteSubscription(withID: id) }
            catch let error as CKError where error.code == .unknownItem {}
        } catch let error as CKError where error.code == .unknownItem {
        } catch {
            throw Self.mapError(error)
        }

        do {
            let saved = try await database.save(subscription)
            guard Self.subscription(saved, matches: subscription) else {
                throw DeviceSyncError.underlying(
                    message: "CloudKit saved subscription \(id) with an unexpected shape"
                )
            }
            verified = true
        } catch {
            if let existing = try? await database.subscription(for: id),
               Self.subscription(existing, matches: subscription) {
                verified = true
                return
            }
            if let syncError = error as? DeviceSyncError {
                throw syncError
            }
            throw Self.mapError(error)
        }
    }

    private static func zone(of subscription: CKSubscription) -> CKRecordZone.ID? {
        (subscription as? CKRecordZoneSubscription)?.zoneID ?? (subscription as? CKQuerySubscription)?.zoneID
    }

    static func subscription(
        _ existing: CKSubscription,
        matches expected: CKSubscription
    ) -> Bool {
        guard existing.subscriptionID == expected.subscriptionID, zone(of: existing) == zone(of: expected) else { return false }
        if let expectedQuery = expected as? CKQuerySubscription {
            guard let existingQuery = existing as? CKQuerySubscription,
                  existingQuery.recordType == expectedQuery.recordType,
                  existingQuery.predicate.predicateFormat == expectedQuery.predicate.predicateFormat,
                  existingQuery.querySubscriptionOptions == expectedQuery.querySubscriptionOptions else { return false }
        } else {
            guard let existingZone = existing as? CKRecordZoneSubscription, let expectedZone = expected as? CKRecordZoneSubscription,
                  existingZone.recordType == expectedZone.recordType else { return false }
        }

        switch (existing.notificationInfo, expected.notificationInfo) {
        case (nil, nil):
            return true
        case let (existingInfo?, expectedInfo?):
            return existingInfo.shouldSendContentAvailable
                    == expectedInfo.shouldSendContentAvailable
                && existingInfo.shouldSendMutableContent
                    == expectedInfo.shouldSendMutableContent
                && existingInfo.shouldBadge == expectedInfo.shouldBadge
                && existingInfo.alertBody == expectedInfo.alertBody
                && existingInfo.title == expectedInfo.title
                && existingInfo.alertLocalizationKey
                    == expectedInfo.alertLocalizationKey
                && existingInfo.alertLocalizationArgs
                    == expectedInfo.alertLocalizationArgs
                && existingInfo.titleLocalizationKey
                    == expectedInfo.titleLocalizationKey
                && existingInfo.titleLocalizationArgs
                    == expectedInfo.titleLocalizationArgs
                && existingInfo.soundName == expectedInfo.soundName
                && Set(existingInfo.desiredKeys ?? [])
                    == Set(expectedInfo.desiredKeys ?? [])
                && existingInfo.collapseIDKey == expectedInfo.collapseIDKey
        default:
            return false
        }
    }
}
