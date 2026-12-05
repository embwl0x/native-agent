import Foundation
import PersistenceCore
import NativeAgentShared
import struct NativeAgentShared.MemoryRecord
import NativeAgentCore
import MindCore
import MacNerves
import DeskCore
import SenseCore
import ProviderRouting
import AVFAudio
// Blueprint: | `MacSyncEngine+SnapshotProjections.swift` | Phone source reads and projections of work, memory, Inspector and runtime state. |

extension MacSyncEngine {
    func readSnapshotSources(
        _ pass: MacSyncSnapshotPass, api: NativeAgentEngine,
        includeHeavySnapshots: Bool, includeMemories: Bool, includeTranscriptSnapshots: Bool
    ) async throws -> MacSyncSnapshotReads {
        // Keep expensive inventory and readout projections out of the idle timer; explicit demand rebuilds them.
        async let sessionsTask = api.transcripts.list()
        async let healthTask = api.doctor.readHealth()
        async let memProposalsTask = api.pendingMemoryProposals()
        async let organismTask = self.organismLivingStatusSnapshot()
        async let overviewTask = api.workOverview()
        async let skillsTask: DeviceSyncSnapshotRows? = {
            guard includeHeavySnapshots else { return nil }
            return try await api.tools.refreshSkills()
        }()
        async let memoriesTask: [MemoryRecord]? = {
            guard includeHeavySnapshots || includeMemories else { return nil }
            let records = try await api.memory.activeMemories()
            let now = Date()
            return records.filter { record in
                MemoryRecordDisclosurePolicy.classify(record, at: now)?.permits(surface: "ios", personaID: nil) == true
                    && Self.memoryPhoneFields(record).allSatisfy { ContextSecretContentPolicy.redactedFragment($0) == $0 }
            }.map(MemoryRecord.init(phoneRow:))
        }()
        async let connectorsTask: [MobileConnectorSnapshot]? = {
            guard includeHeavySnapshots else { return nil }
            return try await api.connectors.mobileConnectors()
        }()
        async let toolCatalogTask: [MobileToolCatalogRecord]? = {
            guard includeHeavySnapshots else { return nil }
            return try await api.mobileToolCatalog()
        }()
        async let providersTask: (providers: DeviceSyncSnapshotRows, routing: ProviderRoutingSnapshot)? = {
            guard includeHeavySnapshots else { return nil }
            return try await api.providers.list()
        }()

        func recordFetchFailure(_ label: String, _ error: Error) { pass.recordFetchFailure(label, error) }
        func recordGroupSkip(_ label: String, _ reason: String) { pass.recordGroupSkip(label, reason) }

        var jobEvidence: [DeskExecutionEvidence]?
        var skills: DeviceSyncSnapshotRows?
        var memories: [MemoryRecord]?
        var connectors: [MobileConnectorSnapshot]?
        var toolCatalog: [MobileToolCatalogRecord]?
        var sessions: [ChatSession]?
        do { sessions = try await sessionsTask } catch {
            recordFetchFailure("sessions", error)
            recordGroupSkip("pinned_chat_sessions", "sessions unavailable: \(error.localizedDescription)")
            if includeTranscriptSnapshots {
                recordGroupSkip("chat_transcripts", "sessions unavailable: \(error.localizedDescription)")
            }
        }
        var health: RuntimeHealth?
        do { health = try await healthTask } catch { recordFetchFailure("health", error) }
        var memProposals: DeviceSyncSnapshotRows?
        do { memProposals = try await memProposalsTask } catch { recordFetchFailure("memory_proposals", error) }
        var organismLivingStatus = await organismTask
        let (overview, deskItems, approvals, inbox, evidenceRows) = await overviewTask
        do { jobEvidence = try evidenceRows.get() } catch { recordFetchFailure("jobs", error) }
        if let deskItems, overview.unavailable.isEmpty {
            organismLivingStatus.needsUser = overview.needsYouCount > 0
            organismLivingStatus.needsAttention = (organismLivingStatus.needsAttention ?? false)
                || deskItems.contains { $0.status == .blocked }
        } else {
            // Replace an unreadable Desk projection with an unavailable marker so stale counters cannot appear current.
            nativeLog("[MacSyncEngine] overview read incomplete, publishing explicit status: \(overview.unavailable.joined(separator: "; "))")
        }
        organismLivingStatus = Self.organismLivingStatusAfterDeskRead(
            organismLivingStatus,
            deskReadSucceeded: deskItems != nil && overview.unavailable.isEmpty
        )
        var providers: (providers: DeviceSyncSnapshotRows, routing: ProviderRoutingSnapshot)?
        if includeHeavySnapshots {
            do { skills = try await skillsTask } catch { recordFetchFailure("skills_snapshot", error) }
        }
        if includeHeavySnapshots || includeMemories {
            do { memories = try await memoriesTask } catch { recordFetchFailure("memories", error) }
        }
        if includeHeavySnapshots {
            do { connectors = try await connectorsTask } catch { recordFetchFailure("connectors", error) }
            do { toolCatalog = try await toolCatalogTask } catch {
                recordFetchFailure("tools_snapshot", error)
            }
            // Provider catalog refresh is expensive, so publish only on demand.
            do { providers = try await providersTask } catch { recordFetchFailure("providers", error) }
        }
        return MacSyncSnapshotReads(sessions: sessions, health: health, memProposals: memProposals,
            organismLivingStatus: organismLivingStatus, overview: overview, deskItems: deskItems,
            approvals: approvals, inbox: inbox, jobEvidence: jobEvidence, skills: skills, memories: memories,
            connectors: connectors, toolCatalog: toolCatalog, providers: providers)
    }

