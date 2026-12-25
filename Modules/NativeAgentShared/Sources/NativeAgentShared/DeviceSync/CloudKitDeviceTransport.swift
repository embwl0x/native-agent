import Synchronization
import Foundation
import CloudKit
import OSLog
// Blueprint: | `CloudKitDeviceTransport.swift` | One device's hand on its iCloud account: which pushes are its own, the account's failures, single saves and what an error means, with the wait iCloud asked for |

let devicePushLog = Logger(subsystem: "NativeAgent.DeviceSync", category: "subscription")

enum DeviceCloudKitSubscriptionID {
    static let mailbox = "NAChatMessage.incoming"
    static let visibleNotifications = "NANotification.visible"
    static let pairing = "NAPairingDevice.changes"
    static let status = "NAStatus.changes"

    static let current = [visibleNotifications, pairing]
    static func recognizes(_ id: String) -> Bool {
        current.contains(id)
    }
}

func withDeviceCKOperation<T: Sendable>(
    _ label: String,
    onFailure: (@Sendable (Error) async -> Void)? = nil,
    _ work: @Sendable @escaping () async throws -> T
) async throws -> T {
    try Task.checkCancellation()
    do { return try await work() }
    catch {
        await onFailure?(error)
        nativeLog("[ck-device] \(label) failed: \(error)")
        throw error
    }
}

final class DeviceCKRecordNameHolder: Sendable {
    private struct State {
        var names: [String] = []
        var fetched = 0
        var failure: Error?
    }
    private let state = Mutex(State())
    func noteFetched() { state.withLock { $0.fetched += 1 } }
    func add(_ name: String) { state.withLock { $0.names.append(name) } }
    func fail(_ error: Error) {
        state.withLock { state in
            if state.failure == nil { state.failure = error }
        }
    }
    func snapshot() throws -> (names: [String], fetched: Int) {
        return try state.withLock { state in
            if let error = state.failure { throw error }
            return (state.names, state.fetched)
        }
    }
}

struct DeviceCKSweepPage: Sendable {
    let names: [String]
    let fetched: Int
}

struct DeviceCKSweepOutcome {
    var deleted = 0
    var backlog = false
}

public final class CloudKitDeviceTransport: Sendable {
    public let role: NADeviceRole
    public let containerIdentifier: String

    struct State {
        var statusWrites: [String: Task<Void, Never>] = [:]
        var pendingStatusWrites: [String: (work: @Sendable () async throws -> Void, completion: CheckedContinuation<Void, Error>)] = [:]
        var statusHandlers: [String: DeviceStatusObserver] = [:]
        var statusDrainInFlight = false
        var statusDrainAgain = false
        var statusAcknowledgements: [String: (date: Date, changeTag: String?)] = [:]
        var lastRetentionSweepAt: Date?
        var retentionBacklog = false
        var accountFailureHandler: (@Sendable (DeviceSyncAccountFailure) async -> Void)?
        var pairingClaim: PairingClaim = .unread
        let pairingReads = LatestRead()
    }
    let state = Mutex(State())

    public func observeAccountFailures(_ handler: @escaping @Sendable (DeviceSyncAccountFailure) async -> Void) {
        state.withLock { state in
            state.accountFailureHandler = handler
        }
    }

    private func loadAccountFailureHandler() -> (@Sendable (DeviceSyncAccountFailure) async -> Void)? {
        return state.withLock { $0.accountFailureHandler }
    }

    private func reportAccountFailure(_ error: Error) async {
        guard case .account(let failure) = Self.mapError(error) else { return }
        await loadAccountFailureHandler()?(failure)
    }

    var accountFailureReporter: @Sendable (Error) async -> Void {
        { error in await self.reportAccountFailure(error) }
    }

    init(
        role: NADeviceRole,
        containerIdentifier: String
    ) {
        self.role = role
        self.containerIdentifier = containerIdentifier
    }

    public static func isDeviceSyncNotification(_ userInfo: [AnyHashable: Any]) -> Bool {
        guard let note = CKNotification(fromRemoteNotificationDictionary: userInfo),
              let subID = note.subscriptionID else { return false }
        return DeviceCloudKitSubscriptionID.recognizes(subID) || isConversationNotification(userInfo)
    }

    public static func isPairingNotification(_ userInfo: [AnyHashable: Any]) -> Bool {
        guard let subID = CKNotification(fromRemoteNotificationDictionary: userInfo)?.subscriptionID else { return false }
        return subID == DeviceCloudKitSubscriptionID.pairing || subID.hasPrefix("NAPairingDevice.")
    }

