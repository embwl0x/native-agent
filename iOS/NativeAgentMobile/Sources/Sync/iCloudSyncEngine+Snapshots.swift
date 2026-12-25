import Foundation
import NativeAgentShared
// Blueprint: | `iCloudSyncEngine+Snapshots.swift` | Revision-checked bundle and per-file snapshot adoption |

extension iCloudSyncEngine {
    func orderedSnapshot<Row: Decodable & Identifiable & Sendable>(
        _ read: MacSnapshotRead<[Row]>, file: String, current: [Row]
    ) -> [Row] where Row.ID == String {
        if read.revision < (snapshotReadRevisions[file] ?? 0) { return current }
        snapshotReadRevisions[file] = read.revision
        return read.value
    }

    private func refreshFile<Value: Decodable & Sendable>(
        _ filename: String, owner: LatestRead, publish: (Value?) -> Bool
    ) async -> Bool {
        guard let snapshotDir else { return false }
        let lifecycle = lifecycleGeneration
        var refreshed = false
        _ = await owner.read({ () async -> SnapshotReading<Value> in
            await Self.loadSnapshot(named: filename, in: snapshotDir)
        }, publish: { read in
            guard lifecycle == lifecycleGeneration else { return }
            refreshed = publish(acceptSnapshot(read, named: filename))
        })
        return refreshed
    }

    func refreshTelegramSnapshot() async -> Bool {
        await refreshFile("telegram.json", owner: telegramRead) { (snapshot: MobileTelegramSnapshot?) in
            guard let snapshot else { return false }
            guard snapshot.observedAt.isFinite, snapshot.observedAt > 0 else {
                snapshotHealth["telegram.json"] = .readFailed(reason: "The Telegram snapshot has an invalid observation date.")
                syncError = snapshotHealth.damageSentence(for: ["telegram.json"])
                return false
            }
            return true
        }
    }

