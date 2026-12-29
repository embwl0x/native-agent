import Foundation
import CloudKit
import CryptoKit
import OSLog
import Synchronization
// Blueprint: | `CloudKitDeviceTransport+PairingStatus.swift` | Account-slot claims, pairing, presence and serialized status delivery |

extension CloudKitDeviceTransport {

    private static func pairingSecret(in record: CKRecord) throws -> Data {
        guard let hex = record["secretHex"] as? String,
              let secret = data(fromHex: hex), secret.count == 32 else {
            throw DeviceSyncError.underlying(message: """
                The existing CloudKit pairing record has an unreadable key. Repair that pairing record before claiming this account; \
                it has not been replaced.
                """)
        }
        return secret
    }

    public func publishPairing(secret: Data) async throws {
        try await withDeviceCKOperation("CloudKitDeviceTransport.publishPairing", onFailure: accountFailureReporter) {
            try await self.savePairing(secret: secret, policy: .changedKeys)
        }
        state.withLock { state in
            let reads = state.pairingReads
            reads.write { state.pairingClaim = .held }
        }
    }

    private func savePairing(secret: Data, policy: CKModifyRecordsOperation.RecordSavePolicy) async throws {
        guard secret.count == 32 else { throw DeviceSyncError.notConfigured }
        let recordType = NADeviceSyncRecordType.pairingDevice
        let secretHex = SHA256Hex.encode(secret)
        let recordName = "pairing.\(role.rawValue)"
        let publishedAt = NativeTimestampFormat.fractionalZulu(Date())
        let ck = CKRecord(
            recordType: recordType,
            recordID: CKRecord.ID(recordName: recordName)
        )
        ck["role"] = self.role.rawValue as CKRecordValue
        ck["secretHex"] = secretHex as CKRecordValue
        ck["publishedAt"] = publishedAt as CKRecordValue
        try await saveRecord(ck, policy: policy)
    }

    @discardableResult
    public func claimPairing(secret: Data) async throws -> Bool {
        guard role == .mac, secret.count == 32 else { throw DeviceSyncError.notConfigured }
        let recordName = "pairing.\(role.rawValue)"
        let ticket = state.withLock { $0.pairingReads.begin() }
        defer { state.withLock { $0.pairingReads.retire(ticket) } }
        let slot: PairingSlot = try await withDeviceCKOperation("CloudKitDeviceTransport.claimPairing", onFailure: accountFailureReporter) {
            do {
                let record = try await self.database.record(for: CKRecord.ID(recordName: recordName))
                return .holds(try Self.pairingSecret(in: record))
            } catch let error as CKError where error.code == .unknownItem {
                return .empty
            }
        }
        let owner: Data
        switch slot {
        case .holds(let held):
            owner = held
        case .empty:
            owner = try await withDeviceCKOperation("CloudKitDeviceTransport.createPairingClaim", onFailure: accountFailureReporter) {
                do {
                    try await self.savePairing(secret: secret, policy: .ifServerRecordUnchanged)
                    nativeLog("[ck-device] pairing_claim created")
                    return secret
                } catch DeviceSyncError.conflict {
                    let record = try await self.database.record(for: CKRecord.ID(recordName: recordName))
                    let owner = try Self.pairingSecret(in: record)
                    nativeLog("[ck-device] pairing_claim conflict_owner_read")
                    return owner
                }
            }
        }
        state.withLock { state in
            let reads = state.pairingReads
            reads.publish(ticket) { state.pairingClaim = owner == secret ? .held : .elsewhere }
        }
        return owner == secret
    }

    public var pairingHeldElsewhere: Bool {
        return state.withLock { $0.pairingClaim == .elsewhere }
    }

    public var holdsPairing: Bool {
        return state.withLock { role != .mac || $0.pairingClaim == .held }
    }

    func refuseUnlessHoldingPairing() throws {
        guard !holdsPairing else { return }
        throw pairingHeldElsewhere ? DeviceSyncError.pairedElsewhere
            : DeviceSyncError.transient(message: "This Mac has not read yet whether it holds the iPhone pairing.")
    }

    public func peekPairing(recovery: DeviceSyncRecovery = .init()) async throws -> (secret: Data, publishedAt: Date?) {
        guard recovery.isActive else { throw CancellationError() }
        let peerRole: NADeviceRole = role == .mac ? .ios : .mac
        let recordName = "pairing.\(peerRole.rawValue)"
        return try await withDeviceCKOperation("CloudKitDeviceTransport.peekPairing", onFailure: accountFailureReporter) {
            let record = try await self.database.record(for: CKRecord.ID(recordName: recordName))
            let publishedAt = (record["publishedAt"] as? String).flatMap(NativeTimestampFormat.parseISO8601FractionalFirst)
            return (try Self.pairingSecret(in: record), publishedAt)
        }
    }

