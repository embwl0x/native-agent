import Foundation
import CloudKit
import CryptoKit
import OSLog
import Synchronization
// Blueprint: | `CloudKitDeviceTransport+Messages.swift` | Signed sends and serialized two-family drains |

extension CloudKitDeviceTransport {

    public func send(_ message: BridgeMessage) async throws {
        try await send(message, beforeDispatch: {})
    }

    public func send(_ message: BridgeMessage, beforeDispatch: @Sendable () async throws -> Void) async throws {
        try refuseUnlessHoldingPairing()
        let fields = try NAChatMessageCodec.encode(message)
        let recordType = Self.recordType(for: message)
        let usesAsset = NAChatMessageCodec.usesAsset(fields)
        var assetURL: URL?
        defer { if let assetURL { Self.removePreparedAsset(assetURL) } }
        if usesAsset {
            guard let secret = await loadAssetSecretProvider()?(), secret.count == 32 else {
                throw DeviceSyncError.underlying(message: "Pairing is required to encrypt this attachment.")
            }
            let box = try AES.GCM.seal(Data(fields.payloadJSON.utf8), using: Self.assetKey(secret),
                authenticating: Self.assetContext(recordName: fields.recordName, direction: fields.direction))
            guard let bytes = box.combined else { throw DeviceSyncError.underlying(message: "Attachment encryption failed.") }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("nativeagent-chat-\(UUID().uuidString).sealed")
            assetURL = url
            try bytes.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
        let preparedAssetURL = assetURL
        try await withDeviceCKOperation("CloudKitDeviceTransport.send", onFailure: accountFailureReporter,
                                        beforeDispatch: beforeDispatch) {
            let ck = CKRecord(
                recordType: recordType,
                recordID: CKRecord.ID(recordName: fields.recordName)
            )
            ck["direction"] = fields.direction as CKRecordValue
            if let s = fields.sessionId { ck["sessionId"] = s as CKRecordValue }
            ck["text"] = fields.text as CKRecordValue
            if let preparedAssetURL { ck["payloadAsset"] = CKAsset(fileURL: preparedAssetURL) }
            if preparedAssetURL == nil { ck["payloadJSON"] = fields.payloadJSON as CKRecordValue }
            ck["createdAt"] = fields.createdAt as CKRecordValue
            ck["senderDevice"] = fields.senderDevice as CKRecordValue
            if let k = fields.kind { ck["kind"] = k as CKRecordValue }
            if let title = fields.notificationTitle {
                ck["notificationTitle"] = title as CKRecordValue
            }
            if let screen = fields.notificationScreen {
                ck["notificationScreen"] = screen as CKRecordValue
            }
            if let eventID = fields.notificationEventID {
                ck["notificationEventId"] = eventID as CKRecordValue
            }

            do { try await self.saveRecord(ck, policy: .ifServerRecordUnchanged) }
            catch let error as DeviceSyncError {
                switch error {
                case .transient, .underlying, .conflict:
                    try await self.reconcileMessage(fields, recordType: recordType, saveError: error)
                default: throw error
                }
            } catch {
                try await self.reconcileMessage(fields, recordType: recordType, saveError: error)
            }
        }
        ringBell(fields.recordName)
    }

    private func reconcileMessage(_ fields: NAChatMessageFields, recordType: String, saveError: Error) async throws {
        let record: CKRecord
        let payload: String
        do {
            record = try await database.record(for: CKRecord.ID(recordName: fields.recordName))
            payload = try Self.payload(in: record, secret: await loadAssetSecretProvider()?())
        } catch {
            throw DeviceSyncSendOutcomeUnknown(message:
                "CloudKit save is unconfirmed (\(saveError.localizedDescription)); "
                    + "the existing record could not be read: \(error.localizedDescription)")
        }
        guard record.recordType == recordType, record["direction"] as? String == fields.direction,
              payload == fields.payloadJSON else { throw DeviceSyncError.conflict }
    }

    private static func removePreparedAsset(_ url: URL) {
        do { try FileManager.default.removeItem(at: url) }
        catch { nativeLog("[ck-device] sealed attachment cleanup failed for \(url.lastPathComponent): \(error)") }
    }

    static func recordType(for message: BridgeMessage) -> String {
        message.metadata?["kind"] == "notification"
            ? NADeviceSyncRecordType.notification
            : NADeviceSyncRecordType.chatMessage
    }


    @discardableResult
    public func observeIncoming(_ onMessage: @escaping @Sendable (BridgeMessage) async -> Bool) async -> Bool {
        setIncomingHandler(onMessage)
        return await ensurePushSubscriptions()
    }

    public func ensurePushSubscriptions() async -> Bool {
        let chatReady: Bool
        do {
            try await subscribeToChatChanges()
            chatReady = true
        } catch {
            devicePushLog.error("""
                Chat subscription failed id=\(DeviceCloudKitSubscriptionID.chat, privacy: .public) \
                role=\(self.role.rawValue, privacy: .public): \
                \(String(describing: error), privacy: .public)
                """)
            chatReady = false
        }
        do {
            try await subscribeToVisibleNotifications()
        } catch {
            devicePushLog.error("""
                Visible notification subscription failed id=\(DeviceCloudKitSubscriptionID.visibleNotifications, privacy: .public) \
                role=\(self.role.rawValue, privacy: .public): \
                \(String(describing: error), privacy: .public)
                """)
        }
        return chatReady
    }

    @discardableResult
    public func drainIncoming(queueIfBusy: Bool = true, recovery: DeviceSyncRecovery = .init()) async -> DeviceSyncDrainResult {
        await drainSerially(viaBell: false, queueIfBusy: queueIfBusy, recovery: recovery)
    }

    @discardableResult
    public func drainBell(queueIfBusy: Bool = true, recovery: DeviceSyncRecovery = .init()) async -> DeviceSyncDrainResult {
        await drainSerially(viaBell: true, queueIfBusy: queueIfBusy, recovery: recovery)
    }

    private func drainSerially(viaBell: Bool, queueIfBusy: Bool, recovery: DeviceSyncRecovery) async -> DeviceSyncDrainResult {
        guard recovery.isActive else { return .skipped(0) }
        guard holdsPairing else { return .skipped(0) }
        guard beginDrainOrCoalesce(queueIfBusy: queueIfBusy) else {
            if !queueIfBusy { return .skipped(0) }
            return .skipped(await drainIncomingControls(recovery: recovery))
        }
        var total = 0
        var outcome: DeviceSyncDrainResult = .skipped(0)
        var fetchError: DeviceSyncError?
        var hasDeferredRecords = false
        var bell = viaBell
        while true {
            let rung = await drainBellBody(recovery: recovery, fallingBackToQuery: bell)
            total += rung.delivery.dispatchedCount
            if case .account? = rung.fetchError { fetchError = rung.fetchError }
            else if fetchError == nil { fetchError = rung.fetchError }
            hasDeferredRecords = hasDeferredRecords || rung.hasDeferredRecords
            if bell {
                outcome = rung.delivery
            } else {
                outcome = await drainIncomingBody(recovery: recovery)
                total += outcome.dispatchedCount
            }
            bell = false
            if endDrainOrContinue(recovery: recovery) { continue }
            break
        }
        if case .failure(.account(let error), _) = outcome { return .failure(.account(error), dispatched: total) }
        if let fetchError { return .failure(fetchError, dispatched: total) }
        if case .failure(let error, _) = outcome { return .failure(error, dispatched: total) }
        if case .success = outcome, !hasDeferredRecords { return .success(total) }
        return .skipped(total)
    }

    private func beginDrainOrCoalesce(queueIfBusy: Bool) -> Bool {
        return state.withLock { state in
            if state.drainInFlight {
                if queueIfBusy { state.drainAgain = true }
                return false
            }
            state.drainInFlight = true
            return true
        }
    }

    private func endDrainOrContinue(recovery: DeviceSyncRecovery) -> Bool {
        return state.withLock { state in
            if state.drainAgain && recovery.isActive { state.drainAgain = false; return true }
            state.drainAgain = false
            state.drainInFlight = false
            return false
        }
    }

    private func drainIncomingBody(recovery: DeviceSyncRecovery) async -> DeviceSyncDrainResult {
        let (handler, since) = loadHandlerAndCursor()
        guard handler != nil else { return .skipped(0) }
        let assetSecret = await loadAssetSecretProvider()?()

        let inbound = role.inboundDirection.rawValue
        let fetched: DeviceCKPullResult
        var earlyDelivery: DeviceSyncDrainResult = .success(0)
        do {
            var records = try await pull(
                recordType: NADeviceSyncRecordType.chatMessage,
                since: since,
                inboundDirection: inbound,
                assetSecret: assetSecret,
                recovery: recovery
            )
            if role == .ios {
                earlyDelivery = await deliverIncoming(records.records, since: since, advanceCursor: false, recovery: recovery)
                let notifications = try await pull(
                    recordType: NADeviceSyncRecordType.notification,
                    since: since,
                    inboundDirection: inbound,
                    assetSecret: assetSecret,
                    recovery: recovery
                )
                records.records = notifications.records
                records.payloadError = records.payloadError ?? notifications.payloadError
            }
            fetched = records
        } catch {
            nativeLog("[ck-device] drainIncoming pull failed: \(error)")
            return .failure(Self.mapError(error), dispatched: earlyDelivery.dispatchedCount)
        }

        let earlyAccepted: Bool = if case .success = earlyDelivery { true } else { false }
        let remainingDelivery = await deliverIncoming(fetched.records, since: since,
            advanceCursor: fetched.payloadError == nil && earlyAccepted, recovery: recovery)
        let dispatched = earlyDelivery.dispatchedCount + remainingDelivery.dispatchedCount
        if case .failure(let error, _) = earlyDelivery { return .failure(error, dispatched: dispatched) }
        if case .failure(let error, _) = remainingDelivery { return .failure(error, dispatched: dispatched) }
        if let error = fetched.payloadError { return .failure(error, dispatched: dispatched) }
        if case .skipped = earlyDelivery { return .skipped(dispatched) }
        if case .skipped = remainingDelivery { return .skipped(dispatched) }
        return .success(dispatched)
    }


    static let bellKey = "chat.bell"
    static let bellCapacity = 32

    private func ringBell(_ recordName: String) {
        state.withLock { state in
            state.bellEntries.removeAll { $0.name == recordName }
            state.bellEntries.append(DeviceBellEntry(name: recordName, sentAt: Date()))
            if state.bellEntries.count > Self.bellCapacity { state.bellEntries.removeFirst(state.bellEntries.count - Self.bellCapacity) }
        }
        Task {
            guard let secret = await self.loadAssetSecretProvider()?(), secret.count == 32 else { return }
            do { try await self.writeStatus(key: Self.bellKey, pairingSecret: secret) { try self.bellValue(secret: secret) } }
            catch { nativeLog("[ck-device] bell after %@ not written: %@", recordName, error.localizedDescription) }
        }
    }

    private func bellValue(secret: Data) throws -> String {
        let entries = state.withLock { $0.bellEntries }
        let list = String(decoding: try JSONEncoder().encode(entries), as: UTF8.self)
        let message = try BridgeMessage.make(sender: role.rawValue, text: list, metadata: ["kind": Self.bellKey]).signed(with: secret)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return String(decoding: try encoder.encode(message), as: UTF8.self)
    }

    private func readBell(secret: Data) async throws -> [DeviceBellEntry]? {
        let peerRole: NADeviceRole = role == .mac ? .ios : .mac
        let recordName = Self.statusRecordName(role: peerRole, key: Self.bellKey, pairingSecret: secret)
        let value = try await withDeviceCKOperation("CloudKitDeviceTransport.readBell", onFailure: accountFailureReporter) {
            () async throws -> String? in
            do {
                let record = try await self.database.record(for: CKRecord.ID(recordName: recordName))
                guard record["key"] as? String == Self.bellKey, record["role"] as? String == peerRole.rawValue else { return nil }
                return record["value"] as? String
            } catch let error as CKError where error.code == .unknownItem {
                return nil
            }
        }
        guard let value else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let message = try? decoder.decode(BridgeMessage.self, from: Data(value.utf8)),
              message.sender == peerRole.rawValue, message.metadata?["kind"] == Self.bellKey,
              message.verifySignature(secret: secret),
              let entries = try? JSONDecoder().decode([DeviceBellEntry].self, from: Data(message.text.utf8)) else {
            nativeLog("[ck-device] the peer's bell does not verify under this pairing; reading by query")
            return nil
        }
        return entries
    }

    private func drainBellBody(recovery: DeviceSyncRecovery, fallingBackToQuery: Bool) async
        -> (delivery: DeviceSyncDrainResult, fetchError: DeviceSyncError?, hasDeferredRecords: Bool) {
        let (handler, since) = loadHandlerAndCursor()
        guard handler != nil else { return (.skipped(0), nil, false) }
        guard let secret = await loadAssetSecretProvider()?(), secret.count == 32 else {
            return (fallingBackToQuery ? await drainIncomingBody(recovery: recovery) : .skipped(0), nil, false)
        }
        let entries: [DeviceBellEntry]?
        do {
            entries = try await readBell(secret: secret)
        } catch {
            nativeLog("[ck-device] drainBell read failed: \(error)")
            return (.failure(Self.mapError(error), dispatched: 0), nil, false)
        }
        guard let entries else {
            return (fallingBackToQuery ? await drainIncomingBody(recovery: recovery) : .skipped(0), nil, false)
        }
        let names = unclaimedRecordNames(entries.map(\.name))
        guard !names.isEmpty else { return (.success(0), nil, false) }
        let fetched: (pull: DeviceCKPullResult, fetchError: DeviceSyncError?, hasDeferredRecords: Bool)
        do {
            fetched = try await fetchListed(names, assetSecret: secret)
        } catch {
            return (.skipped(0), Self.mapError(error), false)
        }
        let delivery = await deliverIncoming(fetched.pull.records, since: since, advanceCursor: false, recovery: recovery)
        if case .failure = delivery { return (delivery, fetched.fetchError, fetched.hasDeferredRecords) }
        if let error = fetched.pull.payloadError {
            return (.failure(error, dispatched: delivery.dispatchedCount), fetched.fetchError, fetched.hasDeferredRecords)
        }
        return (delivery, fetched.fetchError, fetched.hasDeferredRecords)
    }

    private func fetchListed(_ names: [String], assetSecret: Data) async throws
        -> (pull: DeviceCKPullResult, fetchError: DeviceSyncError?, hasDeferredRecords: Bool) {
        try await withDeviceCKOperation("CloudKitDeviceTransport.fetchListed", onFailure: accountFailureReporter) {
            var result = DeviceCKPullResult()
            var fetchError: DeviceSyncError?
            let ids = names.map { CKRecord.ID(recordName: $0) }
            let fetches = try await self.database.records(for: ids)
            var hasDeferredRecords = ids.contains { fetches[$0] == nil }
            for fetch in fetches.values {
                let ck: CKRecord
                do { ck = try fetch.get() }
                catch let error as CKError where error.code == .unknownItem {
                    hasDeferredRecords = true
                    continue
                }
                catch {
                    let failure = Self.mapError(error)
                    if case .account = failure {
                        if case .account? = fetchError { continue }
                        fetchError = failure
                        await self.accountFailureReporter(failure)
                    } else if fetchError == nil {
                        fetchError = failure
                    }
                    continue
                }
                do {
                    let fields = try Self.chatFields(in: ck, assetSecret: assetSecret)
                    result.records.append((fields: fields, modDate: ck.modificationDate))
                } catch {
                    nativeLog("[ck-device] chat payload unavailable for %@: %@", ck.recordID.recordName, error.localizedDescription)
                    result.payloadError = result.payloadError ?? Self.mapError(error)
                }
            }
            return (result, fetchError, hasDeferredRecords)
        }
    }

    func deliverIncoming(_ fetched: [(fields: NAChatMessageFields, modDate: Date?)], since: Date?,
                         advanceCursor: Bool = true, recovery: DeviceSyncRecovery) async -> DeviceSyncDrainResult {
        guard let handler = loadHandlerAndCursor().0 else { return .skipped(0) }
        let inbound = role.inboundDirection.rawValue
        let sorted = Self.orderedIncoming(fetched)

        var decoded: [Int: (id: String, message: Result<BridgeMessage, Error>?)] = [:]
        guard let controls = await deliverControls(sorted, decoded: &decoded, recovery: recovery) else { return .skipped(0) }
        var dispatched = controls
        var cursorAdvance: Date? = nil
        var halted = false
        var failure: DeviceSyncError?
        for (index, item) in sorted.enumerated() {
            if isControlDrainInFlight() { halted = true; break }
            if !recovery.isActive { halted = true; break }
            if halted && role != .ios { break }
            let m = item.modDate
            guard item.fields.direction == inbound else {
                if !halted, let m { cursorAdvance = m }
                continue
            }
            let id = decoded[index]?.id ?? Self.deliveryClaimKey(item.fields)
            guard let claimed = claimForSerialDrain(id) else { halted = true; break }
            guard claimed else {
                if !halted, let m { cursorAdvance = m }
                continue
            }
            let message: BridgeMessage
            do {
                message = try (decoded[index]?.message ?? Result { try NAChatMessageCodec.decode(item.fields) }).get()
            } catch {
                nativeLog("[ck-device] unreadable record \(id) remains pending: \(error)")
                releaseClaim(id)
                halted = true
                if failure == nil { failure = Self.mapError(error) }
                continue
            }
            if await handler(message) {
                dispatched += 1
                recovery.didApplyData?()
                if !halted, let m { cursorAdvance = m }
            } else {
                releaseClaim(id)
                halted = true
            }
        }
        if isControlDrainInFlight() { halted = true }
        if advanceCursor, let nextCursor = Self.nextPullCursor(previousCursor: since, safeRecordDate: cursorAdvance) {
            await setLastPullDate(
                nextCursor,
                persistImmediately: cursorAdvance != nil || halted
            )
        }
        if let failure { return .failure(failure, dispatched: dispatched) }
        return halted ? .skipped(dispatched) : .success(dispatched)
    }

    private static func orderedIncoming(_ records: [(fields: NAChatMessageFields, modDate: Date?)]) -> [(fields: NAChatMessageFields, modDate: Date?)] {
        records.sorted { a, b in
            let am = a.modDate ?? .distantPast, bm = b.modDate ?? .distantPast
            if am != bm { return am < bm }
            if a.fields.createdAt != b.fields.createdAt { return a.fields.createdAt < b.fields.createdAt }
            return a.fields.recordName < b.fields.recordName
        }
    }

    public func setControlAdmission(_ admission: @escaping @Sendable (BridgeMessage) async -> Bool) {
        state.withLock { state in
            state.controlAdmission = admission
        }
    }

    @discardableResult
    public func drainIncomingControls(recovery: DeviceSyncRecovery = .init()) async -> Int {
        guard role == .mac, recovery.isActive, holdsPairing,
              loadControlAdmission() != nil, beginControlDrain() else { return 0 }
        defer { endControlDrain() }
        let (_, since) = loadHandlerAndCursor()
        let assetSecret = await loadAssetSecretProvider()?()
        var delivered = 0
        if let assetSecret, assetSecret.count == 32 {
            do {
                if let entries = try await readBell(secret: assetSecret) {
                    let names = unclaimedRecordNames(entries.map(\.name))
                    if !names.isEmpty {
                        let listed = try await fetchListed(names, assetSecret: assetSecret)
                        var decoded: [Int: (id: String, message: Result<BridgeMessage, Error>?)] = [:]
                        delivered = await deliverAdmittedControls(Self.orderedIncoming(listed.pull.records), decoded: &decoded, recovery: recovery)
                        if let error = listed.fetchError { nativeLog("[ck-device] concurrent bell fetch failed: \(error)") }
                    }
                }
            } catch {
                nativeLog("[ck-device] concurrent bell read failed: \(error)")
            }
        }
        do {
            let records = try await pull(recordType: NADeviceSyncRecordType.chatMessage,
                                         since: since, inboundDirection: role.inboundDirection.rawValue,
                                         assetSecret: assetSecret, recovery: recovery)
            if let error = records.payloadError { nativeLog("[ck-device] concurrent receive payload failed: %@", error.localizedDescription) }
            var decoded: [Int: (id: String, message: Result<BridgeMessage, Error>?)] = [:]
            return delivered + (await deliverAdmittedControls(Self.orderedIncoming(records.records), decoded: &decoded, recovery: recovery))
        } catch {
            nativeLog("[ck-device] concurrent receive pull failed: \(error)")
            return delivered
        }
    }

    private func isControlDrainInFlight() -> Bool {
        return state.withLock { $0.controlDrainInFlight }
    }

    private func beginControlDrain() -> Bool {
        return state.withLock { state in
            guard !state.controlDrainInFlight else { return false }
            state.controlDrainInFlight = true
            return true
        }
    }

    private func endControlDrain() {
        state.withLock { state in
            state.controlDrainInFlight = false
        }
    }

    private func loadControlAdmission() -> (@Sendable (BridgeMessage) async -> Bool)? {
        return state.withLock { $0.controlAdmission }
    }

    func deliverControls(_ records: [(fields: NAChatMessageFields, modDate: Date?)],
                         decoded: inout [Int: (id: String, message: Result<BridgeMessage, Error>?)], recovery: DeviceSyncRecovery) async -> Int? {
        guard role == .mac, loadControlAdmission() != nil else { return 0 }
        guard beginControlDrain() else { return nil }
        defer { endControlDrain() }
        return await deliverAdmittedControls(records, decoded: &decoded, recovery: recovery)
    }

    private func deliverAdmittedControls(_ records: [(fields: NAChatMessageFields, modDate: Date?)],
                                         decoded: inout [Int: (id: String, message: Result<BridgeMessage, Error>?)],
                                             recovery: DeviceSyncRecovery) async -> Int {
        guard let admission = loadControlAdmission(),
              let handler = loadHandlerAndCursor().0 else { return 0 }
        var delivered = 0
        for (index, record) in records.enumerated() {
            guard recovery.isActive else { break }
            guard record.fields.direction == role.inboundDirection.rawValue else { continue }
            let id = Self.deliveryClaimKey(record.fields)
            let message = isSeen(id) ? nil : Result { try NAChatMessageCodec.decode(record.fields) }
            decoded[index] = (id, message)
            guard let result = message else { continue }
            let admitted: BridgeMessage
            do { admitted = try result.get() }
            catch {
                nativeLog("[ck-device] unreadable control record \(id) remains pending: \(error)")
                continue
            }
            guard await admission(admitted), claimIfUnseen(id) else { continue }
            if await handler(admitted) {
                delivered += 1
                recovery.didApplyData?()
            } else {
                releaseClaim(id)
            }
        }
        return delivered
    }

    public static let pullOverlap: TimeInterval = 30

    static func nextPullCursor(previousCursor: Date?, safeRecordDate: Date?) -> Date? {
        guard let safeRecordDate else { return previousCursor }
        let candidate = safeRecordDate.addingTimeInterval(-pullOverlap)
        guard let previousCursor else { return candidate }
        return max(previousCursor, candidate)
    }
}
