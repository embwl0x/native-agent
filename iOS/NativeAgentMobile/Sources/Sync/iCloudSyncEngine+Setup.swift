import Foundation
import SwiftUI
import NativeAgentShared
// Blueprint: | `iCloudSyncEngine+Setup.swift` | Paired snapshot directories, observers and delivery setup |

extension iCloudSyncEngine {
    private nonisolated static func writeWorkOverviewCache(_ data: Data, to url: URL) throws -> WorkOverview? {
        let incoming = try JSONDecoder().decode(WorkOverview.self, from: data)
        guard let incomingDate = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(incoming.capturedAt) else {
            throw DeviceSyncError.underlying(message: "invalid work overview state-change time")
        }
        if FileManager.default.fileExists(atPath: url.path) {
            let currentData = try VolumeIO.contents(of: url)
            do {
                let current = try JSONDecoder().decode(WorkOverview.self, from: currentData)
                guard let currentDate = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(current.capturedAt) else {
                    throw DeviceSyncError.underlying(message: "invalid cached overview state-change time")
                }
                if incomingDate <= currentDate {
                    if incomingDate < currentDate {
                        NSLog("[iCloudSync] work overview cache refused older capturedAt=%@ current=%@", incoming.capturedAt, current.capturedAt)
                    }
                    return incoming == current ? incoming : nil
                }
            } catch {
                try currentData.write(to: url.appendingPathExtension("unavailable"), options: .atomic)
                NSLog("[iCloudSync] repairing unreadable overview cache from Mac publication: %@", error.localizedDescription)
            }
        }
        try data.write(to: url, options: .atomic)
        NSLog("[iCloudSync] work overview cache wrote capturedAt=%@", incoming.capturedAt)
        return incoming
    }

    static var ephemeralRetentionSeconds: TimeInterval { 14 * 24 * 60 * 60 }
    static var ephemeralPruneIntervalSeconds: TimeInterval { 24 * 60 * 60 }
    static var ephemeralPruneStampKey: String { "NativeAgentMobile.ephemeralPrunedAt" }

    func pruneEphemeralDirectoriesIfDue() {
        let defaults = UserDefaults.standard
        let now = Date().timeIntervalSince1970
        let last = defaults.double(forKey: Self.ephemeralPruneStampKey)
        guard last <= 0 || now - last >= Self.ephemeralPruneIntervalSeconds else { return }
        let responses = responsesDir
        let transactions = transactionDir
        guard responses != nil || transactions != nil else { return }
        defaults.set(now, forKey: Self.ephemeralPruneStampKey)
        let cutoff = Date(timeIntervalSince1970: now - Self.ephemeralRetentionSeconds)
        Task.detached(priority: .utility) {
            let result = await VolumeIO.result {
                var terminalTransactions: [URL] = []
                var consumedResponseIDs = Set<String>()
                if let transactions {
                    for file in try Self.prunableFiles(in: transactions) {
                        let data = try VolumeIO.contents(of: file)
                        let record = try JSONDecoder().decode(ICloudTransactionRecord.self, from: data)
                        guard Self.isTerminalTransactionState(record.state),
                              let receipt = record.response, let messageID = record.msgId,
                              receipt["msgId"] == messageID, receipt["transactionId"] == record.id,
                              receipt["action"] == record.action,
                              InboxAction.responseTransactionState(receipt) == record.state else { continue }
                        terminalTransactions.append(file)
                        consumedResponseIDs.insert(messageID)
                    }
                }
                if let responses {
                    for file in try Self.prunableFiles(in: responses) {
                        let id = file.deletingPathExtension().lastPathComponent
                        guard consumedResponseIDs.contains(id) else { continue }
                        try Self.removeIfUnchanged(file, olderThan: cutoff)
                    }
                }
                for file in terminalTransactions {
                    let record = try JSONDecoder().decode(ICloudTransactionRecord.self, from: VolumeIO.contents(of: file))
                    guard let messageID = record.msgId else { continue }
                    if let responses,
                       try Self.readActionMailboxFile(at: responses.appendingPathComponent("\(messageID).json")) != nil {
                        continue
                    }
                    try Self.removeIfUnchanged(file, olderThan: cutoff)
                }
            }
            if case .failure(let error) = result {
                NSLog("[iCloudSync] ledger retention did not finish: %@; unreadable evidence cannot authorize response deletion", error.localizedDescription)
                await MainActor.run {
                    self.syncError = "Action mailbox retention did not finish: \(error.localizedDescription). Unconsumed response evidence was retained."
                }
            }
        }
    }

