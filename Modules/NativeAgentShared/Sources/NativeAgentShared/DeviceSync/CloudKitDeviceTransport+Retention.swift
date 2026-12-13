import Foundation
import CloudKit
import OSLog
import Synchronization
// Blueprint: | `CloudKitDeviceTransport+Retention.swift` | Bounded oldest-page record retention; subsequent sweeps advance through confirmed deletions |

extension CloudKitDeviceTransport {

    public static let retentionWindow: TimeInterval = 14 * 24 * 60 * 60

    public static let retentionSweepBatch = 100

    static let retentionSweepInterval: TimeInterval = 60 * 60

    static let retentionBacklogSweepInterval: TimeInterval = 60

    static func shouldSweepRetention(
        role: NADeviceRole,
        lastSweepAt: Date?,
        backlog: Bool,
        now: Date
    ) -> Bool {
        guard role == .mac else { return false }
        guard let lastSweepAt else { return true }
        let interval = backlog ? retentionBacklogSweepInterval : retentionSweepInterval
        return now.timeIntervalSince(lastSweepAt) >= interval
    }

    @discardableResult
    public func sweepExpiredRecords() async throws -> Int {
        guard holdsPairing else { return 0 }
        let now = Date()
        guard claimRetentionSweep(now: now) else { return 0 }
        let cutoff = now.addingTimeInterval(-Self.retentionWindow)
        var deleted = 0
        var backlog = false
        var failures: [String] = []
        for recordType in [
            NADeviceSyncRecordType.chatMessage,
            NADeviceSyncRecordType.notification,
        ] {
            do {
                let outcome = try await sweepExpiredRecords(recordType: recordType, cutoff: cutoff)
                deleted += outcome.deleted
                if outcome.backlog { backlog = true }
            } catch {
                failures.append(recordType + ": " + error.localizedDescription)
            }
        }
        setRetentionBacklog(backlog)
        guard failures.isEmpty else {
            throw DeviceSyncError.underlying(message:
                "CloudKit retention confirmed \(deleted) deletion(s); unreadable families: " + failures.joined(separator: "; "))
        }
        nativeLog("[ck-device] retention confirmed %d deletion(s) before %@", deleted, "\(cutoff)")
        return deleted
    }

    public func deleteRecordsSignedWithOtherKeys(current secret: Data, stillCurrent: @escaping @Sendable () async -> Bool = { true }) async throws -> Int {
        guard role == .mac, holdsPairing, secret.count == 32 else { return 0 }
        var deleted = 0
        for recordType in [NADeviceSyncRecordType.chatMessage, NADeviceSyncRecordType.notification] {
            deleted += try await withDeviceCKOperation("CloudKitDeviceTransport.foreignKeyDelete", onFailure: accountFailureReporter) {
                var count = 0
                var cursor: CKQueryOperation.Cursor?
                repeat {
                    let page = try await self.foreignKeyPage(recordType: recordType, cursor: cursor, secret: secret)
                    cursor = page.cursor
                    for start in stride(from: 0, to: page.names.count, by: 400) {
                        guard await stillCurrent() else { return count }
                        let ids = page.names[start..<min(start + 400, page.names.count)].map { CKRecord.ID(recordName: $0) }
                        let op = CKModifyRecordsOperation(recordsToSave: nil, recordIDsToDelete: ids)
                        op.qualityOfService = .utility
                        try await self.performModifyRecords(op)
                        count += ids.count
                    }
                } while cursor != nil
                return count
            }
        }
        nativeLog("[ck-device] deleted %d transport record(s) signed with other pairing keys", deleted)
        return deleted
    }

