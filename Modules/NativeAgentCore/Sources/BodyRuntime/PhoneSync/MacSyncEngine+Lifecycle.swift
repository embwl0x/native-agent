import SenseCore
import PersistenceCore
import Foundation
import NativeAgentShared
import NativeAgentCore
import MindCore
import CommonCrypto
import CryptoKit
import AppKit
// Blueprint: | `MacSyncEngine+Lifecycle.swift` | `MacSyncEngine`, `start`, `stop`; Local CloudKit projection roots; one snapshot lifecycle. |

extension MacSyncEngine {
    public func repairPhoneSync() async -> String {
        guard isActive, snapshotDir != nil else {
            return "Phone sync is not active; no snapshot or presence was published."
        }
        let generation = snapshotLifecycleGeneration
        let queued = snapshotWriteInFlight
        await sync.bridge.repairReceive()
        await writeSnapshots(forceHeavy: true, republish: true, includeChatTranscripts: true)
        guard !queued else {
            return "Phone snapshot rebuild was queued behind the active writer; recovery is not verified."
        }
        guard generation == snapshotLifecycleGeneration, isActive else {
            return "Phone sync changed while rebuilding snapshots; recovery is not verified."
        }
        let presence = await sync.bridge.publishMacPresence()
        guard generation == snapshotLifecycleGeneration, isActive else {
            return "Phone snapshot transport is unavailable or changed during publication; recovery is not verified."
        }
        let presenceSummary: String
        switch presence {
        case .published: presenceSummary = "CloudKit accepted Mac presence."
        case .ineligible: presenceSummary = "Mac presence is not eligible for this phone."
        case .failed: presenceSummary = "Mac presence publication is incomplete."
        }
        return ([presenceSummary]
            + (syncError.map { [$0] } ?? [])
            + ["Snapshot publication was attempted; the phone's receipt is not confirmed. Doctor must verify the failed postcondition."])
            .joined(separator: " ")
    }

    func republishPhonePages() async {
        guard isActive else { return }
        let generation = snapshotLifecycleGeneration
        await writeSnapshots(forceHeavy: true, republish: true)
        guard generation == snapshotLifecycleGeneration, isActive else { return }
        if case .published = await sync.bridge.publishMacPresence() {
            OrganPulse.record("presence_beat", .worked, cadence: NAMacPresence.beat)
        }
    }


    @discardableResult
    func start() async -> String? {
        guard !Task.isCancelled else { return nil }
        let docsURL = PersistenceCore.defaultDataRoot()
            .appendingPathComponent("mobile_snapshot_cache", isDirectory: true)
        if isActive, activeDocsURL == docsURL {
            return nil
        }
        if isActive {
            stop()
        }
        snapshotLifecycleGeneration &+= 1
        let generation = snapshotLifecycleGeneration
        activeDocsURL = docsURL
        guard await restoreState(generation: generation) else {
            return generation == snapshotLifecycleGeneration && !Task.isCancelled ? syncError : nil
        }
        snapshotDir = docsURL.appendingPathComponent(Folder.snapshots, isDirectory: true)
        responsesDir = docsURL.appendingPathComponent(Folder.responses)
        transactionDir = docsURL.appendingPathComponent(Folder.transactions)

        let directories = [snapshotDir, responsesDir, transactionDir].compactMap({ $0 })
        if let failure = await createDirectories(directories, generation: generation) { return failure }
        guard generation == snapshotLifecycleGeneration else { return nil }

        isActive = true

        await startSnapshotIntegrityObservation()
        guard generation == snapshotLifecycleGeneration, isActive else { return nil }
        startPresenceBeat()
        await startCognitionSnapshotObservation()
        await startHelpersSnapshotObservation()
        await startConnectorsSnapshotObservation()
        guard generation == snapshotLifecycleGeneration, isActive else { return nil }
        startWorkActivityObservation()
        startLiveTurnRelay()
        startChatTranscriptSnapshotObservation()

        await writeSnapshots(forceHeavy: true, republish: sync.bridge.speaksToPhone)
        guard generation == snapshotLifecycleGeneration, isActive else { return nil }
        requestSnapshotIntegrityPass(retrySkipped: true)

        return nil
    }