    private nonisolated static func prunableFiles(in directory: URL) throws -> [URL] {
        let files = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        return try files.filter { url in
            try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory != true
        }
    }

    nonisolated static func isTerminalTransactionState(_ state: String) -> Bool {
        ["completed", "failed", "send_failed", "cancelled", "orphaned"]
            .contains(state.lowercased())
    }

    private nonisolated static func removeIfUnchanged(_ url: URL, olderThan cutoff: Date) throws {
        let before = try Self.fileIdentity(url)
        guard
              before.modified < cutoff,
              try Self.fileIdentity(url) == before else { return }
        try FileManager.default.removeItem(at: url)
    }

    private struct EphemeralFileIdentity: Equatable {
        let inode: UInt64
        let modified: Date
        let size: Int64
    }

    private nonisolated static func fileIdentity(_ url: URL) throws -> EphemeralFileIdentity {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value,
              let modified = attributes[.modificationDate] as? Date,
              let size = (attributes[.size] as? NSNumber)?.int64Value else {
            throw SyncError.persistence("Mailbox retention could not identify \(url.lastPathComponent); its evidence was retained.")
        }
        return EphemeralFileIdentity(inode: inode, modified: modified, size: size)
    }

    func connectionRepairMailboxes() -> (transactions: URL?, responses: URL?) {
        let root = cloudKitCacheRoot()
        let cachedTransactions = root.appendingPathComponent("transactions", isDirectory: true)
        let cachedResponses = root.appendingPathComponent("responses", isDirectory: true)
        return (
            transactionDir ?? (FileManager.default.fileExists(atPath: cachedTransactions.path) ? cachedTransactions : nil),
            responsesDir ?? (FileManager.default.fileExists(atPath: cachedResponses.path) ? cachedResponses : nil)
        )
    }

    func tearDown() {
        ActionResponseWaiters.shared.close()
        lifecycleGeneration &+= 1
        availableSettingsFields = []
        workOverview = nil
        snapshotDir = nil
        helpersSnapshot = nil
        mailboxOpening?.cancel()
        mailboxOpening = nil
        responsesDir = nil
        transactionDir = nil
        refreshInFlight = false
        refreshQueued = false
        cloudKitCatchUpIncomplete = false
        cloudKitCatchUpFailure = nil
        syncError = nil
    }

    func openMailbox() async throws {
        if responsesDir != nil, transactionDir != nil { return }
        if let mailboxOpening { return try await mailboxOpening.value }
        let root = cloudKitCacheRoot()
        let responses = root.appendingPathComponent("responses", isDirectory: true)
        let transactions = root.appendingPathComponent("transactions", isDirectory: true)
        let task = Task {
            defer { if !Task.isCancelled { mailboxOpening = nil } }
            try await VolumeIO.run {
                for directory in [responses, transactions] {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                }
            }
            try Task.checkCancellation()
            responsesDir = responses
            transactionDir = transactions
            pruneEphemeralDirectoriesIfDue()
            await settleUnobservedActionResponses()
        }
        mailboxOpening = task
        try await task.value
    }

    func resumeStorage(snapshots: Bool = true) async {
        guard iCloudBridge.shared.usesCloudKitDeviceTransport else { return }
        do { try await openMailbox() }
        catch is CancellationError { return }
        catch { syncError = error.localizedDescription }
        if snapshots, snapshotDir == nil, !Task.isCancelled { await enableCloudKitSnapshotCache() }
    }

    private func enableCloudKitSnapshotCache() async {
        let snapshots = cloudKitSnapshotCacheDirectory(pairing: pairingStore?.iCloudPairingSecret)
        let generation = lifecycleGeneration
        do {
            try await VolumeIO.run {
                try FileManager.default.createDirectory(at: snapshots, withIntermediateDirectories: true)
                for name in NAMobileSnapshotGroup.retiredFilenames { try? FileManager.default.removeItem(at: snapshots.appendingPathComponent(name)) }
            }
        } catch { syncError = error.localizedDescription; return }
        guard generation == lifecycleGeneration, snapshotDir == nil else { return }
        snapshotDir = snapshots
        async let desk = refreshDeskSnapshot(loadingCache: true)
        _ = await refreshSnapshotGroup(.core)
        _ = await desk
    }

