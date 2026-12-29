import CloudKit
import Foundation
import Synchronization
// Blueprint: | `CloudKitDeviceTransport+Zone.swift` | The conversation's zone in iCloud: laid, read after a place, written whole or not at all with only the fields already deployed, and the one bell in it that wakes the other device |

extension CloudKitDeviceTransport {
    private static let zoneSubscription = "NAConversation."

    public static func isConversationNotification(_ userInfo: [AnyHashable: Any]) -> Bool {
        CKNotification(fromRemoteNotificationDictionary: userInfo)?.subscriptionID?.hasPrefix(zoneSubscription) == true
    }

    private static func zoneID(_ zone: String) -> CKRecordZone.ID {
        CKRecordZone.ID(zoneName: zone, ownerName: CKCurrentUserDefaultName)
    }

    private func inZone<T: Sendable>(_ label: String, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        do { return try await withDeviceCKOperation("CloudKitDeviceTransport.\(label)", onFailure: accountFailureReporter, work) }
        catch {
            if error is CancellationError { throw error }
            throw ZoneFailure.read(error) ?? Self.mapError(error)
        }
    }

    public func layZone(_ zone: String) async throws {
        try refuseUnlessHoldingPairing()
        try await inZone("layZone") {
            _ = try await self.database.save(CKRecordZone(zoneID: Self.zoneID(zone)))
        }
    }

    public func removeZone(_ zone: String) async throws {
        try refuseUnlessHoldingPairing()
        do { try await inZone("removeZone") { _ = try await self.database.deleteRecordZone(withID: Self.zoneID(zone)) } }
        catch ZoneFailure.missing {}
    }

    func watchZone(_ zone: String) async throws {
        try await inZone("watchZone") {
            let id = Self.zoneSubscription + zone
            let subscription = CKRecordZoneSubscription(zoneID: Self.zoneID(zone), subscriptionID: id)
            subscription.recordType = NADeviceSyncRecordType.status
            let info = CKSubscription.NotificationInfo()
            info.shouldSendContentAvailable = true
            subscription.notificationInfo = info
            try await self.ensureSubscription(subscription)
        }
    }

    public func readZone(_ zone: String, after place: Data?) async throws -> ZoneRead {
        try await inZone("readZone") {
            let token = try place.map(Self.changeToken)
            let page = try await self.database.recordZoneChanges(
                inZoneWith: Self.zoneID(zone), since: token,
                desiredKeys: ["direction", "sessionId", "payloadJSON", "createdAt", "senderDevice", "kind"])
            var read = ZoneRead(deleted: page.deletions.map(\.recordID.recordName),
                                place: try NSKeyedArchiver.archivedData(withRootObject: page.changeToken, requiringSecureCoding: true),
                                more: page.moreComing)
            for result in page.modificationResultsByID.values {
                do { if let thing = Self.thing(in: try result.get().record) { read.changed.append(thing) } }
                catch let error as CKError where error.code == .unknownItem { continue }
            }
            return read
        }
    }

    public func readZone(_ zone: String, named names: [String]) async throws -> ZoneRead {
        try await inZone("readZoneNamed") {
            var read = ZoneRead()
            for (id, result) in try await self.database.records(for: names.map { CKRecord.ID(recordName: $0, zoneID: Self.zoneID(zone)) }) {
                do { if let thing = Self.thing(in: try result.get()) { read.changed.append(thing) } }
                catch let error as CKError where error.code == .unknownItem { read.deleted.append(id.recordName) }
            }
            return read
        }
    }

    public func zoneThing(_ name: String, in zone: String) async throws -> ZoneThing? {
        do {
            return try await inZone("zoneThing") {
                Self.thing(in: try await self.database.record(for: CKRecord.ID(recordName: name, zoneID: Self.zoneID(zone))))
            }
        } catch ZoneFailure.gone { return nil }
    }

