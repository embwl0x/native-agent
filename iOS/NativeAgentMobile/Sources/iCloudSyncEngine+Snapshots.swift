import Foundation
import NativeAgentShared
import os
import SwiftUI
// Blueprint: | `iCloudSyncEngine+Snapshots.swift` | Revision-checked bundle and per-file snapshot adoption |

/// A malformed page owns its decode failure; the surrounding dictionary remains readable.
private struct PhoneFacePages: Decodable, Sendable {
    let pages: [String: PartFaceSnapshot]

    private struct PageKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: PageKey.self)
        var pages: [String: PartFaceSnapshot] = [:]
        for key in container.allKeys {
            do { pages[key.stringValue] = try container.decode(PartFaceSnapshot.self, forKey: key) }
            catch {
                pages[key.stringValue] = PartFaceSnapshot(part: key.stringValue, version: nil, sourceEpoch: 0,
                    status: .failed, face: nil, error: PartCallError(code: "bad_face",
                        message: "This iPhone couldn't read this page: \(error). Update NativeAgent on this iPhone or repair the page on your Mac."),
                    owed: false)
            }
        }
        self.pages = pages
    }
}

extension iCloudSyncEngine {
    func orderedSnapshot<Row: Decodable & Identifiable & Sendable>(
        _ read: MacSnapshotRead<[Row]>, file: String, current: [Row]
    ) -> [Row] where Row.ID == String {
        if read.revision < (snapshotReadRevisions[file] ?? 0) { return current }
        snapshotReadRevisions[file] = read.revision
        return read.value
    }