    func writeWorkSnapshots(
        _ reads: MacSyncSnapshotReads, _ pass: MacSyncSnapshotPass, api: NativeAgentEngine, repairFiles: Set<String>
    ) async throws {
        let snapshotDir = pass.snapshotDir
        let (overview, deskItems, jobEvidence) = (reads.overview, reads.deskItems, reads.jobEvidence)
        let (skills, toolCatalog, memories) = (reads.skills, reads.toolCatalog, reads.memories)
        let (approvals, inbox) = (reads.approvals, reads.inbox)
        func recordFetchFailure(_ label: String, _ error: Error) { pass.recordFetchFailure(label, error) }
        func recordGroupSkip(_ label: String, _ reason: String) { pass.recordGroupSkip(label, reason) }
        func writeData(_ data: Data, to filename: String) async {
            await publish(.built(data), to: filename)
        }
        func write<T: Encodable & Sendable>(_ value: T, to filename: String) async { await passWrite(value, to: filename, pass) }
        func publish(_ build: SnapshotGroupBuild, to filename: String) async { await passPublish(build, to: filename, pass) }

        await publish(await helpersSnapshotData(), to: "helpers_agents.json")
        do {
            let mobileOverview = try await MobileSnapshotBuilder.shared.state(
                overview, storedAt: snapshotDir.appendingPathComponent("work_overview.json"),
                rebuilding: repairFiles.contains("work_overview.json"), clock: MobileSnapshotBuilder.CapturedClock.self,
                retainingClocks: {
                    $0.capturedAt = $1.capturedAt
                }, stamp: { value, previous, now in
                    let changedAt: Date
                    if let previous {
                        guard let prior = NativeTimestampFormat.parseISO8601(previous.capturedAt) else {
                            throw CocoaError(.fileReadCorruptFile)
                        }
                        changedAt = max(now, prior.addingTimeInterval(0.001))
                    } else { changedAt = now }
                    value.capturedAt = NativeTimestampFormat.fractionalZulu(changedAt)
                })
            await publish(await MobileSnapshotBuilder.shared.encodeOverview(mobileOverview), to: "work_overview.json")
        } catch { recordFetchFailure("work_overview", error) }
        if let deskItems {
            do {
                let projection = try await MobileSnapshotBuilder.shared.desk(deskItems, evidence: jobEvidence)
                await writeData(projection.data, to: "desk.json")
                // Publish omissions explicitly; received row count cannot prove what the bounds dropped.
                await write(
                    MobileDeskProjectionReport(
                        totalRows: deskItems.count,
                        includedRows: projection.included
                    ),
                    to: "desk_bounds.json"
                )
                let readingCopies = try await MobileSnapshotBuilder.shared
                    .deskReadingCopies(deskItems)
                await writeData(readingCopies.data, to: "desk_details.json")
            } catch {
                recordFetchFailure("desk", error)
            }
        }
        if let skills { await write(skills, to: "skills_snapshot.json") }
        if let toolCatalog { await write(toolCatalog, to: "tools_snapshot.json") }
        if let memories { await write(memories, to: "memories.json") }
        async let personalityFetch: PersonalityProfile? = {
            do { return try await api.persona.loadProfile() } catch {
                nativeLog("[MacSyncEngine] snapshot fetch failed for personality — keeping last good file: %@", "\(error)")
                return nil
            }
        }()
        async let approvalsData: SnapshotGroupBuild = self.nativeApprovalsSnapshotData(approvals)
        async let inboxData: SnapshotGroupBuild = self.nativeInboxSnapshotData(inbox)
        let (personalityProfile, approvalsRaw, inboxRaw) = await (
            personalityFetch,
            approvalsData,
            inboxData
        )
        do { await writeData(try await api.trust.snapshotData(), to: "trust_policy.json") }
        catch { recordFetchFailure("trust_policy", error) }
        do {
            await write(try await api.macIntegration.macIntegrationPermissionsSnapshot(), to: "mac_integration_permissions.json")
        } catch {
            recordFetchFailure("mac_integration_permissions", error)
        }
        await write(api.layout.availability, to: "ui_layout.json")
        let voiceName = VoicePreference.name()
        let nativeVoice = VoicePreference.nativeVoice(identifier: voiceName)
        await write(MobileVoicePreference(name: voiceName, quiet: VoicePreference.quiet(),
                    nativeIdentifier: nativeVoice?.identifier, nativeName: nativeVoice?.name, nativeLanguage: nativeVoice?.language),
                    to: "voice_preference.json")
        if let personalityProfile {
            await write(personalityProfile, to: "personality.json")
        } else {
            recordGroupSkip("personality", "native personality snapshot unavailable")
        }
        await publish(approvalsRaw, to: "approvals.json")
        await publish(inboxRaw, to: "inbox.json")
    }