    @discardableResult
    func applyCloudKitSnapshotStatus(
        _ value: String,
        group: NAMobileSnapshotGroup,
        originatingPairing: Data,
        writtenAt: Date? = nil,
        recovery: DeviceSyncRecovery = .init()
    ) async -> Bool {
        let generation = lifecycleGeneration
        let deliveryPairing = originatingPairing
        guard deliveryPairing.count == 32,
              deliveryPairing == pairingStore?.iCloudPairingSecret else { return false }
        do {
            let directory = cloudKitSnapshotCacheDirectory(pairing: deliveryPairing)
            let (deliveredOverview, includesInboxData) = try await VolumeIO.run { () throws -> (WorkOverview?, Bool) in
                let files = try NAMobileSnapshotStatusCodec.decode(
                    value,
                    expectedGroup: group
                )
                guard group != .catalog || files["tools_snapshot.json"] != nil else {
                    throw SyncError.persistence("The received catalog is missing tools_snapshot.json.")
                }
                let fm = FileManager.default
                try fm.createDirectory(at: directory, withIntermediateDirectories: true)
                var overview: WorkOverview?
                for (filename, data) in files where filename != "skills_snapshot.json" {
                    if filename == "work_overview.json" {
                        overview = try Self.writeWorkOverviewCache(data, to: directory.appendingPathComponent(filename))
                        continue
                    }
                    let file = directory.appendingPathComponent(filename)
                    do {
                        if try VolumeIO.contents(of: file) == data { continue }
                    } catch {
                        let failure = error as NSError
                        if failure.domain != NSCocoaErrorDomain
                            || (failure.code != NSFileNoSuchFileError && failure.code != NSFileReadNoSuchFileError) {
                            throw error
                        }
                    }
                    try data.write(to: file, options: .atomic)
                }
                let includesInboxData = (group != .core || (files["approvals.json"] != nil && files["snapshot_staleness.json"] != nil))
                    && (group != .activity || files["inbox.json"] != nil)
                return (overview, includesInboxData)
            }
            guard deliveryPairing == pairingStore?.iCloudPairingSecret else { return false }
            guard generation == lifecycleGeneration else { return false }
            snapshotDir = directory
            let refreshed = await refreshSnapshotGroup(group, recovery: recovery) && includesInboxData
            guard deliveryPairing == pairingStore?.iCloudPairingSecret else { return false }
            guard generation == lifecycleGeneration else { return false }
            if refreshed {
                if let writtenAt {
                    iCloudBridge.shared.recordMacConfirmation(at: writtenAt)
                }
                if group != .desk || (deliveredOverview != nil && deliveredOverview == workOverview) {
                    noteTransportDelivery(groups: [group])
                }
                noteRefreshSucceeded()
            }
            return refreshed
        } catch {
            guard generation == lifecycleGeneration else { return false }
            NSLog("[iCloudSyncEngine] %@ snapshot failed: %@", group.rawValue, error.localizedDescription)
            syncError = "Mac updates could not be received. The last received data is still available. Open Connection in Settings to check the Mac link."
            return false
        }
    }

    func cloudKitSnapshotCacheDirectory(pairing secret: Data?) -> URL {
        Self.cachedSnapshotDirectory(
            in: cloudKitCacheRoot().appendingPathComponent("snapshots", isDirectory: true),
            pairing: secret
        )
    }

    private func cloudKitCacheRoot() -> URL {
        let root = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        return root
            .appendingPathComponent("NativeAgentMobile", isDirectory: true)
            .appendingPathComponent("CloudKitContinuity", isDirectory: true)
    }

    @discardableResult
    func refreshSnapshotGroup(_ group: NAMobileSnapshotGroup, recovery: DeviceSyncRecovery = .init()) async -> Bool {
        let readStaleness = await refreshSnapshotStaleness()
        switch group {
        case .core:
            return await refreshLightweightSnapshots() && readStaleness
        case .catalog:
            return await refreshCatalogSnapshot()
        case .desk:
            return await refreshDeskSnapshot()
        case .activity:
            return await refreshActivitySnapshot(recovery: recovery)
        case .work:
            return await refreshWorkActivitySnapshot()
        case .advanced:
            let summaries = await refreshTurnSummariesSnapshot()
            let runs = await refreshRunsSnapshot()
            let helpers = await refreshHelpersSnapshot()
            let graph = await refreshKnowledgeGraphSnapshot()
            return summaries && runs && helpers && graph
        }
    }

}