    func applyConnectorSnapshot(_ rows: [MobileConnectorSnapshot]) {
        let currentByID = Dictionary(connectors.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        connectors = rows.map { row in
            guard let current = currentByID[row.id],
                  (current.updatedAt ?? "") > (row.updatedAt ?? "") else { return row }
            return current
        }
    }

    func refreshTelegramSnapshot() async -> Bool {
        let lifecycle = lifecycleGeneration
        var refreshed = false
        _ = await telegramRead.read({ () async -> SnapshotReading<MobileTelegramSnapshot> in
            await loadSnapshotObjectAsync(named: "telegram.json")
        }, publish: { read in
            guard lifecycle == lifecycleGeneration, !Task.isCancelled else { return }
            guard let snapshot = acceptSnapshot(read, named: "telegram.json") else { return }
            guard snapshot.observedAt.isFinite, snapshot.observedAt > 0 else {
                snapshotHealth["telegram.json"] = .readFailed(reason: "The Telegram snapshot has an invalid observation date.")
                syncError = snapshotHealth.damageSentence(for: ["telegram.json"])
                return
            }
            telegram = snapshot
            refreshed = true
        })
        return refreshed
    }

    private func readOrganismSnapshot(in directory: URL) async -> SnapshotReading<OrganismLivingStatusFile> {
        let lifecycle = lifecycleGeneration
        return await organismRead.read({ () async -> SnapshotReading<OrganismLivingStatusFile> in
            let read: SnapshotReading<OrganismLivingStatusFile> = await Self.loadSnapshotObjectOnly(
                named: "organism_living_status.json", in: directory)
            if let value = read.value, !value.generatedAt.timeIntervalSince1970.isFinite {
                return (nil, .readFailed(reason: "The organism snapshot has an invalid generation date."))
            }
            return read
        }, publish: { read in
            guard lifecycle == lifecycleGeneration, !Task.isCancelled else { return }
            if let value = acceptSnapshot(read, named: "organism_living_status.json") { organismLivingStatus = value }
        })
    }

    func applyHelpersSnapshot(_ incoming: MobileHelpersSnapshot) {
        let currentByID = Dictionary((helpersSnapshot?.helpers ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var snapshot = incoming
        snapshot.helpers = snapshot.helpers.map { row in
            if let current = currentByID[row.id],
               (current.revision ?? 0) > (row.revision ?? 0) { return current }
            return row
        }
        helpersSnapshot = snapshot
        let agents = Dictionary(grouping: snapshot.agents, by: \.id)
        agentThreads = agentThreads.filter { id, thread in agents[id]?.contains(thread.agent.summary) == true }
    }

    @discardableResult
    func refreshHelpersSnapshot() async -> Bool {
        guard let snapshotDir else { return false }
        let lifecycle = lifecycleGeneration
        let read: SnapshotReading<MobileHelpersSnapshot> = await Self.loadSnapshotObjectOnly(named: "helpers_agents.json", in: snapshotDir)
        guard lifecycle == lifecycleGeneration, !Task.isCancelled else { return false }
        guard let snapshot = acceptSnapshot(read, named: "helpers_agents.json") else { return false }
        applyHelpersSnapshot(snapshot)
        return staleSnapshotGroups["helpers_agents"] == nil
    }

    /// Successful refreshes retain diagnostics from accepted, partially decoded data.
    func noteRefreshSucceeded(files: Set<String>? = nil) {
        lastSyncAt = Date()
        syncError = snapshotHealth.damageSentence(for: files)
        PhoneRequests.shared.syncDidSucceed()
    }


    private func finishSnapshotRefresh(lifecycle: UInt64) {
        guard lifecycle == lifecycleGeneration else { return }
        refreshInFlight = false
        guard refreshQueued else { return }
        refreshQueued = false
        Task { @MainActor in
            guard lifecycle == self.lifecycleGeneration else { return }
            await self.refreshLightweightSnapshots()
        }
    }

    @discardableResult
    func refreshLightweightSnapshots() async -> Bool {
        guard let snapshotDir else { return false }
        // Refresh drives the rate-limited mailbox prune without a separate timer.
        pruneEphemeralDirectoriesIfDue()
        let lifecycle = lifecycleGeneration
        if refreshInFlight {
            refreshQueued = true
            return false
        }
        let personalityPairing = pairingStore?.iCloudPairingSecret
        refreshInFlight = true
        defer { finishSnapshotRefresh(lifecycle: lifecycle) }
        var refreshed = false
        var publishedGroups = 0
        var overview: SnapshotReading<WorkOverview> = (nil, nil)
        var workActivity: SnapshotReading<MobileWorkActivitySnapshot> = (nil, nil)
        var layout: SnapshotReading<SurfaceLayoutAvailability> = (nil, nil)
        _ = await snapshotRead.read({ () async -> LightweightSnapshotBundle in
            await approvalsRead.read({ () async -> LightweightSnapshotBundle in
                await sessionListRead.read({ () async -> LightweightSnapshotBundle in
                    async let latestOverview: SnapshotReading<WorkOverview> = Self.loadSnapshotObjectOnly(
                        named: "work_overview.json", in: snapshotDir)
                    let bundle = await loadLightweightSnapshots(snapshotDir: snapshotDir)
                    _ = await refreshTelegramSnapshot()
                    overview = await latestOverview
                    workActivity = await Self.loadSnapshotObjectOnly(named: "work_activity.json", in: snapshotDir)
                    layout = await Self.loadSnapshotObjectOnly(named: "ui_layout.json", in: snapshotDir)
                    return bundle
                }, publish: { bundle in
                    guard lifecycle == lifecycleGeneration, !Task.isCancelled else { return }
                    if let v = acceptSnapshot(bundle.sessions, named: "sessions.json"), sessions != v { sessions = v }
                    if let v = acceptSnapshot(bundle.pinnedChatSessions, named: "pinned_chat_sessions.json") { sessionNavigation = v }
                    publishedGroups += 1
                })
            }, publish: { bundle in
                guard lifecycle == lifecycleGeneration, !Task.isCancelled else { return }
                if let v = acceptSnapshot(bundle.approvals, named: "approvals.json") {
                    approvalsSnapshotLoaded = true
                    approvals = orderedSnapshot(v, file: "approvals.json", current: approvals)
                }
                publishedGroups += 1
            })
        }, publish: { bundle in
            guard lifecycle == lifecycleGeneration, !Task.isCancelled else { return }
            applyWorkOverview(acceptSnapshot(overview, named: "work_overview.json"))
            if let workActivity = acceptSnapshot(workActivity, named: "work_activity.json") { PhoneTurnActivity.shared.receive(workActivity) }
            if let accepted = acceptSnapshot(layout, named: "ui_layout.json") {
                if accepted.value != nil || surfaceLayout?.value == nil { surfaceLayout = accepted }
                if let failure = accepted.failure {
                    snapshotHealth["ui_layout.json"] = .readFailed(reason: failure.localizedDescription)
                }
            }
            adoptLightweightSnapshot(bundle, pairing: personalityPairing)
            if bundle.loadedAllSnapshots {
                noteRefreshSucceeded()
                refreshed = publishedGroups == 2
            } else if bundle.loadedAnySnapshot {
                syncError = snapshotHealth.damageSentence()
                    ?? "Some lightweight iCloud snapshots are still downloading."
            } else {
                syncError = snapshotHealth.damageSentence()
                    ?? "No iCloud snapshots found yet. Keep the Mac app open until sync completes."
            }
        })
        return refreshed
    }

    @discardableResult
    func refreshTurnSummariesSnapshot() async -> Bool {
        guard let snapshotDir else { return false }
        let lifecycle = lifecycleGeneration
        let filename = "turn_summaries.json"
        let read: SnapshotReading<TurnSummaryFile> = await Self.loadSnapshotObjectOnly(named: filename, in: snapshotDir)
        guard lifecycle == lifecycleGeneration, !Task.isCancelled else { return false }
        if let latest = acceptSnapshot(read, named: filename) {
            turnSummaries = latest
            noteRefreshSucceeded()
            return true
        }
        if let damage = snapshotHealth.damageSentence(for: [filename]) {
            syncError = damage
        }
        return false
    }

    /// Read Mac per-group staleness; a missing file cannot clear the previous verdict.
    func refreshSnapshotStaleness() async {
        guard let snapshotDir else { return }
        let lifecycle = lifecycleGeneration
        let read: SnapshotReading<[String: String]> = await Self.loadSnapshotObjectOnly(named: "snapshot_staleness.json", in: snapshotDir)
        guard lifecycle == lifecycleGeneration, !Task.isCancelled else { return }
        guard let markers = acceptSnapshot(read, named: "snapshot_staleness.json") else { return }
        staleSnapshotGroups = NAMobileSnapshotGroup.stalenessMessages(markers)
    }

    func refreshApprovalsSnapshot() async {
        guard let snapshotDir else { return }
        let lifecycle = lifecycleGeneration
        _ = await approvalsRead.read({
            async let latestOverview: SnapshotReading<WorkOverview> = Self.loadSnapshotObjectOnly(
                named: "work_overview.json", in: snapshotDir)
            let latest: SnapshotReading<MacSnapshotRead<[ApprovalRequest]>> = await Self.loadSnapshotObjectOnly(named: "approvals.json", in: snapshotDir)
            return (latest: latest, overview: await latestOverview)
        }, publish: { read in
            guard lifecycle == lifecycleGeneration, !Task.isCancelled else { return }
            applyWorkOverview(acceptSnapshot(read.overview, named: "work_overview.json"))
            if let latest = acceptSnapshot(read.latest, named: "approvals.json") {
                approvalsSnapshotLoaded = true
                approvals = orderedSnapshot(latest, file: "approvals.json", current: approvals)
                noteRefreshSucceeded()
            }
        })
    }

    @discardableResult
    func refreshActivitySnapshot(recovery: DeviceSyncRecovery = .init()) async -> Bool {
        guard let snapshotDir else { return false }
        let lifecycle = lifecycleGeneration
        let read = await readActivitySnapshots(snapshotDir: snapshotDir, lifecycle: lifecycle, recovery: recovery)
        guard !Task.isCancelled, lifecycle == lifecycleGeneration else { return false }
        if read.loadedAll {
            noteRefreshSucceeded()
        } else {
            syncError = snapshotHealth.damageSentence() ?? "Some Activity snapshots are still downloading."
        }
        return read.loadedAll && read.publishedAll
    }

    @discardableResult
    func refreshWorkActivitySnapshot() async -> Bool {
        guard let snapshotDir else { return false }
        let lifecycle = lifecycleGeneration
        let read: SnapshotReading<MobileWorkActivitySnapshot> = await Self.loadSnapshotObjectOnly(named: "work_activity.json", in: snapshotDir)
        guard lifecycle == lifecycleGeneration, !Task.isCancelled else { return false }
        guard let snapshot = acceptSnapshot(read, named: "work_activity.json") else { return false }
        PhoneTurnActivity.shared.receive(snapshot)
        return true
    }

    func refreshFacesSnapshot() async -> Bool {
        guard let snapshotDir else { return false }
        let lifecycle = lifecycleGeneration
        let filename = "faces.json"
        var refreshed = false
        var published = false
        let read = await facesRead.read({ () async -> SnapshotReading<PhoneFacePages> in
            await Self.loadSnapshotObjectOnly(named: filename, in: snapshotDir)
        }, publish: { read in
            published = true
            guard lifecycle == lifecycleGeneration, !Task.isCancelled else { return }
            let previousDamage = snapshotHealth.damageSentence(for: [filename])
            let previousSummary = previousDamage == nil ? nil : snapshotHealth.damageSentence()
            if let snapshot = acceptSnapshot(read, named: filename) {
                faces = snapshot.pages
                refreshed = true
                if let syncError, syncError == previousDamage || syncError == previousSummary {
                    self.syncError = snapshotHealth.damageSentence()
                }
            } else if let damage = snapshotHealth.damageSentence(for: [filename]) {
                syncError = damage
            }
        })
        return refreshed || (!published && read.value != nil && lifecycle == lifecycleGeneration
            && !Task.isCancelled && snapshotHealth[filename] == nil && !faces.isEmpty)
    }

    func refreshCatalogSnapshot() async -> Bool {
        guard let snapshotDir else { return false }
        let lifecycle = lifecycleGeneration
        async let skillRows: SnapshotReading<[SkillManifestEntry]> = Self.loadSnapshotArrayOnly(named: "skills_snapshot.json", in: snapshotDir)
        async let toolRows: SnapshotReading<[MobileToolCatalogRecord]> = Self.loadSnapshotArrayOnly(named: "tools_snapshot.json", in: snapshotDir)
        let (skillRowsValue, toolRowsValue) = await (skillRows, toolRows)
        guard lifecycle == lifecycleGeneration, !Task.isCancelled else { return false }
        if let rows = acceptSnapshot(skillRowsValue, named: "skills_snapshot.json") { skills = rows }
        if let rows = acceptSnapshot(toolRowsValue, named: "tools_snapshot.json") { tools = rows }
        if skillRowsValue.value != nil && toolRowsValue.value != nil {
            noteRefreshSucceeded()
            return true
        }
        return false
    }

    @discardableResult
    func refreshKnowledgeGraphSnapshot() async -> Bool {
        let lifecycle = lifecycleGeneration
        let filename = "knowledge_graph.json"
        let read: SnapshotReading<KGEntityResponse> = await loadSnapshotObjectAsync(named: filename)
        guard lifecycle == lifecycleGeneration, !Task.isCancelled else { return false }
        let previousDamage = snapshotHealth.damageSentence(for: [filename])
        let previousSummary = previousDamage == nil ? nil : snapshotHealth.damageSentence()
        if let snapshot = acceptSnapshot(read, named: filename) {
            knowledgeGraph = snapshot
            if let syncError, syncError == previousDamage || syncError == previousSummary {
                self.syncError = snapshotHealth.damageSentence()
            }
            return true
        }
        if let damage = snapshotHealth.damageSentence(for: [filename]) {
            syncError = damage
        }
        return false
    }

    @discardableResult
    func refreshDeskSnapshot() async -> Bool {
        guard let snapshotDir else { return false }
        let lifecycle = lifecycleGeneration
        var refreshed = false
        _ = await deskRead.read({ () async -> SnapshotReading<WorkOverview> in
            await Self.loadSnapshotObjectOnly(named: "work_overview.json", in: snapshotDir)
        }, publish: { read in
            guard lifecycle == lifecycleGeneration, !Task.isCancelled else { return }
            if let overview = acceptSnapshot(read, named: "work_overview.json") {
                applyWorkOverview(overview)
                noteRefreshSucceeded()
                refreshed = true
            } else {
                syncError = snapshotHealth.damageSentence() ?? "Desk is still syncing from the Mac. Try again in a moment."
            }
        })
        return refreshed
    }

    /// Missing/unreadable overview is not empty; it cannot replace a newer delivered copy.
    func applyWorkOverview(_ overview: WorkOverview?) {
        guard let overview, let incoming = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(overview.capturedAt) else { return }
        if let current = workOverview.flatMap({ NativeTimestampFormat.parseOptionalISO8601FractionalFirst($0.capturedAt) }), incoming <= current {
            if incoming < current {
                NSLog("[iCloudSync] work overview refused older capturedAt=%@", overview.capturedAt)
            }
            return
        }
        workOverview = overview
        NSLog("[iCloudSync] work overview applied capturedAt=%@", overview.capturedAt)
    }

    @discardableResult
    func refreshRunsSnapshot() async -> (outcome: AdvancedSnapshotRefreshOutcome, feedbackMessage: String?) {
        guard let snapshotDir else { return (.unavailable, "Runs snapshot is still downloading from iCloud. Try again in a moment.") }
        let lifecycle = lifecycleGeneration
        let read: SnapshotReading<[RunRecord]> = await Self.loadSnapshotArrayOnly(named: "runs.json", in: snapshotDir)
        guard lifecycle == lifecycleGeneration, !Task.isCancelled else {
            return (.superseded, "Runs refresh was superseded by a sync reconfiguration. Try again.")
        }
        if let latest = acceptSnapshot(read, named: "runs.json") {
            runs = latest
            noteRefreshSucceeded()
            return (.refreshed, snapshotHealth.damageSentence(for: ["runs.json"]))
        }
        syncError = snapshotHealth.damageSentence() ?? "Runs snapshot is still downloading from iCloud. Try again in a moment."
        return (.unavailable, snapshotHealth.damageSentence(for: ["runs.json"]) ?? "Runs snapshot is still downloading from iCloud. Try again in a moment.")
    }

    func refreshChatSessionListSnapshot() async {
        guard let snapshotDir else { return }
        let lifecycle = lifecycleGeneration
        _ = await sessionListRead.read({
            async let latestSessions: SnapshotReading<[ChatSession]> = Self.loadSnapshotArrayOnly(named: "sessions.json", in: snapshotDir)
            async let latestPinned: SnapshotReading<ChatSessionNavigation> = Self.loadSnapshotObjectOnly(named: "pinned_chat_sessions.json", in: snapshotDir)
            return await (latestSessions, latestPinned)
        }, publish: { sessionRows, pinnedRows in
            guard lifecycle == lifecycleGeneration, !Task.isCancelled else { return }
            let sessionRows = acceptSnapshot(sessionRows, named: "sessions.json")
            let pinnedRows = acceptSnapshot(pinnedRows, named: "pinned_chat_sessions.json")
            if let sessionRows { sessions = sessionRows }
            if let pinnedRows { sessionNavigation = pinnedRows }
            if sessionRows != nil && pinnedRows != nil {
                noteRefreshSucceeded()
            } else if sessionRows != nil || pinnedRows != nil {
                syncError = snapshotHealth.damageSentence() ?? "Some Chat session snapshots are still downloading from iCloud."
            } else {
                syncError = snapshotHealth.damageSentence() ?? "Chat session snapshots are still downloading from iCloud. Try again in a moment."
            }
        })
    }

    @discardableResult
    func refreshChatTranscriptsSnapshot() async -> Bool {
        guard let snapshotDir else { return false }
        let lifecycle = lifecycleGeneration
        var refreshed = false
        _ = await transcriptsRead.read({ () async -> SnapshotReading<[String: PublishedTranscript]> in
            let read: SnapshotReading<[ChatTranscriptSnapshot]> = await Self.loadSnapshotArrayOnly(named: "chat_transcripts.json", in: snapshotDir)
            guard let rows = read.value else { return (nil, read.health) }
            return (await Self.transcriptMap(rows), read.health)
        }, publish: { read in
            guard lifecycle == lifecycleGeneration, !Task.isCancelled else { return }
            guard let projected = acceptSnapshot(read, named: "chat_transcripts.json") else { return }
            adoptChatTranscripts(projected)
            noteRefreshSucceeded()
            refreshed = true
        })
        return refreshed
    }

    @discardableResult
    func refreshInboxSnapshot(recovery: DeviceSyncRecovery = .init()) async -> Bool {
        guard let snapshotDir else { return false }
        let lifecycle = lifecycleGeneration
        var refreshed = false
        _ = await inboxRead.read({
            async let latestOverview: SnapshotReading<WorkOverview> = Self.loadSnapshotObjectOnly(
                named: "work_overview.json", in: snapshotDir)
            let latest: SnapshotReading<MacSnapshotRead<[InboxItemRecord]>> = await Self.loadSnapshotObjectOnly(named: "inbox.json", in: snapshotDir)
            return (latest: latest, overview: await latestOverview)
        }, publish: { read in
            guard lifecycle == lifecycleGeneration, !Task.isCancelled else { return }
            applyWorkOverview(acceptSnapshot(read.overview, named: "work_overview.json"))
            if let latest = acceptSnapshot(read.latest, named: "inbox.json") {
                inboxSnapshotLoaded = true
                inboxItems = orderedSnapshot(latest, file: "inbox.json", current: inboxItems)
                noteRefreshSucceeded()
                recovery.didApplyData?()
                refreshed = true
            } else {
                syncError = snapshotHealth.damageSentence() ?? "Inbox snapshot is still downloading from iCloud. Try again in a moment."
            }
        })
        return refreshed
    }

    private func adoptLightweightSnapshot(_ bundle: LightweightSnapshotBundle, pairing: Data?) {
        if let v = acceptSnapshot(bundle.personality, named: "personality.json") { applyPersonality(v, pairing: pairing) }
        if let v = acceptSnapshot(bundle.voicePreference, named: "voice_preference.json") { voicePreference = v }
        if let v = acceptSnapshot(bundle.health, named: "health.json") { health = v }
        if let v = acceptSnapshot(bundle.connectors, named: "connectors.json") { applyConnectorSnapshot(v) }
        applyProviderState(providers: acceptSnapshot(bundle.providers, named: "providers.json"), surfaceModels: acceptSnapshot(bundle.surfaceModels,
            named: "model_preferences.json"))
    }

    private struct LightweightSnapshotBundle: Sendable {
        var trustPolicy: SnapshotReading<TrustPolicy>
        var personality: SnapshotReading<PersonalityProfile>
        var voicePreference: SnapshotReading<MobileVoicePreference>
        var health: SnapshotReading<RuntimeHealth>
        var organismLivingStatus: SnapshotReading<OrganismLivingStatusFile>
        var sessions: SnapshotReading<[ChatSession]>
        var pinnedChatSessions: SnapshotReading<ChatSessionNavigation>
        var connectors: SnapshotReading<[MobileConnectorSnapshot]>
        var providers: SnapshotReading<[ProviderInfo]>
        var surfaceModels: SnapshotReading<MacSnapshotRead<[String: NAProviderSurfaceSelection]>>
        var approvals: SnapshotReading<MacSnapshotRead<[ApprovalRequest]>>

        var loadedAnySnapshot: Bool {
            trustPolicy.value != nil ||
                personality.value != nil ||
                health.value != nil ||
                organismLivingStatus.value != nil ||
                sessions.value != nil ||
                pinnedChatSessions.value != nil ||
                connectors.value != nil ||
                providers.value != nil ||
                surfaceModels.value != nil ||
                approvals.value != nil
        }

        var loadedAllSnapshots: Bool {
            trustPolicy.value != nil && personality.value != nil && health.value != nil
                && organismLivingStatus.value != nil && sessions.value != nil
                && pinnedChatSessions.value != nil && connectors.value != nil && providers.value != nil
                && surfaceModels.value != nil && approvals.value != nil
        }
    }

    private func loadLightweightSnapshots(snapshotDir: URL) async -> LightweightSnapshotBundle {
        async let trustPolicy = readTrustSnapshot(in: snapshotDir)
        async let personality: SnapshotReading<PersonalityProfile> = Self.loadSnapshotObjectOnly(named: "personality.json", in: snapshotDir)
        async let voicePreference: SnapshotReading<MobileVoicePreference> = Self.loadSnapshotObjectOnly(named: "voice_preference.json", in: snapshotDir)
        async let health: SnapshotReading<RuntimeHealth> = Self.loadSnapshotObjectOnly(named: "health.json", in: snapshotDir)
        async let organismLivingStatus = readOrganismSnapshot(in: snapshotDir)
        async let sessions: SnapshotReading<[ChatSession]> = Self.loadSnapshotArrayOnly(named: "sessions.json", in: snapshotDir)
        async let pinnedChatSessions: SnapshotReading<ChatSessionNavigation> = Self.loadSnapshotObjectOnly(named: "pinned_chat_sessions.json", in: snapshotDir)
        async let connectors: SnapshotReading<[MobileConnectorSnapshot]> = Self.loadSnapshotArrayOnly(named: "connectors.json", in: snapshotDir)
        async let providers: SnapshotReading<[ProviderInfo]> = Self.loadSnapshotArrayOnly(named: "providers.json", in: snapshotDir)
        async let surfaceModels: SnapshotReading<MacSnapshotRead<[String: NAProviderSurfaceSelection]>> = Self.loadSnapshotObjectOnly(
            named: "model_preferences.json", in: snapshotDir)
        async let approvals: SnapshotReading<MacSnapshotRead<[ApprovalRequest]>> = Self.loadSnapshotObjectOnly(named: "approvals.json", in: snapshotDir)
        return await LightweightSnapshotBundle(
            trustPolicy: trustPolicy,
            personality: personality,
            voicePreference: voicePreference,
            health: health,
            organismLivingStatus: organismLivingStatus,
            sessions: sessions,
            pinnedChatSessions: pinnedChatSessions,
            connectors: connectors,
            providers: providers,
            surfaceModels: surfaceModels,
            approvals: approvals
        )
    }

    private func readActivitySnapshots(
        snapshotDir: URL, lifecycle: UInt64, recovery: DeviceSyncRecovery
    ) async -> (loadedAll: Bool, publishedAll: Bool) {
        guard lifecycle == lifecycleGeneration, !Task.isCancelled else { return (false, false) }
        let inboxAccepted = await refreshInboxSnapshot(recovery: recovery)
        var published = false
        let proposals = await memoryRead.read({ () async -> SnapshotReading<MacSnapshotRead<[MemoryProposalRecord]>> in
            await Self.loadSnapshotObjectOnly(named: "memory_proposals.json", in: snapshotDir)
        }, publish: { rows in
            guard lifecycle == lifecycleGeneration, !Task.isCancelled else { return }
            if let v = acceptSnapshot(rows, named: "memory_proposals.json") {
                memoryProposals = orderedSnapshot(v, file: "memory_proposals.json", current: memoryProposals).filter(\.isPending)
            }
            published = true
        })
        let loaded = [inboxAccepted, proposals.value != nil]
        return (loaded.allSatisfy { $0 }, published && inboxAccepted)
    }

}