    static func statusRecordName(role: NADeviceRole, key: String, pairingSecret: Data) -> String {
        let identity = HMAC<SHA256>.authenticationCode(for: Data("NativeAgent.status.identity.v1".utf8),
                                                     using: SymmetricKey(data: pairingSecret))
        return "status.\(role.rawValue)." + SHA256Hex.encode(identity) + ".\(key)"
    }

    public func setStatus(key: String, value: String, pairingSecret: Data) async throws {
        try refuseUnlessHoldingPairing()
        guard pairingSecret.count == 32 else { throw DeviceSyncError.notConfigured }
        let recordType = NADeviceSyncRecordType.status
        let recordName = Self.statusRecordName(role: role, key: key, pairingSecret: pairingSecret)
        let updatedAt = NativeTimestampFormat.fractionalZulu(Date())
        try await withDeviceCKOperation("CloudKitDeviceTransport.setStatus", onFailure: accountFailureReporter) {
            try await self.enqueueStatusWrite(key: key) {
                try self.refuseUnlessHoldingPairing()
                let ck = CKRecord(recordType: recordType, recordID: CKRecord.ID(recordName: recordName))
                ck["key"] = key as CKRecordValue
                ck["value"] = value as CKRecordValue
                ck["role"] = self.role.rawValue as CKRecordValue
                ck["updatedAt"] = updatedAt as CKRecordValue
                try await self.saveRecord(ck, policy: .changedKeys)
            }
        }
    }


    private static func presenceRecordName(pairingSecret: Data) -> String {
        let identity = HMAC<SHA256>.authenticationCode(for: Data("NativeAgent.presence.identity.v1".utf8),
                                                     using: SymmetricKey(data: pairingSecret))
        return "presence.mac." + SHA256Hex.encode(identity)
    }

    private static func presenceWord(_ word: String, recordName: String, timestamp: String, pairingSecret: Data) -> String {
        let signature = HMAC<SHA256>.authenticationCode(for: Data("\(recordName):\(timestamp):\(word)".utf8),
                                                      using: SymmetricKey(data: pairingSecret))
        return word + "." + Data(signature).base64EncodedString()
    }

    public func setPresence(_ word: NAMacPresence.Word, pairingSecret: Data) async throws {
        try refuseUnlessHoldingPairing()
        guard pairingSecret.count == 32 else { throw DeviceSyncError.notConfigured }
        let recordName = Self.presenceRecordName(pairingSecret: pairingSecret)
        try await withDeviceCKOperation("CloudKitDeviceTransport.setPresence", onFailure: accountFailureReporter) {
            try await self.enqueueStatusWrite(key: recordName) {
                let timestamp = NativeTimestampFormat.fractionalZulu(Date())
                let ck = CKRecord(
                    recordType: NADeviceSyncRecordType.notification,
                    recordID: CKRecord.ID(recordName: recordName)
                )
                ck["kind"] = "presence" as CKRecordValue
                ck["createdAt"] = timestamp as CKRecordValue
                let signature = HMAC<SHA256>.authenticationCode(for: Data("\(recordName):\(timestamp)".utf8),
                                                              using: SymmetricKey(data: pairingSecret))
                ck["payloadJSON"] = Data(signature).base64EncodedString() as CKRecordValue
                ck["text"] = Self.presenceWord(word.rawValue, recordName: recordName, timestamp: timestamp,
                                               pairingSecret: pairingSecret) as CKRecordValue
                try await self.saveRecord(ck, policy: .changedKeys, within: NAMacPresence.writeLimit)
            }
        }
    }

    public func peerPresence(pairingSecret: Data) async throws -> (at: Date, word: NAMacPresence.Word) {
        guard pairingSecret.count == 32 else { throw DeviceSyncError.notConfigured }
        let recordName = Self.presenceRecordName(pairingSecret: pairingSecret)
        return try await withDeviceCKOperation("CloudKitDeviceTransport.peerPresence", onFailure: accountFailureReporter) {
            let record = try await self.database.record(for: CKRecord.ID(recordName: recordName))
            guard record["kind"] as? String == "presence",
                  let timestamp = record["createdAt"] as? String,
                  let encoded = record["payloadJSON"] as? String, let signature = Data(base64Encoded: encoded),
                  HMAC<SHA256>.isValidAuthenticationCode(signature, authenticating: Data("\(recordName):\(timestamp)".utf8),
                                                       using: SymmetricKey(data: pairingSecret)) else {
                throw DeviceSyncError.underlying(message: "The Mac presence record has no verified signature.")
            }
            guard let date = record.modificationDate else {
                throw DeviceSyncError.underlying(message: "The Mac presence record has no server date.")
            }
            let said = record["text"] as? String
            let word = said?.split(separator: ".").first.flatMap { NAMacPresence.Word(rawValue: String($0)) } ?? .here
            let isSigned = said == Self.presenceWord(word.rawValue, recordName: recordName, timestamp: timestamp, pairingSecret: pairingSecret)
            return (date, isSigned ? word : .here)
        }
    }