    private func readOrganismSnapshot(in directory: URL) async -> SnapshotReading<OrganismLivingStatusFile> {
        let lifecycle = lifecycleGeneration
        return await organismRead.read({ () async -> SnapshotReading<OrganismLivingStatusFile> in
            let read: SnapshotReading<OrganismLivingStatusFile> = await Self.loadSnapshot(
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
        snapshot.agents = newestAgents(snapshot.agents)
        helpersSnapshot = snapshot
        let agents = Dictionary(grouping: snapshot.agents, by: \.id)
        agentThreads = agentThreads.filter { id, thread in
            thread.agent.revision == nil ? agents[id]?.contains(thread.agent.summary) == true : agents[id] != nil
        }
    }

    @discardableResult
    func refreshHelpersSnapshot() async -> Bool {
        await refreshFile("helpers_agents.json", owner: helpersRead) { (snapshot: MobileHelpersSnapshot?) in
            guard let snapshot else { return false }
            applyHelpersSnapshot(snapshot)
            return staleSnapshotGroups["helpers_agents"] == nil
        }
    }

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
        pruneEphemeralDirectoriesIfDue()
        let lifecycle = lifecycleGeneration
        if refreshInFlight {
            refreshQueued = true
            return false
        }
        refreshInFlight = true
        defer { finishSnapshotRefresh(lifecycle: lifecycle) }
        var refreshed = false
        var publishedApprovals = false
        var overview: SnapshotReading<WorkOverview> = (nil, nil)
        var layout: SnapshotReading<SurfaceLayoutAvailability> = (nil, nil)
        _ = await snapshotRead.read({ () async -> LightweightSnapshotBundle in
            await approvalsRead.read({ () async -> LightweightSnapshotBundle in
                async let latestOverview: SnapshotReading<WorkOverview> = Self.loadSnapshot(
                    named: "work_overview.json", in: snapshotDir)
                let bundle = await loadLightweightSnapshots(snapshotDir: snapshotDir, lifecycle: lifecycle)
                _ = await refreshTelegramSnapshot()
                overview = await latestOverview
                await refreshWorkActivitySnapshot()
                layout = await Self.loadSnapshot(named: "ui_layout.json", in: snapshotDir)
                return bundle
            }, publish: { bundle in
                guard lifecycle == lifecycleGeneration, !Task.isCancelled else { return }
                if let v = acceptSnapshot(bundle.approvals, named: "approvals.json") {
                    approvalsSnapshotLoaded = true
                    approvals = orderedSnapshot(v, file: "approvals.json", current: approvals)
                }
                publishedApprovals = true
            })
        }, publish: { bundle in
            guard lifecycle == lifecycleGeneration, !Task.isCancelled else { return }
            applyWorkOverview(acceptSnapshot(overview, named: "work_overview.json"))
            if let accepted = acceptSnapshot(layout, named: "ui_layout.json") {
                if accepted.value != nil || surfaceLayout?.value == nil { surfaceLayout = accepted }
                if let failure = accepted.failure {
                    snapshotHealth["ui_layout.json"] = .readFailed(reason: failure.localizedDescription)
                }
            }
            adoptLightweightSnapshot(bundle)
            if bundle.loadedAllSnapshots && availableSettingsFields.count == SettingsSnapshotRefreshOutcome.Field.allCases.count {
                noteRefreshSucceeded()
                refreshed = publishedApprovals
            } else if bundle.loadedAnySnapshot || !availableSettingsFields.isEmpty {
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
        await refreshFile("turn_summaries.json", owner: summariesRead) { (latest: TurnSummaryFile?) in
            guard let latest else {
                if let damage = snapshotHealth.damageSentence(for: ["turn_summaries.json"]) { syncError = damage }
                return false
            }
            turnSummaries = latest
            noteRefreshSucceeded()
            return true
        }
    }

    func refreshSnapshotStaleness() async {
        _ = await refreshFile("snapshot_staleness.json", owner: stalenessRead) { (markers: [String: String]?) in
            guard let markers else { return false }
            staleSnapshotGroups = NAMobileSnapshotGroup.stalenessMessages(markers)
            return true
        }
    }

    @discardableResult
    func refreshApprovalsSnapshot() async -> [ApprovalRequest]? {
        guard let snapshotDir else { return nil }
        let lifecycle = lifecycleGeneration
        let filename = "approvals.json"
        let read = await approvalsRead.read({
            async let latestOverview: SnapshotReading<WorkOverview> = Self.loadSnapshot(
                named: "work_overview.json", in: snapshotDir)
            let latest: SnapshotReading<MacSnapshotRead<[ApprovalRequest]>> = await Self.loadSnapshot(named: filename, in: snapshotDir)
            return (latest: latest, overview: await latestOverview)
        }, publish: { read in
            guard lifecycle == lifecycleGeneration, !Task.isCancelled else { return }
            applyWorkOverview(acceptSnapshot(read.overview, named: "work_overview.json"))
            if let latest = acceptSnapshot(read.latest, named: filename) {
                approvalsSnapshotLoaded = true
                approvals = orderedSnapshot(latest, file: filename, current: approvals)
                noteRefreshSucceeded()
            }
        })
        guard lifecycle == lifecycleGeneration, !Task.isCancelled, let latest = read.latest.value,
              latest.revision >= (snapshotReadRevisions[filename] ?? 0) else { return nil }
        return latest.value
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
        await refreshFile("work_activity.json", owner: workActivityRead) { (snapshot: MobileWorkActivitySnapshot?) in
            guard let snapshot else { return false }
            PhoneTurnActivity.shared.receive(snapshot)
            return true
        }
    }

    @discardableResult
    func refreshPages() async -> Bool {
        let read = await iCloudBridge.shared.readConversation(toTheEnd: true)
        await faces.settled()
        guard case .success = read else { return false }
        return !faces.keys.isEmpty
    }

    func refreshCatalogSnapshot() async -> Bool {
        await refreshFile("tools_snapshot.json", owner: catalogRead) { (tools: [MobileToolCatalogRecord]?) in
            guard tools != nil else { return false }
            noteRefreshSucceeded()
            return true
        }
    }

    @discardableResult
    func refreshKnowledgeGraphSnapshot() async -> Bool {
        guard let snapshotDir else { return false }
        let lifecycle = lifecycleGeneration
        let filename = "knowledge_graph.json"
        var refreshed = false
        _ = await graphRead.readPublishing({ () async -> SnapshotReading<KGEntityResponse> in
            await Self.loadSnapshot(named: filename, in: snapshotDir) { try KGEntityResponse($0) }
        }, publishIf: { read in
            guard lifecycle == lifecycleGeneration, !Task.isCancelled,
                  read.value != nil || read.health != nil else { return false }
            let previousDamage = snapshotHealth.damageSentence(for: [filename])
            let previousSummary = previousDamage == nil ? nil : snapshotHealth.damageSentence()
            if let snapshot = acceptSnapshot(read, named: filename) {
                knowledgeGraph = snapshot
                if let syncError, syncError == previousDamage || syncError == previousSummary {
                    self.syncError = snapshotHealth.damageSentence()
                }
                refreshed = true
            } else if let damage = snapshotHealth.damageSentence(for: [filename]) {
                syncError = damage
            }
            return true
        })
        return refreshed
    }

    @discardableResult
    func refreshDeskSnapshot() async -> Bool {
        await refreshFile("work_overview.json", owner: deskRead) { (overview: WorkOverview?) in
            guard let overview else {
                syncError = snapshotHealth.damageSentence() ?? "Desk is still syncing from the Mac. Try again in a moment."
                return false
            }
            applyWorkOverview(overview)
            noteRefreshSucceeded()
            return true
        }
    }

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
    func refreshRunsSnapshot() async -> Bool {
        await refreshFile("runs.json", owner: runsRead) { (latest: [RunRecord]?) in
            guard let latest else {
                syncError = snapshotHealth.damageSentence() ?? "Runs snapshot is still downloading from iCloud. Try again in a moment."
                return false
            }
            runs = latest
            noteRefreshSucceeded()
            return true
        }
    }

    func refreshChatSessionListSnapshot() async {
        _ = await iCloudBridge.shared.readConversation()
    }

    @discardableResult
    func refreshInboxSnapshot(recovery: DeviceSyncRecovery = .init()) async -> Bool {
        guard let snapshotDir else { return false }
        let lifecycle = lifecycleGeneration
        var refreshed = false
        _ = await inboxRead.read({
            async let latestOverview: SnapshotReading<WorkOverview> = Self.loadSnapshot(
                named: "work_overview.json", in: snapshotDir)
            let latest: SnapshotReading<MacSnapshotRead<[InboxItemRecord]>> = await Self.loadSnapshot(named: "inbox.json", in: snapshotDir)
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

    private func adoptLightweightSnapshot(_ bundle: LightweightSnapshotBundle) {
        if let v = acceptSnapshot(bundle.voicePreference, named: "voice_preference.json") { voicePreference = v }
        applyProviderState(providers: acceptSnapshot(bundle.providers, named: "providers.json"), surfaceModels: acceptSnapshot(bundle.surfaceModels,
            named: "model_preferences.json"))
    }

    private struct LightweightSnapshotBundle: Sendable {
        var voicePreference: SnapshotReading<MobileVoicePreference>
        var organismLivingStatus: SnapshotReading<OrganismLivingStatusFile>
        var providers: SnapshotReading<[ProviderInfo]>
        var surfaceModels: SnapshotReading<MacSnapshotRead<[String: NAProviderSurfaceSelection]>>
        var approvals: SnapshotReading<MacSnapshotRead<[ApprovalRequest]>>

        var loadedAnySnapshot: Bool {
            organismLivingStatus.value != nil ||
                providers.value != nil ||
                surfaceModels.value != nil ||
                approvals.value != nil
        }

        var loadedAllSnapshots: Bool {
            organismLivingStatus.value != nil && providers.value != nil
                && surfaceModels.value != nil && approvals.value != nil
        }
    }

    private func loadLightweightSnapshots(snapshotDir: URL, lifecycle: UInt64) async -> LightweightSnapshotBundle {
        async let settings: Void = readCoreSettings(in: snapshotDir, lifecycle: lifecycle)
        async let voicePreference: SnapshotReading<MobileVoicePreference> = Self.loadSnapshot(named: "voice_preference.json", in: snapshotDir)
        async let organismLivingStatus = readOrganismSnapshot(in: snapshotDir)
        async let providers: SnapshotReading<[ProviderInfo]> = Self.loadSnapshot(named: "providers.json", in: snapshotDir)
        async let surfaceModels: SnapshotReading<MacSnapshotRead<[String: NAProviderSurfaceSelection]>> = Self.loadSnapshot(
            named: "model_preferences.json", in: snapshotDir)
        async let approvals: SnapshotReading<MacSnapshotRead<[ApprovalRequest]>> = Self.loadSnapshot(named: "approvals.json", in: snapshotDir)
        await settings
        return await LightweightSnapshotBundle(
            voicePreference: voicePreference,
            organismLivingStatus: organismLivingStatus,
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
            await Self.loadSnapshot(named: "memory_proposals.json", in: snapshotDir)
        }, publish: { rows in
            guard lifecycle == lifecycleGeneration, !Task.isCancelled else { return }
            _ = acceptSnapshot(rows, named: "memory_proposals.json")
            published = true
        })
        return (inboxAccepted && proposals.value != nil, published && inboxAccepted)
    }

}