    @discardableResult
    public func saveZone(_ things: [ZoneThing], removing names: [String] = [], in zone: String, unlessChanged: Bool = false,
                         outlivesApp: Bool = false, rings: Bool = false, returning name: String? = nil,
                         progress: (@Sendable (Double) -> Void)? = nil) async throws -> ZoneSaved? {
        guard !things.isEmpty || !names.isEmpty else { return nil }
        try refuseUnlessHoldingPairing()
        let saved = try await inZone("saveZone") {
            let records = try things.map { try Self.record(for: $0, in: zone) } + (rings && !unlessChanged ? [self.bell(in: zone)] : [])
            return try await self.save(records, removing: names, in: zone, things: things, unlessChanged: unlessChanged, outlivesApp: outlivesApp,
                                       returning: name, progress: progress)
        }
        guard rings, unlessChanged else { return saved }
        if outlivesApp {
            let ring = modification([bell(in: zone)], removing: [], in: zone, unlessChanged: false, outlivesApp: true)
            ring.modifyRecordsResultBlock = { result in
                if case .failure(let error) = result {
                    nativeLog("[ck-device] the bell did not ring; the other device reads this at its next look: %@", error.localizedDescription)
                }
            }
            database.add(ring)
            return saved
        }
        do {
            _ = try await inZone("ringZone") {
                try await self.save([self.bell(in: zone)], in: zone, things: [], unlessChanged: false, outlivesApp: outlivesApp, progress: nil)
            }
        } catch { nativeLog("[ck-device] the bell did not ring; the other device reads this at its next look: %@", error.localizedDescription) }
        return saved
    }

    private func bell(in zone: String) -> CKRecord {
        let record = CKRecord(recordType: NADeviceSyncRecordType.status, recordID: CKRecord.ID(recordName: ZoneName.bell, zoneID: Self.zoneID(zone)))
        record["key"] = ZoneName.bell as CKRecordValue
        record["role"] = role.rawValue as CKRecordValue
        record["updatedAt"] = NativeTimestampFormat.fractionalZulu(Date()) as CKRecordValue
        return record
    }

    private func modification(_ records: [CKRecord], removing names: [String], in zone: String, unlessChanged: Bool,
                              outlivesApp: Bool) -> CKModifyRecordsOperation {
        let operation = CKModifyRecordsOperation(recordsToSave: records,
            recordIDsToDelete: names.map { CKRecord.ID(recordName: $0, zoneID: Self.zoneID(zone)) })
        operation.savePolicy = unlessChanged ? .ifServerRecordUnchanged : .allKeys
        operation.isAtomic = true
        operation.qualityOfService = .userInitiated
        operation.configuration.isLongLived = outlivesApp
        return operation
    }