    private func foreignKeyPage(recordType: String, cursor: CKQueryOperation.Cursor?, secret: Data) async throws
        -> (names: [String], cursor: CKQueryOperation.Cursor?) {
        let op: CKQueryOperation
        if let cursor {
            op = CKQueryOperation(cursor: cursor)
        } else {
            op = CKQueryOperation(query: CKQuery(recordType: recordType, predicate: NSPredicate(
                format: "direction IN %@", [NAChatDirection.mac2ios.rawValue, NAChatDirection.ios2mac.rawValue])))
        }
        op.qualityOfService = .utility
        op.resultsLimit = 200
        op.desiredKeys = ["payloadJSON"]
        let holder = DeviceCKRecordNameHolder()
        op.recordMatchedBlock = { id, result in
            switch result {
            case .success(let ck):
                holder.noteFetched()
                guard let json = ck["payloadJSON"] as? String, let data = json.data(using: .utf8) else { return }
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                guard let message = try? decoder.decode(BridgeMessage.self, from: data), message.signature != nil,
                      !message.verifySignature(secret: secret) else { return }
                holder.add(id.recordName)
            case .failure(let error): holder.fail(error)
            }
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<(names: [String], cursor: CKQueryOperation.Cursor?), Error>) in
                op.queryResultBlock = { result in
                    switch result {
                    case .success(let next):
                        do { cont.resume(returning: (try holder.snapshot().names, next)) }
                        catch { cont.resume(throwing: Self.mapError(error)) }
                    case .failure(let err):
                        cont.resume(throwing: Self.mapError(err))
                    }
                }
                self.database.add(op)
                if Task.isCancelled { op.cancel() }
            }
        } onCancel: { op.cancel() }
    }

    private func claimRetentionSweep(now: Date) -> Bool {
        return state.withLock { state in
            guard Self.shouldSweepRetention(
                role: role,
                lastSweepAt: state.lastRetentionSweepAt,
                backlog: state.retentionBacklog,
                now: now
            ) else { return false }
            state.lastRetentionSweepAt = now
            return true
        }
    }

    private func setRetentionBacklog(_ backlog: Bool) {
        state.withLock { $0.retentionBacklog = backlog }
    }

    private func sweepExpiredRecords(recordType: String, cutoff: Date) async throws -> DeviceCKSweepOutcome {
        let page = try await withDeviceCKOperation("CloudKitDeviceTransport.sweep", onFailure: accountFailureReporter) {
            try await self.expiredRecordPage(recordType: recordType, cutoff: cutoff)
        }
        var outcome = DeviceCKSweepOutcome()
        outcome.backlog = page.fetched >= Self.retentionSweepBatch && page.names.count == page.fetched
        let names = page.names
        guard !names.isEmpty else { return outcome }
        try await withDeviceCKOperation("CloudKitDeviceTransport.sweepDelete", onFailure: accountFailureReporter) {
            let op = CKModifyRecordsOperation(recordsToSave: nil, recordIDsToDelete: names.map { CKRecord.ID(recordName: $0) })
            op.qualityOfService = .utility
            try await self.performModifyRecords(op)
        }
        outcome.deleted = names.count
        return outcome
    }

    private func expiredRecordPage(
        recordType: String,
        cutoff: Date
    ) async throws -> DeviceCKSweepPage {
        let query = CKQuery(recordType: recordType, predicate: NSPredicate(
            format: "direction IN %@",
            [NAChatDirection.mac2ios.rawValue, NAChatDirection.ios2mac.rawValue]
        ))
        query.sortDescriptors = [NSSortDescriptor(key: "modificationDate", ascending: true)]
        let op = CKQueryOperation(query: query)
        op.qualityOfService = .utility
        op.resultsLimit = Self.retentionSweepBatch
        op.desiredKeys = []

        let holder = DeviceCKRecordNameHolder()
        op.recordMatchedBlock = { id, result in
            switch result {
            case .success(let ck):
                holder.noteFetched()
                guard let modDate = ck.modificationDate else {
                    holder.fail(DeviceSyncError.underlying(message: "CloudKit retention record \(id.recordName) has no server date."))
                    return
                }
                if modDate < cutoff { holder.add(id.recordName) }
            case .failure(let error): holder.fail(error)
            }
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<DeviceCKSweepPage, Error>) in
                op.queryResultBlock = { result in
                    switch result {
                    case .success:
                        do {
                            let page = try holder.snapshot()
                            cont.resume(returning: DeviceCKSweepPage(names: page.names, fetched: page.fetched))
                        } catch { cont.resume(throwing: Self.mapError(error)) }
                    case .failure(let err):
                        cont.resume(throwing: Self.mapError(err))
                    }
                }
                self.database.add(op)
                if Task.isCancelled { op.cancel() }
            }
        } onCancel: { op.cancel() }
    }

}
