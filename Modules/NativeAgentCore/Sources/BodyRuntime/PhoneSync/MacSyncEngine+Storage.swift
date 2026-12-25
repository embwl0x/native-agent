import Foundation
import PersistenceCore
import Darwin
import NativeAgentShared
import NativeAgentCore
import MindCore
import CommonCrypto
import AppKit
// Blueprint: | `MacSyncEngine+Storage.swift` | `MacSyncEngine`, `DeviceSyncStorage`; Checked replay/digest and ledger storage. |

extension MacSyncEngine {
    func recordProcessed(_ msgId: String) {
        guard processedMsgIds.insert(msgId).inserted else { return }
        processedMsgIdsOrdered.append(msgId)
        while processedMsgIdsOrdered.count > processedIdsCap {
            let oldest = processedMsgIdsOrdered.removeFirst()
            processedMsgIds.remove(oldest)
        }
    }

    nonisolated private static func snapshotDigestsURL(dataRoot: URL) -> URL {
        let dir = dataRoot
            .appendingPathComponent("icloud", isDirectory: true)
        return dir.appendingPathComponent("snapshot_digests.json")
    }

    func restoreState(generation: UInt64) async -> Bool {
        let dataRoot = sync.dataRoot
        let inMemory = processedMsgIdsOrdered, startingIDs = processedMsgIds
        let inMemoryDigests = snapshotFileDigests
        let retiringWriter = snapshotWriteInFlight || workActivityPublicationTask != nil
        let cap = processedIdsCap
        let restored = await sync.storage.perform {
            let processed = Self.restoreProcessedIds(dataRoot: dataRoot, inMemory: inMemory)
            let digests: [String: SnapshotFileDigest]
            var digestFailure: String?
            do {
                let data = try Data(contentsOf: Self.snapshotDigestsURL(dataRoot: dataRoot))
                digests = try JSONDecoder().decode([String: SnapshotFileDigest].self, from: data)
            } catch {
                digests = [:]
                if !Self.isNoSuchFileError(error) {
                    digestFailure = """
                        Snapshot digest cache is unavailable (\(error.localizedDescription)); preserve icloud/snapshot_digests.json and repair its read \
                        before restarting phone sync.
                        """
                    nativeLog("[MacSyncEngine] %@", digestFailure ?? "")
                }
            }
            return (processed, digests, digestFailure)
        }
        guard generation == snapshotLifecycleGeneration, !Task.isCancelled else { return false }
        let completed = processedMsgIds.subtracting(startingIDs)
        var ids = restored.0.ids
        if !completed.isEmpty {
            let added = completed.subtracting(ids)
            ids.append(contentsOf: processedMsgIdsOrdered.filter { added.contains($0) })
        }
        processedMsgIdsOrdered = Self.cappedPreservingMarkers(
            ids, cap: cap, markerIds: restored.0.markerIds.union(completed))
        processedMsgIds = Set(processedMsgIdsOrdered)
        if let message = restored.0.message { syncError = message }
        if restored.0.unreadable { return false }
        if let message = restored.2 {
            syncError = message
            return false
        }
        if !retiringWriter, snapshotFileDigests == inMemoryDigests { snapshotFileDigests = restored.1 }
        return true
    }

    nonisolated static func cappedPreservingMarkers(
        _ ids: [String], cap: Int, markerIds: Set<String>
    ) -> [String] {
        guard ids.count > cap else { return ids }
        var overflow = ids.count - cap
        var trimmed: [String] = []
        trimmed.reserveCapacity(cap)
        for id in ids {
            if overflow > 0, !markerIds.contains(id) {
                overflow -= 1
                continue
            }
            trimmed.append(id)
        }
        return trimmed
    }

    nonisolated static func restoreProcessedIds(
        dataRoot: URL,
        inMemory: [String]
    ) -> (ids: [String], unreadable: Bool, message: String?, markerIds: Set<String>) {
        var messages: [String] = []
        let markers: [String]
        do { markers = try ICloudSyncStatePaths.completedUnarchivedMsgIds(dataRoot: dataRoot) }
        catch {
            let message = """
                Completed iPhone command evidence could not be read (\(error.localizedDescription)). Command admission is paused; restore access to \
                icloud/completed-unarchived and reconnect the phone.
                """
            nativeLog("[MacSyncEngine] %@", message)
            return (inMemory, true, message, [])
        }
        if !markers.isEmpty {
            messages.append(
                "\(markers.count) iPhone command(s) completed but could not be filed; they will not be run again."
            )
            nativeLog("[MacSyncEngine] loaded %d completed-but-unarchived marker(s): %@",
                  markers.count, markers.joined(separator: ", "))
        }

        let url = ICloudSyncStatePaths.processedIds(dataRoot: dataRoot)
        var stored: [String] = []
        var unreadable = false
        do {
            stored = try JSONDecoder().decode([String].self, from: Data(contentsOf: url))
        } catch where isNoSuchFileError(error) {
        } catch {
            unreadable = true
            messages.append("I paused iPhone commands because I couldn’t read processed_ids.json (\(error.localizedDescription)).")
            let backup = ICloudSyncStatePaths.processedIdsCorruptBackup(dataRoot: dataRoot)
            do { try FileManager.default.copyItem(at: url, to: backup) }
            catch CocoaError.fileWriteFileExists {}
            catch { messages.append("I couldn’t save a separate copy (\(error.localizedDescription)).") }
            nativeLog("[MacSyncEngine] %@", messages.joined(separator: " "))
        }
        var seen = Set<String>()
        let ids = (stored + inMemory + markers).filter { seen.insert($0).inserted }
        return (ids, unreadable, messages.isEmpty ? nil : messages.joined(separator: " "), Set(markers))
    }