    private func createDirectories(_ directories: [URL], generation: UInt64) async -> String? {
        let failure = await sync.storage.perform { () -> String? in
            do {
                for directory in directories { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
                return nil
            } catch { return error.localizedDescription }
        }
        guard generation == snapshotLifecycleGeneration, let failure else { return nil }
        syncError = "Phone sync folders could not be created: \(failure)"
        return syncError
    }

    func stop() {
        snapshotLifecycleGeneration &+= 1
        isActive = false
        workActivityObservationTask?.cancel()
        workActivityObservationTask = nil
        stopLiveTurnRelay()
        workActivityPublicationTask?.cancel()
        activeDocsURL = nil
        snapshotIntegrityWatcher?.cancel()
        snapshotIntegrityWatcher = nil
        snapshotIntegrityReconcileTask?.cancel()
        snapshotIntegrityReconcileQueued = false
        snapshotIntegrityFiles = []
        snapshotIntegrityRetryRequested = false
        snapshotIntegrityObservedSkips = nil
        configurePresenceBeat(enabled: false)
        cognitionSnapshotObservationTask?.cancel()
        cognitionSnapshotObservationTask = nil
        helpersSnapshotWatcher?.cancel()
        helpersSnapshotWatcher = nil
        connectorsSnapshotWatcher?.cancel()
        connectorsSnapshotWatcher = nil
        if let chatTurnCompletedObserver {
            NotificationCenter.default.removeObserver(chatTurnCompletedObserver)
            self.chatTurnCompletedObserver = nil
        }
        if let chatTranscriptDidChangeObserver {
            NotificationCenter.default.removeObserver(chatTranscriptDidChangeObserver)
            self.chatTranscriptDidChangeObserver = nil
        }
        if let pageFacePublishedObserver {
            NotificationCenter.default.removeObserver(pageFacePublishedObserver)
            self.pageFacePublishedObserver = nil
        }
        if let turnSessionsFacePublishedObserver {
            NotificationCenter.default.removeObserver(turnSessionsFacePublishedObserver)
            self.turnSessionsFacePublishedObserver = nil
        }
        snapshotFacesDirty = false
        snapshotWriteQueuedScope = nil
        snapshotWriteQueuedNeedsHeavy = false
        snapshotWriteQueuedNeedsRepublish = false
        snapshotWriteQueuedRepairs = []
        snapshotWriteQueuedNeedsChatTranscripts = false
        snapshotDir = nil
        responsesDir = nil
        transactionDir = nil
        NotificationCenter.default.removeObserver(self)
    }

    private func startSnapshotIntegrityObservation() async {
        snapshotIntegrityWatcher?.cancel()
        guard let snapshotDir else { return }
        let generation = snapshotLifecycleGeneration
        let files = Set(NAMobileSnapshotGroup.allCases.flatMap(\.filenames).map {
            snapshotDir.appendingPathComponent($0).standardizedFileURL
        })
        let skips = ICloudSyncStatePaths.snapshotSkips(dataRoot: PersistenceCore.defaultDataRoot()).standardizedFileURL
        let changed: @Sendable (URL?) -> Void = { [weak self] path in
            Task { @MainActor in
                guard let self, self.isActive, generation == self.snapshotLifecycleGeneration else { return }
                if let path, files.contains(path) {
                    self.requestSnapshotIntegrityPass(files: [path.lastPathComponent])
                } else {
                    self.requestSnapshotIntegrityPass(files: path == skips ? [] : nil)
                }
            }
        }
        let watcher = await Task.detached(priority: .utility) {
            FileChangeWatcher(paths: Array(files) + [skips], onFailure: { _ in changed(nil) }, handler: { changed($0) })
        }.value
        guard isActive, generation == snapshotLifecycleGeneration else { watcher.cancel(); return }
        snapshotIntegrityWatcher = watcher
        OrganPulse.record("snapshot_integrity", .held, note: "observing snapshot files")
    }

    private func requestSnapshotIntegrityPass(files: Set<String>? = nil, retrySkipped: Bool = false) {
        guard isActive else { return }
        snapshotIntegrityReconcileQueued = true
        if let files { snapshotIntegrityFiles?.formUnion(files) }
        else { snapshotIntegrityFiles = nil }
        snapshotIntegrityRetryRequested = snapshotIntegrityRetryRequested || retrySkipped
        resumeSnapshotIntegrityPass()
    }

    func resumeSnapshotIntegrityPass() {
        guard isActive, snapshotIntegrityReconcileQueued, snapshotIntegrityReconcileTask == nil, !snapshotWriteInFlight else { return }
        let generation = snapshotLifecycleGeneration
        snapshotIntegrityReconcileTask = Task {
            defer {
                snapshotIntegrityReconcileTask = nil
                resumeSnapshotIntegrityPass()
            }
            while snapshotIntegrityReconcileQueued, isActive, generation == snapshotLifecycleGeneration, !Task.isCancelled {
                guard !snapshotWriteInFlight else { return }
                snapshotIntegrityReconcileQueued = false
                let files = snapshotIntegrityFiles
                snapshotIntegrityFiles = []
                let retry = snapshotIntegrityRetryRequested
                snapshotIntegrityRetryRequested = false
                await runSnapshotIntegrityPass(files: files, retrySkipped: retry)
            }
        }
    }

    private func startPresenceBeat() {
        configurePresenceBeat(enabled: true)
    }

    func requestPresencePublication() {
        guard isActive else { return }
        presenceBeatDue = Date()
        presenceBeatEvents?.yield(())
    }

    private func configurePresenceBeat(enabled: Bool) {
        guard enabled || presenceBeatEvents != nil || presenceBeatRegistrationTask != nil else { return }
        presenceBeatEvents?.finish()
        presenceBeatEvents = nil
        presenceBeatDue = enabled ? Date() : nil
        let generation = snapshotLifecycleGeneration
        let registration: LoopRegistration?
        if enabled {
            let events = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            presenceBeatEvents = events.continuation
            registration = .enabled(MacSyncPresenceBeat(engine: self, generation: generation, events: events.stream))
        } else {
            registration = nil
        }
        let previous = presenceBeatRegistrationTask
        let id = UUID()
        presenceBeatRegistrationID = id
        presenceBeatRegistrationTask = Task {
            defer { if presenceBeatRegistrationID == id { presenceBeatRegistrationTask = nil } }
            await previous?.value
            guard !enabled || (isActive && generation == snapshotLifecycleGeneration) else { return }
            await BackgroundLoopLifetimes.shared.restartLoop(id: "presence_beat") { @MainActor [self] in
                guard !enabled || (isActive && snapshotLifecycleGeneration == generation) else { return nil }
                return registration
            }
        }
    }

    fileprivate func presenceDeadline(after now: Date, generation: UInt64) -> Date? {
        guard isActive, generation == snapshotLifecycleGeneration, let presenceBeatDue, presenceBeatDue > now else { return nil }
        return presenceBeatDue
    }

    fileprivate func publishPresenceBeat(generation: UInt64) async -> LoopTickOutcome {
        guard !Task.isCancelled, isActive, generation == snapshotLifecycleGeneration else {
            return .skipped(reason: "Phone sync is not active.", healthNeutral: true)
        }
        guard let presenceBeatDue, presenceBeatDue <= Date() else {
            return .skipped(reason: LoopTickOutcome.notDueSkipReason, kind: .notDue)
        }
        let publication = await sync.bridge.publishMacPresence()
        guard !Task.isCancelled, isActive, generation == snapshotLifecycleGeneration else {
            return .skipped(reason: "Phone sync is not active.", healthNeutral: true)
        }
        defer { self.presenceBeatDue = Date().addingTimeInterval(NAMacPresence.beat) }
        switch publication {
        case .ineligible:
            return .skipped(reason: "Mac presence is not eligible for this phone.", healthNeutral: true)
        case .published:
            OrganPulse.record("presence_beat", .worked, cadence: NAMacPresence.beat)
            return .completed(result: nil)
        case .failed:
            return .failed(error: "Mac presence publication is incomplete.")
        }
    }

    private func runSnapshotIntegrityPass(files: Set<String>?, retrySkipped: Bool) async {
        guard isActive, let snapshotDir else { return }
        let lifecycleGeneration = snapshotLifecycleGeneration
        let digests = snapshotFileDigests
        let watcher = snapshotIntegrityWatcher
        let dataRoot = PersistenceCore.defaultDataRoot()
        let result = await VolumeIO.result {
            let report = MacSyncSnapshotIntegrity.reconcile(digests: digests, in: snapshotDir,
                files: watcher?.isArmed == true ? files : nil)
            let skipsURL = ICloudSyncStatePaths.snapshotSkips(dataRoot: dataRoot)
            let skippedGroups: [String: String]?
            if FileManager.default.fileExists(atPath: skipsURL.path) {
                if let data = try? VolumeIO.contents(of: skipsURL),
                   let skips = try? Self.decodeSnapshotSkipState(data) {
                    let groups = skips.filter { !$0.key.hasPrefix("_") }
                    skippedGroups = groups.isEmpty ? nil : groups
                } else {
                    skippedGroups = ["_unreadable": "true"]
                }
            } else {
                skippedGroups = nil
            }
            return (report, skippedGroups)
        }
        let report: MacSyncSnapshotIntegrity.Report
        let skippedGroups: [String: String]?
        switch result {
        case .success(let value): (report, skippedGroups) = value
        case .failure(let error):
            guard lifecycleGeneration == snapshotLifecycleGeneration, isActive, !Task.isCancelled else { return }
            snapshotIntegrityFiles = nil
            syncError = "Snapshot integrity read did not finish: \(error.localizedDescription)"
            return
        }
        guard lifecycleGeneration == snapshotLifecycleGeneration, isActive, !Task.isCancelled else { return }
        guard !snapshotWriteInFlight, digests == snapshotFileDigests else {
            requestSnapshotIntegrityPass(retrySkipped: retrySkipped)
            return
        }
        let retryChangedSkips = skippedGroups != nil && (retrySkipped || skippedGroups != snapshotIntegrityObservedSkips)
        snapshotIntegrityObservedSkips = skippedGroups
        let hasSkippedGroups = skippedGroups != nil

        if report.retainedDigests != snapshotFileDigests {
            snapshotFileDigests = report.retainedDigests
            await saveSnapshotDigests()
            guard lifecycleGeneration == snapshotLifecycleGeneration, isActive, !Task.isCancelled else { return }
        }
        let found = report.integrityFailures + (hasSkippedGroups ? ["skipped groups to republish"] : [])
        OrganPulse.record("snapshot_integrity", found: found.count, note: found.joined(separator: "; "),
                          cadence: nil)
        if report.requiresRepair {
            syncError = """
                iPhone snapshot integrity check found \(report.integrityFailures.joined(separator: "; ")). Rebuilding the affected mobile snapshot groups.
                """
            await writeSnapshots(forceHeavy: true,
                repairFiles: Set(report.missingManagedFiles + report.mismatchedManagedFiles + report.unreadableManagedFiles))
        } else if retryChangedSkips {
            let managed = Set(NAMobileSnapshotGroup.allCases.flatMap(\.filenames))
            let repairFiles = Set((skippedGroups ?? [:]).keys.map { $0 + ".json" }).intersection(managed)
            await writeSnapshots(forceHeavy: true, repairFiles: repairFiles)
        } else if retrySkipped {
            await writeSnapshots()
        }
    }

    private func startCognitionSnapshotObservation() async {
        cognitionSnapshotObservationTask?.cancel()
        let changes = sync.mindChanges()
        let generation = snapshotLifecycleGeneration
        let snapshot = await sync.cognition?.organismSnapshot()
        guard isActive, generation == snapshotLifecycleGeneration else { return }
        cognitionSnapshotObservationTask = Task { [weak self] in
            var previous = snapshot.map(Self.organismLivingStatusSnapshot(from:)) ?? Self.noMindLivingStatus()
            previous.generatedAt = .distantPast
            for await change in changes {
                guard !Task.isCancelled, let self, self.isActive, generation == self.snapshotLifecycleGeneration else { return }
                guard Self.shouldWriteSnapshot(for: change) else { continue }
                let snapshot = await self.sync.cognition?.organismSnapshot()
                guard !Task.isCancelled, self.isActive, generation == self.snapshotLifecycleGeneration else { return }
                var current = snapshot.map(Self.organismLivingStatusSnapshot(from:)) ?? Self.noMindLivingStatus()
                current.generatedAt = .distantPast
                guard current != previous else { continue }
                previous = current
                await self.writeSnapshots()
            }
        }
    }

    private func startConnectorsSnapshotObservation() async {
        connectorsSnapshotWatcher?.cancel()
        let root = PersistenceCore.defaultDataRoot()
        let generation = snapshotLifecycleGeneration
        connectorHealthState = nil
        let receipts = root.appendingPathComponent("connectors/actions/receipts.jsonl")
        let paths = ["connectors/registry.json", "connectors/slack/auth.json", "telegram/config.json"]
        let watcher = await FileChangeWatcher.armed(paths: paths.map { root.appendingPathComponent($0) } + [receipts]) { [weak self] path in
            Task { @MainActor in
                guard let self, self.isActive, generation == self.snapshotLifecycleGeneration else { return }
                await self.publishConnectorHealthChange(force: path != receipts, generation: generation)
            }
        }
        guard isActive, generation == snapshotLifecycleGeneration else { watcher.cancel(); return }
        connectorsSnapshotWatcher = watcher
        await publishConnectorHealthChange(force: false, generation: generation)
    }

    private func publishConnectorHealthChange(force: Bool, generation: UInt64) async {
        let health: JSONValue
        do {
            health = .array(try await sync.owner.connectors.mobileConnectors().map { row in
                .object(["id": row.id, "authState": row.authState, "healthStatus": row.healthStatus]
                    .compactMapValues { $0.map(JSONValue.string) })
            })
        } catch { health = .null }
        guard isActive, generation == snapshotLifecycleGeneration else { return }
        guard force || health != connectorHealthState else { return }
        connectorHealthState = health
        await writeSnapshots(forceHeavy: true)
    }

    func startChatTranscriptSnapshotObservation() {
        if let chatTurnCompletedObserver {
            NotificationCenter.default.removeObserver(chatTurnCompletedObserver)
        }
        chatTurnCompletedObserver = NotificationCenter.default.addObserver(for: ChatTurnCompleted.self) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.requestPresencePublication()
                self?.requestChatSnapshotPublication(includeTranscripts: true)
            }
        }
        if let chatTranscriptDidChangeObserver {
            NotificationCenter.default.removeObserver(chatTranscriptDidChangeObserver)
        }
        chatTranscriptDidChangeObserver = NotificationCenter.default.observeSynchronously(
            for: ChatTranscriptDidChange.self, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.requestChatSnapshotPublication(includeTranscripts: true)
            }
        }
        if let pageFacePublishedObserver {
            NotificationCenter.default.removeObserver(pageFacePublishedObserver)
        }
        pageFacePublishedObserver = NotificationCenter.default.addObserver(for: PageFacePublished.self) { [weak self] _ in
            await self?.noteSnapshotFacesChanged()
        }
        if let turnSessionsFacePublishedObserver {
            NotificationCenter.default.removeObserver(turnSessionsFacePublishedObserver)
        }
        turnSessionsFacePublishedObserver = NotificationCenter.default.observeSynchronously(for: TurnSessionsFace.Published.self) { [weak self] in
            Task { @MainActor [weak self] in self?.requestWorkActivityPublication() }
        }
    }

    public func requestChatTranscriptSnapshotPublication() {
        requestChatSnapshotPublication(includeTranscripts: true)
    }

    @discardableResult
    public func requestChatSnapshotPublication(includeTranscripts: Bool) -> Bool {
        guard isActive, snapshotDir != nil else { return false }
        let generation = snapshotLifecycleGeneration
        Task { @MainActor [weak self] in
            guard let self, self.isActive, generation == self.snapshotLifecycleGeneration else { return }
            await self.writeSnapshots(
                includeChatTranscripts: includeTranscripts,
                scope: .chatSessions
            )
        }
        return true
    }

    nonisolated static func shouldWriteSnapshot(
        for change: NativeCognitionRuntimeChange
    ) -> Bool {
        change.reason.hasPrefix("configuration:")
            || change.reason.hasPrefix("mind:")
            || change.reason.hasPrefix("organism:")
            || change.reason.hasPrefix("transient_clear:")
            || change.reason == "microcycle_settlement:finished"
            || change.reason == "residual_repair:completed"
    }

}

private struct MacSyncPresenceBeat: EventDeadlineLoopRunner {
    weak var engine: MacSyncEngine?
    let generation: UInt64
    let events: AsyncStream<Void>
    let loopId = "presence_beat"
    var wake: OrganWake { .every(NAMacPresence.phoneWindow) }
    func physiologyEvents() -> AsyncStream<Void> { events }
    func nextMeaningfulDeadline(after now: Date) async -> Date? {
        await engine?.presenceDeadline(after: now, generation: generation)
    }
    func tickOutcome() async -> LoopTickOutcome {
        await engine?.publishPresenceBeat(generation: generation) ?? .skipped(reason: "Phone sync is not active.", healthNeutral: true)
    }
}