    func writeRuntimeSnapshots(
        _ reads: MacSyncSnapshotReads, _ pass: MacSyncSnapshotPass, api: NativeAgentEngine,
        includeHeavySnapshots: Bool, includeTranscriptSnapshots: Bool, repairFiles: Set<String>
    ) async throws {
        let snapshotDir = pass.snapshotDir
        let (connectors, sessions, health) = (reads.connectors, reads.sessions, reads.health)
        let (organismLivingStatus, memProposals, providers) = (reads.organismLivingStatus, reads.memProposals, reads.providers)
        func recordFetchFailure(_ label: String, _ error: Error) { pass.recordFetchFailure(label, error) }
        func recordGroupSkip(_ label: String, _ reason: String) { pass.recordGroupSkip(label, reason) }
        func writeData(_ data: Data, to filename: String) async {
            await publish(.built(data), to: filename)
        }
        func write<T: Encodable & Sendable>(_ value: T, to filename: String) async { await passWrite(value, to: filename, pass) }
        func publish(_ build: SnapshotGroupBuild, to filename: String) async { await passPublish(build, to: filename, pass) }

        if includeHeavySnapshots {
            // Share Inspector's persisted projection so phone summaries cannot diverge.
            async let turnSummariesData: Data? = api.trace.summaryData()
            async let knowledgeGraphData: SnapshotGroupBuild = self.nativeKnowledgeGraphSnapshotData()
            async let runsFetch: [RunRecord]? = {
                let rows = try? await api.runs.refresh(dataRoot: api.dataRoot)
                if rows == nil {
                    nativeLog("[MacSyncEngine] runs ledger unreadable — keeping last good runs.json")
                }
                return rows
            }()
            let (turnSummariesRaw, knowledgeGraphRaw, runsAll) = await (
                turnSummariesData,
                knowledgeGraphData,
                runsFetch
            )
            await publish(
                turnSummariesRaw.map(SnapshotGroupBuild.built) ?? .skipped("turn traces unreadable or incomplete"),
                to: Self.turnSummariesSnapshotFilename)
            await publish(knowledgeGraphRaw, to: "knowledge_graph.json")
            if let runsAll {
                @Sendable func clip(_ raw: String?, _ cap: Int) -> String? {
                    guard let raw else { return nil }
                    let s = TurnSecretRedactor.redactText(raw)
                    guard s.count > cap else { return s }
                    return String(s.prefix(cap)) + "… [clipped for sync]"
                }
                let runsData = await MobileSnapshotBuilder.shared.build { () -> SnapshotGroupBuild in
                    let encoder = TurnSummaryComputer.makeEncoder()
                    let recent = runsAll
                        .sorted { $0.createdAt > $1.createdAt }
                        .prefix(50)
                        .map { run -> RunRecord in
                            var r = run
                            r.prompt = clip(r.prompt, 2_000)
                            r.output = clip(r.output, 4_000)
                            r.error = clip(r.error, 2_000)
                            return r
                        }
                    do {
                        let bounded = try EncodedPrefix.largestPrefix(
                            count: recent.count, maximumEncodedBytes: 6 * 1024 * 1024,
                            encode: { try encoder.encode(Array(recent.prefix($0))) }
                        )
                        guard recent.isEmpty || bounded.included > 0 else { return .skipped("Run snapshot exceeds 6 MiB") }
                        return .built(bounded.data)
                    } catch { return .skipped(error.localizedDescription) }
                }
                await publish(runsData, to: "runs.json")
            } else {
                recordGroupSkip("runs", "run ledger unavailable or unreadable")
            }
        }
        if let connectors { await write(connectors, to: "connectors.json") }
        // Failed session reads cannot blank dependent pinned chats or transcripts.
        if let sessions {
            await write(sessions, to: "sessions.json")
            let navigation = api.transcripts.navigation(for: sessions)
            await write(navigation, to: "pinned_chat_sessions.json")
            if includeTranscriptSnapshots {
                do {
                    let transcriptSessions = try transcriptSnapshotSessions(from: sessions, navigation: navigation)
                    let transcripts = try await chatTranscriptSnapshots(for: transcriptSessions, api: api)
                    await passPublish(.built(transcripts), to: "chat_transcripts.json", pass, alreadyWireBytes: true)
                } catch {
                    recordGroupSkip("chat_transcripts", error.localizedDescription)
                }
            }
        }
        if let health {
            do {
                let mobileHealth = try await MobileSnapshotBuilder.shared.health(
                    health, storedAt: snapshotDir.appendingPathComponent("health.json"),
                    rebuilding: repairFiles.contains("health.json"))
                await writeData(mobileHealth, to: "health.json")
            } catch { recordFetchFailure("health", error) }
        }
        await publish(await telegramSnapshotData(in: snapshotDir, rebuilding: repairFiles.contains("telegram.json")), to: "telegram.json")
        do {
            let mobileOrganism = try await MobileSnapshotBuilder.shared.state(
                organismLivingStatus, storedAt: snapshotDir.appendingPathComponent(Self.organismLivingStatusSnapshotFilename),
                rebuilding: repairFiles.contains(Self.organismLivingStatusSnapshotFilename),
                clock: MobileSnapshotBuilder.GeneratedClock.self,
                retainingClocks: { $0.generatedAt = $1.generatedAt }, stamp: { value, previous, now in
                    value.generatedAt = previous.map { max(now, $0.generatedAt.addingTimeInterval(1)) } ?? now
                })
            await write(mobileOrganism, to: Self.organismLivingStatusSnapshotFilename)
        } catch { recordFetchFailure("organism_living_status", error) }
        if let memProposals { await write(memProposals, to: "memory_proposals.json") }
        await write([JSONValue](), to: "training_proposals.json")
        if let providers { await write(providers.providers, to: "providers.json") }

        if includeHeavySnapshots {
            await publish(
                await self.modelPreferencesSnapshotData(providers?.routing),
                to: "model_preferences.json"
            )
        }
    }