    private func enqueueStatusWrite(
        key: String,
        work: @escaping @Sendable () async throws -> Void
    ) async throws {
        try await withCheckedThrowingContinuation { (completion: CheckedContinuation<Void, Error>) in
            state.withLock { state in
                state.pendingStatusWrites.removeValue(forKey: key)?.completion.resume(
                    throwing: DeviceSyncError.supersededStatusWrite)
                state.pendingStatusWrites[key] = (work, completion)
                guard state.statusWrites[key] == nil else { return }
                state.statusWrites[key] = Task.detached(priority: .utility) {
                    while let pending = self.nextStatusWrite(key: key) {
                        do { try await pending.work(); pending.completion.resume() }
                        catch { pending.completion.resume(throwing: error) }
                    }
                }
            }
        }
    }

    private func nextStatusWrite(key: String) -> (work: @Sendable () async throws -> Void, completion: CheckedContinuation<Void, Error>)? {
        return state.withLock { state in
            let work = state.pendingStatusWrites.removeValue(forKey: key)
            if work == nil { state.statusWrites.removeValue(forKey: key) }
            return work
        }
    }

    public func observeStatus(
        key: String,
        pairingSecret: @escaping @Sendable () async -> Data?,
        onApply: @escaping @Sendable (String, Date?, Data, DeviceSyncRecovery) async -> Bool
    ) {
        setStatusHandler(key: key, DeviceStatusObserver(pairingSecret: pairingSecret, apply: onApply))
    }

    public func drainStatusResult(pairing: Data?, recovery: DeviceSyncRecovery = .init()) async -> (result: DeviceSyncDrainResult, checked: Set<String>) {
        guard recovery.isActive, holdsPairing, beginStatusDrainOrCoalesce() else { return (.skipped(0), []) }
        var checked: Set<String> = []
        var total = 0
        var failure: DeviceSyncError?
        var skipped = false
        while true {
            checked.removeAll()
            let result = await drainStatusBody(pairing: pairing, recovery: recovery, checked: &checked)
            total += result.dispatchedCount
            switch result {
            case .success: break
            case .failure(let error, _): failure = failure ?? error
            case .skipped: skipped = true
            }
            if endStatusDrainOrContinue(recovery: recovery) { continue }
            break
        }
        if let failure { return (.failure(failure, dispatched: total), checked) }
        return (skipped ? .skipped(total) : .success(total), checked)
    }

    private func beginStatusDrainOrCoalesce() -> Bool {
        return state.withLock { state in
            if state.statusDrainInFlight { state.statusDrainAgain = true; return false }
            state.statusDrainInFlight = true
            return true
        }
    }

    private func endStatusDrainOrContinue(recovery: DeviceSyncRecovery) -> Bool {
        return state.withLock { state in
            if state.statusDrainAgain && recovery.isActive { state.statusDrainAgain = false; return true }
            state.statusDrainAgain = false
            state.statusDrainInFlight = false
            return false
        }
    }