    private func save(_ records: [CKRecord], removing names: [String] = [], in zone: String, things: [ZoneThing], unlessChanged: Bool,
                      outlivesApp: Bool, returning name: String? = nil, progress: (@Sendable (Double) -> Void)?) async throws -> ZoneSaved? {
        let operation = modification(records, removing: names, in: zone, unlessChanged: unlessChanged, outlivesApp: outlivesApp)
        if let progress {
            let carried = Mutex<[String: Double]>([:])
            let expected = Double(max(1, things.count { $0.file != nil }))
            operation.perRecordProgressBlock = { record, part in
                guard record["payloadAsset"] is CKAsset else { return }
                progress(carried.withLock { parts in
                    parts[record.recordID.recordName] = part
                    return min(1, parts.values.reduce(0, +) / expected)
                })
            }
        }
        let result: @Sendable () -> ZoneSaved?
        if let name, name != ZoneName.bell {
            let saved = Mutex<ZoneSaved?>(nil)
            operation.perRecordSaveBlock = { id, result in
                guard id.recordName == name, case .success(let record) = result else { return }
                let fields = ZoneSaved(system: Self.system(of: record), at: record.modificationDate)
                saved.withLock { $0 = fields }
            }
            result = { saved.withLock { $0 } }
        } else { result = { nil } }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                operation.modifyRecordsResultBlock = { done.resume(with: $0) }
                self.database.add(operation)
                if Task.isCancelled, !outlivesApp { operation.cancel() }
            }
        } onCancel: { if !outlivesApp { operation.cancel() } }
        return result()
    }

    public func fetchZoneFile(_ name: String, in zone: String, to destination: URL,
                              progress: (@Sendable (Double) -> Void)? = nil) async throws {
        try await inZone("fetchZoneFile") {
            let id = CKRecord.ID(recordName: name, zoneID: Self.zoneID(zone))
            let operation = CKFetchRecordsOperation(recordIDs: [id])
            operation.qualityOfService = .userInitiated
            operation.perRecordProgressBlock = { _, part in progress?(part) }
            let kept = Mutex<Result<Void, any Error>>(.failure(ZoneFailure.gone))
            operation.perRecordResultBlock = { _, result in
                let outcome: Result<Void, any Error> = Result {
                    guard let source = (try result.get()["payloadAsset"] as? CKAsset)?.fileURL else { throw ZoneFailure.gone }
                    let folder = destination.deletingLastPathComponent()
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let part = folder.appendingPathComponent(UUID().uuidString + ".part")
                    try FileManager.default.copyItem(at: source, to: part)
                    try? FileManager.default.removeItem(at: destination)
                    try FileManager.default.moveItem(at: part, to: destination)
                }
                kept.withLock { $0 = outcome }
            }
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                    operation.fetchRecordsResultBlock = { done.resume(with: $0) }
                    self.database.add(operation)
                    if Task.isCancelled { operation.cancel() }
                }
            } onCancel: { operation.cancel() }
            try kept.withLock { $0 }.get()
        }
    }

    private static func changeToken(_ place: Data) throws -> CKServerChangeToken {
        guard let token = try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: place) else {
            throw ZoneFailure.placeExpired
        }
        return token
    }

    private static func system(of record: CKRecord) -> Data {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: archiver)
        archiver.finishEncoding()
        return archiver.encodedData
    }

    private static func record(for thing: ZoneThing, in zone: String) throws -> CKRecord {
        guard thing.body.utf8.count <= ZoneThing.bodyLimit else {
            throw DeviceSyncError.payloadTooLarge(actualBytes: thing.body.utf8.count, maximumBytes: ZoneThing.bodyLimit)
        }
        var record = CKRecord(recordType: NADeviceSyncRecordType.chatMessage,
                              recordID: CKRecord.ID(recordName: thing.name, zoneID: zoneID(zone)))
        if let system = thing.saved?.system, let archive = try? NSKeyedUnarchiver(forReadingFrom: system) {
            archive.requiresSecureCoding = true
            if let known = CKRecord(coder: archive) { record = known }
            archive.finishDecoding()
        }
        record["direction"] = thing.pen.rawValue as CKRecordValue
        record["kind"] = thing.kind.rawValue as CKRecordValue
        record["sessionId"] = thing.session.map { $0 as CKRecordValue }
        record["createdAt"] = NativeTimestampFormat.fractionalZulu(thing.at) as CKRecordValue
        record["senderDevice"] = thing.seal as CKRecordValue
        record["text"] = "" as CKRecordValue
        record["payloadJSON"] = thing.body as CKRecordValue
        record["payloadAsset"] = thing.file.map { CKAsset(fileURL: $0) }
        return record
    }

    private static func thing(in record: CKRecord) -> ZoneThing? {
        guard let pen = (record["direction"] as? String).flatMap(ZoneThing.Pen.init(rawValue:)),
              let kind = (record["kind"] as? String).flatMap(ZoneThing.Kind.init(rawValue:)) else { return nil }
        return ZoneThing(name: record.recordID.recordName, kind: kind, pen: pen, session: record["sessionId"] as? String,
                         body: record["payloadJSON"] as? String ?? "",
                         at: (record["createdAt"] as? String).flatMap(NativeTimestampFormat.parseISO8601FractionalFirst)
                            ?? record.creationDate ?? .distantPast,
                         seal: record["senderDevice"] as? String ?? "",
                         saved: ZoneSaved(system: system(of: record), at: record.modificationDate))
    }
}