    @discardableResult
    func saveProcessedIds() async -> Bool {
        let ids = processedMsgIdsOrdered
        let root = sync.dataRoot
        return await sync.storage.perform { Self.persistProcessedIds(ids, dataRoot: root) }
    }

    nonisolated static func persistProcessedIds(_ ids: [String], dataRoot: URL) -> Bool {
        let url = ICloudSyncStatePaths.processedIds(dataRoot: dataRoot)
        do {
            let data = try JSONEncoder().encode(ids)
            try DurableFiles.writeDataAtomicDurable(data, to: url)
            return true
        } catch {
            nativeLog("[MacSyncEngine] processed_ids.json save FAILED: %@", error.localizedDescription)
            return false
        }
    }

    @discardableResult
    nonisolated static func writeCompletedUnarchivedMarker(
        dataRoot: URL,
        msgId: String,
        reason: String
    ) -> Bool {
        let url = ICloudSyncStatePaths.completedUnarchivedMarker(dataRoot: dataRoot, msgId: msgId)
        let payload: [String: String] = [
            "msgId": msgId,
            "completedAt": NativeTimestampFormat.plainZulu(Date()),
            "reason": reason,
        ]
        do {
            let data = try JSONEncoder().encode(payload)
            try DurableFiles.writeDataAtomicDurable(data, to: url)
            return true
        } catch {
            nativeLog("[MacSyncEngine] could not write completed-unarchived marker for %@: %@",
                  msgId, error.localizedDescription)
            return false
        }
    }

    struct CompletionCommit: Sendable {
        var clean: Bool
        var syncError: String?
    }

    nonisolated static func commitCompletionBookkeeping(
        dataRoot: URL,
        msgId: String,
        processedSaved: Bool
    ) -> CompletionCommit {
        guard !processedSaved else {
            clearCompletedUnarchivedMarker(dataRoot: dataRoot, msgId: msgId)
            return CompletionCommit(clean: true, syncError: nil)
        }
        let reason = "processed-id list could not be saved"
        let marked = writeCompletedUnarchivedMarker(dataRoot: dataRoot, msgId: msgId, reason: reason)
        let message = marked
            ? "Command \(msgId) finished but its completion record could not be filed (\(reason)). It is marked completed and will not run again."
            : """
                Command \(msgId) finished but NEITHER its completion record NOR the fallback marker could be written (\(reason)). It could run again on \
                restart — free disk space and check iCloud permissions.
                """
        nativeLog("MacSyncEngine.commitCompletionBookkeeping: %@", message)
        return CompletionCommit(clean: false, syncError: message)
    }

    nonisolated static func clearCompletedUnarchivedMarker(dataRoot: URL, msgId: String) {
        let url = ICloudSyncStatePaths.completedUnarchivedMarker(dataRoot: dataRoot, msgId: msgId)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    func saveSnapshotDigests() async {
        let url = Self.snapshotDigestsURL(dataRoot: sync.dataRoot)
        let digests = snapshotFileDigests
        await sync.storage.perform {
            do {
                let encoder = JSONEncoder()
                encoder.outputFormatting = .sortedKeys
                let data = try encoder.encode(digests)
                do {
                    if try Data(contentsOf: url) == data { return }
                } catch {
                    if !Self.isNoSuchFileError(error) { throw error }
                }
                try DurableFiles.writeDataAtomicDurable(data, to: url)
            } catch { nativeLog("[MacSyncEngine] could not save snapshot digests: %@", error.localizedDescription) }
        }
    }

    private enum InboxTransactionState: String, Sendable {
        case received
        case running
        case completed
        case failed
        case orphaned
        case pendingApproval = "pending_approval"
        case outcomeUnknown = "outcome_unknown"
        case responseWriteFailed = "response_write_failed"
        case completedUnarchived = "completed_unarchived"
        case unknown
    }

    enum InboxTransactionLookup: Sendable {
        case absent
        case unreadable
        case present(ICloudTransactionRecord)
    }

    func readTransaction(id: String) async -> InboxTransactionLookup {
        guard InboxActionFileBoundary.isCanonicalUUID(id) else { return .unreadable }
        return await sync.storage.perform {
            do { return try Self.savedAct(id).map(InboxTransactionLookup.present) ?? .absent }
            catch {
                nativeLog("[MacSyncEngine] Phone action %@ could not be read: %@", id, error.localizedDescription)
                return .unreadable
            }
        }
    }

    private nonisolated static func savedAct(_ id: String) throws -> ICloudTransactionRecord? {
        guard let row = try Asked.at(PersistenceCore.defaultDataRoot()).row(.act, id.uppercased()) else { return nil }
        var record: ICloudTransactionRecord = try Asked.value(row.facts)
        if let answer = row.answer, !answer.isEmpty { record.response = try Asked.value(answer) }
        guard isReadableInboxRecord(record, transactionID: id) else { throw CocoaError(.fileReadCorruptFile) }
        return record
    }

    private nonisolated static func kept(_ record: ICloudTransactionRecord) throws -> Asked.Kept {
        var facts = record
        facts.response = nil
        return Asked.Kept(key: record.id.uppercased(), digest: record.actionDigest, state: record.state,
                          at: NativeTimestampFormat.parseISO8601FractionalFirst(record.updatedAt) ?? Date(), ages: record.response != nil,
                          facts: try Asked.text(facts), answer: try record.response.map { try Asked.text($0) })
    }

    nonisolated static func earlierAct(_ name: String, _ bytes: Data) throws -> Asked.Kept {
        let record = try JSONDecoder().decode(ICloudTransactionRecord.self, from: bytes)
        guard record.id.uppercased() == name.uppercased(), isReadableInboxRecord(record, transactionID: record.id) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try kept(record)
    }

    nonisolated static func inboxActionDigest(envelope: Data) -> String? {
        guard let canonical = try? BridgeMessage.innerActionCanonicalBody(envelope) else { return nil }
        return MacSyncSnapshotIntegrity.digest(canonical)
    }

    private nonisolated static func isReadableInboxRecord(_ record: ICloudTransactionRecord, transactionID: String) -> Bool {
        guard InboxActionFileBoundary.isCanonicalUUID(transactionID),
              record.id == transactionID, record.direction == "ios_to_mac",
              InboxTransactionState(rawValue: record.state) != nil,
              let msgId = record.msgId, InboxActionFileBoundary.isCanonicalUUID(msgId),
              let digest = record.actionDigest, digest.utf8.count == 64,
              digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return false }
        return true
    }