    private func passWrite<T: Encodable & Sendable>(_ value: T, to filename: String, _ pass: MacSyncSnapshotPass) async {
        await writeSnapshot(value, to: filename, in: pass.snapshotDir,
            lifecycleGeneration: pass.lifecycleGeneration, readRevision: pass.readRevision,
            changed: &pass.committedSnapshots, skipped: &pass.skippedSnapshotGroups,
            attempted: &pass.attemptedSnapshotGroups)
    }

    private func passPublish(
        _ build: SnapshotGroupBuild, to filename: String, _ pass: MacSyncSnapshotPass,
        alreadyWireBytes: Bool = false
    ) async {
        await writeSnapshot(build, to: filename, in: pass.snapshotDir,
            lifecycleGeneration: pass.lifecycleGeneration, readRevision: pass.readRevision,
            changed: &pass.committedSnapshots, skipped: &pass.skippedSnapshotGroups,
            attempted: &pass.attemptedSnapshotGroups, alreadyWireBytes: alreadyWireBytes)
    }

    struct MacSyncSnapshotReads {
        let sessions: [ChatSession]?
        let health: RuntimeHealth?
        let memProposals: DeviceSyncSnapshotRows?
        let organismLivingStatus: OrganismLivingStatusFile
        let overview: WorkOverview
        let deskItems: [DeskItem]?
        let approvals: Result<[ApprovalRequest], Error>
        let inbox: Result<[InboxItemRecord], Error>
        let jobEvidence: [DeskExecutionEvidence]?
        let skills: DeviceSyncSnapshotRows?
        let memories: [MemoryRecord]?
        let connectors: [MobileConnectorSnapshot]?
        let toolCatalog: [MobileToolCatalogRecord]?
        let providers: (providers: DeviceSyncSnapshotRows, routing: ProviderRoutingSnapshot)?
    }