    var database: CKDatabase {
        CKContainer(identifier: containerIdentifier).privateCloudDatabase
    }

    func setStatusHandler(key: String, _ h: DeviceStatusObserver) {
        state.withLock { $0.statusHandlers[key] = h }
    }

    func loadStatusHandlers() -> [String: DeviceStatusObserver] {
        return state.withLock { $0.statusHandlers }
    }

    func statusAcknowledgement(for recordName: String) -> (date: Date, changeTag: String?)? {
        state.withLock { $0.statusAcknowledgements[recordName] }
    }

    func acknowledgeStatus(_ record: CKRecord) {
        guard let date = record.modificationDate else { return }
        let name = record.recordID.recordName
        let changeTag = record.recordChangeTag
        state.withLock { state in
            if let last = state.statusAcknowledgements[name], date < last.date { return }
            state.statusAcknowledgements[name] = (date, changeTag)
        }
    }

    static func data(fromHex hex: String) -> Data? {
        let clean = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count % 2 == 0 else { return nil }
        var out = Data(capacity: clean.count / 2)
        var idx = clean.startIndex
        while idx < clean.endIndex {
            let next = clean.index(idx, offsetBy: 2)
            guard let byte = UInt8(clean[idx..<next], radix: 16) else { return nil }
            out.append(byte)
            idx = next
        }
        return out
    }

    nonisolated func saveRecord(_ record: CKRecord, policy: CKModifyRecordsOperation.RecordSavePolicy,
                                within limit: TimeInterval? = nil) async throws {
        let op = CKModifyRecordsOperation(recordsToSave: [record], recordIDsToDelete: nil)
        op.savePolicy = policy
        op.qualityOfService = .userInitiated
        if let limit { op.configuration.timeoutIntervalForResource = limit }
        try await performModifyRecords(op)
    }

    func performModifyRecords(_ op: CKModifyRecordsOperation) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                op.modifyRecordsResultBlock = { result in
                    switch result {
                    case .success: cont.resume()
                    case .failure(let err): cont.resume(throwing: Self.mapError(err))
                    }
                }
                self.database.add(op)
                if Task.isCancelled { op.cancel() }
            }
        } onCancel: { op.cancel() }
    }

    static func mapError(_ err: Error) -> DeviceSyncError {
        if let error = err as? DeviceSyncError { return error }
        if let failure = accountFailure(in: err) { return .account(failure) }
        if let ck = err as? CKError {
            if ck.code == .partialFailure,
               let partial = ck.partialErrorsByItemID {
                let nested = partial.values.compactMap { $0 as? CKError }
                if nested.contains(where: { $0.code == .serverRecordChanged }) {
                    return .conflict
                }
                if let first = nested.first(where: { $0.code != .batchRequestFailed }) ?? nested.first {
                    let mapped = mapError(first)
                    guard case .transient(let message, nil) = mapped else { return mapped }
                    return .transient(message: message, retryAfter: ck.retryAfterSeconds)
                }
            }
            switch ck.code {
            case .quotaExceeded: return .quotaExceeded
            case .notAuthenticated: return .unauthorized
            case .serverRecordChanged: return .conflict
            case .networkUnavailable, .networkFailure, .serverResponseLost, .serviceUnavailable, .requestRateLimited, .zoneBusy:
                return .transient(message: ck.localizedDescription, retryAfter: ck.retryAfterSeconds)
            default:
                return ck.retryAfterSeconds.map { .transient(message: ck.localizedDescription, retryAfter: $0) }
                    ?? .underlying(message: ck.localizedDescription)
            }
        }
        return .underlying(message: err.localizedDescription)
    }

    private static func accountFailure(in error: Error) -> DeviceSyncAccountFailure? {
        guard let ck = error as? CKError else { return nil }
        switch ck.code {
        case .accountTemporarilyUnavailable, .notAuthenticated, .badContainer,
             .badDatabase, .missingEntitlement, .managedAccountRestricted, .permissionFailure:
            return DeviceSyncAccountFailure(code: ck.code.rawValue, detail: ck.localizedDescription)
        default:
            if let partial = ck.partialErrorsByItemID {
                for nested in partial.values {
                    if let failure = accountFailure(in: nested) { return failure }
                }
            }
            if let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? Error {
                return accountFailure(in: underlying)
            }
            return nil
        }
    }
}

enum PairingSlot: Sendable { case empty, holds(Data) }
enum PairingClaim: Sendable { case unread, held, elsewhere }
struct DeviceStatusObserver: Sendable {
    let pairingSecret: @Sendable () async -> Data?
    let apply: @Sendable (String, Date?, Data, DeviceSyncRecovery) async -> Bool
}