    static func inboxLedgerRow(
        _ record: ICloudTransactionRecord,
        matchesMsgId msgId: String,
        digest: String?,
        action: String
    ) -> Bool {
        guard let digest, !digest.isEmpty else { return false }
        return record.msgId == msgId && record.actionDigest == digest && record.action == action
    }

    nonisolated static func inboxActionDidExecute(_ state: String) -> Bool {
        InboxTransactionState(rawValue: state) != .received
    }

    @discardableResult
    func writeTransaction(
        id: String,
        action: String,
        state: String,
        attempts: Int = 0,
        error: String? = nil,
        response: [String: String]? = nil,
        msgId: String? = nil,
        actionDigest: String? = nil,
        onlyFrom: String? = nil
    ) async -> Bool {
        let now = NativeTimestampFormat.plainZulu(Date())
        return await sync.storage.perform {
            do {
                let existing = try Self.savedAct(id)
                guard onlyFrom == nil || onlyFrom == existing?.state else { return false }
                if let existing {
                    if state == "running", Self.inboxActionDidExecute(existing.state) { return false }
                    guard existing.action == action,
                          msgId == nil || msgId == existing.msgId,
                          actionDigest == nil || actionDigest == existing.actionDigest else {
                        nativeLog("[MacSyncEngine] Ledger binding collision for %@; existing evidence left intact", id)
                        return false
                    }
                }
                let record = ICloudTransactionRecord(
                    id: id,
                    direction: "ios_to_mac",
                    action: action,
                    state: state,
                    createdAt: existing?.createdAt ?? now,
                    updatedAt: now,
                    attempts: max(attempts, existing?.attempts ?? 0),
                    lastError: error ?? existing?.lastError,
                    response: response ?? existing?.response,
                    msgId: msgId ?? existing?.msgId,
                    actionDigest: actionDigest ?? existing?.actionDigest
                )
                guard Self.isReadableInboxRecord(record, transactionID: id) else { throw CocoaError(.fileWriteUnknown) }
                try Asked.at(PersistenceCore.defaultDataRoot()).save(.act, Self.kept(record))
                return true
            } catch {
                nativeLog("[MacSyncEngine] Phone action %@ could not be saved as %@: %@", id, state, error.localizedDescription)
                return false
            }
        }
    }

    public nonisolated static func isNoSuchFileError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain,
           nsError.code == NSFileReadNoSuchFileError || nsError.code == NSFileNoSuchFileError {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain, nsError.code == Int(ENOENT) {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isNoSuchFileError(underlying)
        }
        return false
    }

    nonisolated static func coordinatedWriteReturningError(data: Data, to url: URL) -> String? {
        var writeError: String?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordError: NSError?
        coordinator.coordinate(writingItemAt: url, options: [.forReplacing], error: &coordError) { writeURL in
            do {
                try DurableFiles.atomicWrite(data, to: writeURL)
            } catch {
                writeError = error.localizedDescription
            }
        }
        if writeError == nil, let coordError {
            writeError = coordError.localizedDescription
        }
        if let writeError { nativeLog("[MacSyncEngine] coordinated write failed for %@: %@", url.lastPathComponent, writeError) }
        return writeError
    }

}