    private func nativeApprovalsSnapshotData(_ read: Result<[ApprovalRequest], Error>) async -> SnapshotGroupBuild {
        let approvals: [ApprovalRequest]
        do { approvals = try read.get() } catch {
            return .skipped("approval store unreadable: \(error.localizedDescription)")
        }
        do { return .built(try await MobileSnapshotBuilder.shared.encode(approvals)) } catch {
            return .skipped("approvals could not be encoded: \(error.localizedDescription)")
        }
    }

    private func nativeInboxSnapshotData(_ read: Result<[InboxItemRecord], Error>) async -> SnapshotGroupBuild {
        let items: [InboxItemRecord]
        do { items = try read.get() } catch {
            return .skipped("inbox unreadable: \(error.localizedDescription)")
        }
        return await buildInboxSnapshot(items)
    }

    func buildInboxSnapshot(_ items: [InboxItemRecord]) async -> SnapshotGroupBuild {
        do {
            let projection = try await MobileSnapshotBuilder.shared.inbox(items)
            if !items.isEmpty, projection.included == 0 {
                return .skipped("mobile inbox rows exceeded the bounded projection budget")
            }
            if projection.included < items.count {
                nativeLog(
                    "[MacSyncEngine] mobile inbox projection bounded rows=%d total=%d bytes=%d",
                    projection.included,
                    items.count,
                    projection.data.count
                )
            }
            return .built(projection.data)
        } catch {
            return .skipped("inbox could not be encoded: \(error.localizedDescription)")
        }
    }

    private func nativeKnowledgeGraphSnapshotData() async -> SnapshotGroupBuild {
        do {
            return .built(try await sync.owner.knowledgeGraphSnapshotData())
        } catch {
            nativeLog(
                "[MacSyncEngine] canonical knowledge graph unreadable — keeping last good snapshot: %@",
                String(describing: error)
            )
            return .skipped("knowledge graph unreadable: \(error.localizedDescription)")
        }
    }

    func organismLivingStatusSnapshot() async -> OrganismLivingStatusFile {
        guard let snapshot = await sync.cognition?.organismSnapshot() else { return Self.noMindLivingStatus() }
        return await MobileSnapshotBuilder.shared.build { Self.organismLivingStatusSnapshot(from: snapshot) }
    }

