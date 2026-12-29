import Foundation
import CloudKit
import OSLog
import Synchronization
// Blueprint: | `CloudKitDeviceTransport+Retention.swift` | Bounded oldest-page record retention; subsequent sweeps advance through confirmed deletions; each page gives way while a user is waiting |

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
            try await UserWaiting.shared.giveWay(.phoneCleanup, serving: .upkeep)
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

    public var retentionDue: Bool {
        state.withLock { Self.shouldSweepRetention(role: role, lastSweepAt: $0.lastRetentionSweepAt, backlog: $0.retentionBacklog, now: Date()) }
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
        try await UserWaiting.shared.giveWay(.phoneCleanup, serving: .upkeep)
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