    private func drainStatusBody(pairing: Data?, recovery: DeviceSyncRecovery, checked: inout Set<String>) async -> DeviceSyncDrainResult {
        let handlers = loadStatusHandlers()
        guard !handlers.isEmpty else { return .skipped(0) }
        let peerRole: NADeviceRole = role == .mac ? .ios : .mac
        var observers: [(key: String, handler: DeviceStatusObserver, secret: Data, id: CKRecord.ID)] = []
        var dispatched = 0
        var failure: DeviceSyncError?
        for (key, handler) in handlers {
            guard recovery.isActive else { return .skipped(0) }
            guard let secret = await handler.pairingSecret(), secret.count == 32 else {
                failure = failure ?? .notConfigured
                continue
            }
            if pairing != secret {
                return .failure(.notConfigured, dispatched: 0)
            }
            let name = Self.statusRecordName(role: peerRole, key: key, pairingSecret: secret)
            observers.append((key, handler, secret, CKRecord.ID(recordName: name)))
        }

        guard recovery.isActive else { return .skipped(0) }
        guard let first = observers.first, holdsPairing else {
            return .failure(failure ?? .notConfigured, dispatched: 0)
        }
        if role == .ios, await first.handler.pairingSecret() != first.secret {
            return .failure(.notConfigured, dispatched: 0)
        }

        do {
            let valueKeys = ["key", "role", "value"]
            let records = try await fetchStatusRecords(observers.map { $0.id }, desiredKeys: role == .ios ? [] : valueKeys)
            var changed: [CKRecord.ID: CKRecord] = [:]
            for (key, handler, secret, id) in observers {
                guard recovery.isActive else { return .skipped(0) }
                do {
                    let record = try statusRecord(records[id], key: key)
                    if !statusIsAcknowledged(record) {
                        changed[id] = record
                    } else if await handler.pairingSecret() == secret, holdsPairing {
                        checked.insert(key)
                    } else {
                        failure = failure ?? .notConfigured
                    }
                } catch {
                    let error = await reportStatusReadFailure(error)
                    failure = failure ?? error
                }
            }

            guard recovery.isActive else { return .skipped(0) }
            var values = records
            if role == .ios, !changed.isEmpty {
                guard await first.handler.pairingSecret() == first.secret else {
                    return .failure(failure ?? .notConfigured, dispatched: 0)
                }
                values = try await fetchStatusRecords(Array(changed.keys), desiredKeys: valueKeys)
            }
            for (key, handler, secret, id) in observers {
                guard recovery.isActive else { return .skipped(dispatched) }
                guard let metadataRecord = changed[id] else { continue }
                do {
                    let record = try statusRecord(values[id], key: key)
                    guard record["key"] as? String == key,
                          record["role"] as? String == peerRole.rawValue,
                          let value = record["value"] as? String else {
                        throw DeviceSyncError.underlying(message: "CloudKit status \(key) has no readable value.")
                    }
                    guard await handler.pairingSecret() == secret, holdsPairing else {
                        failure = failure ?? .notConfigured
                        continue
                    }
                    let date = record.modificationDate
                    let metadataDate = metadataRecord.modificationDate
                    let metadataTag = metadataRecord.recordChangeTag
                    let dates = [metadataDate, statusAcknowledgement(for: id.recordName)?.date].compactMap { $0 }
                    if let newest = dates.max() {
                        guard let date, date >= newest,
                              date != metadataDate || metadataTag == nil || metadataTag == record.recordChangeTag else {
                            throw DeviceSyncError.transient(message: "CloudKit status \(key) did not return its observed revision.")
                        }
                    }
                    if statusIsAcknowledged(record) { checked.insert(key); continue }
                    guard await handler.apply(value, date, secret, recovery),
                          await handler.pairingSecret() == secret, holdsPairing else {
                        failure = failure ?? .transient(message: "CloudKit status \(key) could not be applied.")
                        continue
                    }
                    acknowledgeStatus(record)
                    checked.insert(key)
                    dispatched += 1
                    recovery.didApplyData?()
                } catch {
                    let error = await reportStatusReadFailure(error)
                    failure = failure ?? error
                }
            }
        } catch {
            failure = failure ?? Self.mapError(error)
        }
        guard recovery.isActive else { return .skipped(dispatched) }
        if let failure { return .failure(failure, dispatched: dispatched) }
        return .success(dispatched)
    }

    private func fetchStatusRecords(
        _ ids: [CKRecord.ID], desiredKeys: [CKRecord.FieldKey]
    ) async throws -> [CKRecord.ID: Result<CKRecord, Error>] {
        return try await withDeviceCKOperation("CloudKitDeviceTransport.drainStatus", onFailure: accountFailureReporter) {
            try await self.database.records(for: ids, desiredKeys: desiredKeys)
        }
    }

    private func statusRecord(_ result: Result<CKRecord, Error>?, key: String) throws -> CKRecord {
        guard let result else {
            throw DeviceSyncError.underlying(message: "CloudKit status \(key) returned no record result.")
        }
        return try result.get()
    }

    private func statusIsAcknowledged(_ record: CKRecord) -> Bool {
        guard let last = statusAcknowledgement(for: record.recordID.recordName),
              let changeTag = record.recordChangeTag else { return false }
        return record.modificationDate == last.date && changeTag == last.changeTag
    }

    private func reportStatusReadFailure(_ error: Error) async -> DeviceSyncError {
        await accountFailureReporter(error)
        nativeLog("[ck-device] CloudKitDeviceTransport.drainStatus failed: \(error)")
        return Self.mapError(error)
    }
}