    /// No mind runs before setup has finished or after a reset closed it: the phone is told so, never shown a calm or stale body. The file is the
    /// same on every pass while no mind runs, so it publishes once.
    nonisolated static func noMindLivingStatus() -> OrganismLivingStatusFile {
        var status = OrganismLivingStatusFile(generatedAt: .distantPast, enabled: false, posture: "off", bodyLine: nil, behaviorLine: "off",
            needsUser: false, needsAttention: nil, signalCount: 0, lastSignalAt: nil,
            body: OrganismLivingBodyFile(macAwake: true, iPhoneReachable: false, providersHealthy: false, memoryHealthy: false, dreamHealthy: false,
                toolHandsAvailable: false, approvalChannelsOpen: false, notificationPathHealthy: nil, resourcePressure: "unknown"),
            counters: OrganismLivingCountersFile(fieldNodes: 0, pendingPredictions: 0, dreamRepairs: 0),
            availability: .unavailable)
        status.markUnavailable(reason: "mind_not_started")
        return status
    }

    nonisolated static func organismLivingStatusSnapshot(
        from snapshot: OrganismSnapshot
    ) -> OrganismLivingStatusFile {
        let posture = OrganismBehaviorPosture.from(snapshot: snapshot)
        let behaviorLine = posture?.summaryLine ?? "off"
        return OrganismLivingStatusFile(
            generatedAt: snapshot.generatedAt,
            enabled: snapshot.enabled,
            posture: posture?.posture ?? (snapshot.enabled ? "steady" : "off"),
            bodyLine: snapshot.projectedBodyLine,
            behaviorLine: behaviorLine,
            needsUser: false,
            needsAttention: LivingAttentionPolicy.organismNeedsAttention(snapshot),
            signalCount: snapshot.signalCount,
            lastSignalAt: snapshot.lastSignalAt,
            body: OrganismLivingBodyFile(
                macAwake: snapshot.bodySchema.macAwake,
                iPhoneReachable: snapshot.bodySchema.iPhoneReachable,
                providersHealthy: snapshot.bodySchema.providersHealthy,
                memoryHealthy: snapshot.bodySchema.memoryHealthy,
                dreamHealthy: snapshot.bodySchema.dreamHealthy,
                toolHandsAvailable: snapshot.bodySchema.toolHandsAvailable,
                approvalChannelsOpen: snapshot.bodySchema.approvalChannelsOpen,
                notificationPathHealthy: snapshot.bodySchema.notificationPathHealthy,
                resourcePressure: snapshot.bodySchema.resourcePressure.rawValue
            ),
            counters: OrganismLivingCountersFile(
                fieldNodes: snapshot.fieldSummary.nodeCount,
                pendingPredictions: snapshot.predictionSummary.pendingCount,
                dreamRepairs: snapshot.dreamRepairSummary.receiptCount
            ),
            availability: snapshot.enabled ? .live : .disabled
        )
    }

    /// Failed Desk reads replace complete mobile status so stale state cannot appear healthy; disabled organism snapshots stay disabled.
    nonisolated static func organismLivingStatusAfterDeskRead(
        _ status: OrganismLivingStatusFile,
        deskReadSucceeded: Bool
    ) -> OrganismLivingStatusFile {
        guard !deskReadSucceeded, status.enabled else { return status }
        var unavailable = status
        unavailable.markUnavailable(reason: "desk_status_unavailable")
        return unavailable
    }

    private func modelPreferencesSnapshotData(_ routing: ProviderRoutingSnapshot?) async -> SnapshotGroupBuild {
        guard let routing else { return .skipped("model preferences unreadable: provider settings unavailable") }
        do { return .built(try await MobileSnapshotBuilder.shared.modelPreferences(routing)) }
        catch {
            return .skipped("model preferences could not be encoded: \(error.localizedDescription)")
        }
    }

    /// Inspect each source fragment before encoding; only fields the deployed phone record actually carries belong here.
    private nonisolated static func memoryPhoneFields(_ record: MindCore.MemoryRecord) -> [String] {
        [record.id, record.layer, record.text, record.sourceRunId, record.status, record.createdAt, record.updatedAt].compactMap { $0 }
            + (record.tags ?? [])
    }
}
