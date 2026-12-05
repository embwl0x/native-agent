import SenseCore
import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import DeskCore
import ProviderRouting
import MindCore
// Blueprint: | `REMConsolidator.swift` | `REMConsolidator`, `runWeeklyREM`: weekly claim, verified proposals and settlement |


public enum REMConstants {
    public static let minimumEvidenceCount: Int = 2
    public static let _REM_MAX_PROPOSALS: Int = 5
    public static let _REM_APPROVED_GROWTH_CHAR_CAP: Int = 20_000
    public static let _REM_GROWTH_EVICT_CHARS: Int = 5_000
    public static let _REM_ARCHIVE_DAYS: Int = 14
    public static let _REM_PROPOSAL_TEXT_CAP: Int = 180
    public static let whatChangedCap: Int = 200
}


public actor REMConsolidator {
    let dataRoot: URL
    let personaRoot: URL
    let llm: any LLMClient
    private let gate: DreamREMGatePolicy
    let clock: @Sendable () -> Date
    /// Without a stager retain unstamped proposals for the next pass rather than inventing approval.
    private let stageApproval: REMApprovalStager?

    public init(
        dataRoot: URL = PersistenceCore.defaultDataRoot(),
        personaRoot: URL,
        llm: any LLMClient,
        gate: DreamREMGatePolicy = DreamREMGatePolicy(),
        clock: @escaping @Sendable () -> Date = { Date() },
        stageApproval: REMApprovalStager? = nil
    ) {
        self.dataRoot = dataRoot
        self.personaRoot = personaRoot
        self.llm = llm
        self.gate = gate
        self.clock = clock
        self.stageApproval = stageApproval
    }


    public func runWeeklyREM(force: Bool = false) async throws -> REMReport {
        // Use wall time for report duration and the injected clock for weekly semantics.
        let runStartedAt = Date()
        try await checkREMEnabled(runStartedAt: runStartedAt)
        let now = clock()
        guard let runReservation = try await reserveREMRun(runStartedAt: runStartedAt) else {
            return await reportREMAlreadyRunning(runStartedAt: runStartedAt)
        }
        defer { runReservation.release() }

        // Only undo a reservation acquired by this invocation; earlier failures still need durable run records.
        var rollback: (@Sendable () async -> Void)?
        do {
            try Task.checkCancellation()

            // Validate tombstone authority before weekly claims or effects so corrupt rejection state cannot be treated as empty.
            let tombStore = REMTombstoneStore(dataRoot: dataRoot)
            _ = try await tombStore.loadAll()

            let store = REMProposalStore(dataRoot: dataRoot)
            // Validate eviction evidence before marker claims or staging so malformed history cannot leave new effects for a retry.
            let growthProposalRows = try store.loadAllStrictly()
            switch try await claimWeeklyREM(force: force, now: now, store: store, runStartedAt: runStartedAt) {
            case .skipped(let report): return report
            case .reserved(let restore): rollback = restore
            }

            let evidence = try await readREMDreamEvidence()
            let (kept, tombSkips) = try await selectREMProposals(evidence: evidence, tombStore: tombStore)
            let appendReceipt: REMProposalStore.AppendReceipt
            (appendReceipt, rollback) = try await appendREMProposals(kept, store: store, rollback: rollback)
            let (evicted, moved) = try await settleREMEffects(store: store, resolver: evidence.resolver,
                growthProposalRows: growthProposalRows)
            let unavailableSections = evidence.unavailableSections
            let report = try await assembleREMReport(appendReceipt: appendReceipt, tombSkips: tombSkips,
                evicted: evicted, moved: moved, kept: kept, evidence: evidence, store: store)
            // A partial read fails its pass; release only this claim and only before durable proposals.
            if !unavailableSections.isEmpty, let release = rollback {
                await release()
                rollback = nil
            }
            await persistRunReport(
                outcome: report.outcome,
                reason: unavailableSections.isEmpty ? nil : "dream_evidence_unavailable",
                report: report,
                startedAt: runStartedAt
            )
            return report
        } catch {
            if let rollback {
                await rollback()
            }
            FileHandle.standardError.write(Data("REMConsolidator: run failed: \(error)\n".utf8))
            await persistRunReport(
                outcome: .failed,
                reason: Self.runFailureReason(error),
                error: error,
                startedAt: runStartedAt
            )
            throw error
        }
    }

    private enum WeeklyREMClaim {
        case skipped(REMReport)
        case reserved(@Sendable () async -> Void)
    }

    typealias ReadableDream = (entry: DreamEntry, readableSections: [DreamClaimSection<DreamClaim>])
    private typealias REMDreamEvidence = (entries: [ReadableDream], unavailableSections: [String],
        resolver: ConversationHistory.ExperienceResolver, identities: [String: String],
        reflectionMaterial: [String: CognitiveReflectionCause], sourcePeers: [String]?)

    private func checkREMEnabled(runStartedAt: Date) async throws {
        guard gate.remEnabled else {
            let error = DreamREMCycleError.cycleDisabled(
                error: "rem_cycle_disabled",
                detail: DreamREMGatePolicy.remDisabledDetail
            )
            await persistRunReport(
                outcome: .disabled,
                reason: "rem_cycle_disabled",
                error: error,
                startedAt: runStartedAt
            )
            throw error
        }
    }

    private func reserveREMRun(runStartedAt: Date) async throws -> DreamRunReservation? {
        // Keep concurrent passes excluded even when force bypasses weekly freshness.
        let bodyDir = dataRoot.appendingPathComponent("body", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: bodyDir, withIntermediateDirectories: true)
        let runReservation: DreamRunReservation?
        do {
            runReservation = try DreamRunReservation.acquire(
                at: bodyDir.appendingPathComponent(".rem_run.lock"))
        } catch {
            await persistRunReport(
                outcome: .failed,
                reason: "rem_reservation_error",
                error: error,
                startedAt: runStartedAt
            )
            throw error
        }
        return runReservation
    }

    private func reportREMAlreadyRunning(runStartedAt: Date) async -> REMReport {
        FileHandle.standardError.write(Data(
            "REMConsolidator: another REM pass holds the run reservation — skipping\n".utf8
        ))
        let report = REMReport(
            proposalsGenerated: 0,
            evidenceDatesMin: REMConstants.minimumEvidenceCount,
            tombstoneSkips: 0, growthMDEvicted: 0, archivedEntries: 0,
            skipReason: "already_running"
        )
        await persistRunReport(
            outcome: report.outcome,
            reason: "rem_already_running",
            report: report,
            startedAt: runStartedAt
        )
        return report
    }

    private func claimWeeklyREM(force: Bool, now: Date, store: REMProposalStore, runStartedAt: Date) async throws -> WeeklyREMClaim {
        // Claim weekly exclusion before distillation; it is not completion proof.
        // Release failed claims only before durable proposals; later work retains IDs and terminal evidence in the run ledger.
        let markerURL = dataRoot
            .appendingPathComponent("body", isDirectory: true)
            .appendingPathComponent("last_weekly_rem_run")
        // Claims can restore only their locked predecessor; failed exclusion forbids work.
        let claimToken = "\(ISO8601DateFormatter().string(from: now)) \(UUID().uuidString)"
        let reservation = await reserveOncePerPeriod(at: markerURL, stamp: claimToken) { stored in
            if force { return false }
            guard let stored else { return false }
            guard let firstToken = stored.split(separator: " ", maxSplits: 1).first,
                  let priorRun = ISO8601DateFormatter().date(
                    from: String(firstToken).trimmingCharacters(in: .whitespacesAndNewlines)
                  ) else {
                throw PersistenceCoreError.ioFailure(
                    "weekly REM marker is malformed: \(markerURL.path)"
                )
            }
            return now.timeIntervalSince(priorRun) < 6 * 86_400
        }
        switch reservation {
        case .alreadyReserved:
            FileHandle.standardError.write(Data(
                "REMConsolidator: weekly REM already claimed within 6 days — skipping\n".utf8
            ))
            // Catch up unstaged pending approvals even on a fresh-marker skip so existing work cannot wait another week.
            try await stagePendingUnstagedRows(store, resolver: ConversationHistory.ExperienceResolver(dataRoot: dataRoot))
            let report = REMReport(
                proposalsGenerated: 0,
                evidenceDatesMin: REMConstants.minimumEvidenceCount,
                tombstoneSkips: 0, growthMDEvicted: 0, archivedEntries: 0,
                skipReason: "weekly_reservation_fresh"
            )
            await persistRunReport(
                outcome: report.outcome,
                reason: "weekly_reservation_fresh",
                report: report,
                startedAt: runStartedAt
            )
            return .skipped(report)
        case .failed(let error):
            FileHandle.standardError.write(Data(
                "REMConsolidator: weekly reservation failed closed: \(error)\n".utf8
            ))
            throw error
        case .reserved(_, let restore):
            return .reserved(restore)
        }
    }

    private func readREMDreamEvidence() async throws -> REMDreamEvidence {
        // Unreadable sections stay active for repair; age cannot remove them from the next pass.
        let pendingEntries = try FileBackedDreamDiary(dataRoot: dataRoot).entriesSince(nil)
        var entries: [ReadableDream] = []
        var unavailableSections: [String] = []
        var entrySources: [String: [String]] = [:]
        for var entry in pendingEntries {
            guard let content = entry.content else {
                unavailableSections.append("dream_diary/\(entry.filename ?? entry.date): content unavailable")
                continue
            }
            let sections = DreamEntryProvenance.readClaims(in: content)
            unavailableSections += sections.compactMap { section in
                section.unavailable.map { "dream_diary/\(entry.filename ?? entry.date): \($0)" }
            }
            let readable = sections.filter { $0.unavailable == nil }
            guard !readable.isEmpty else { continue }
            entry.content = readable.map(\.content).joined(separator: "\n")
            entrySources[entry.filename ?? entry.date] = Array(Set(readable.flatMap { $0.claims.flatMap(\.provenance.sourceRefs) })).sorted()
            entries.append((entry, readable))
        }
        let sourceRefs = Set(entrySources.values.flatMap { $0 })
        let resolver = ConversationHistory.ExperienceResolver(dataRoot: dataRoot)
        let resolved = try await resolver.resolve(for: Array(sourceRefs), includingSourceRows: true)
        let identities = resolved.identities
        var reflectionMaterial = try await DreamEntryProvenance.resolveSources(sourceRefs, dataRoot: dataRoot,
            messages: resolved.messages)
        for (entry, _) in entries {
            if let content = entry.content {
                let sources = entrySources[entry.filename ?? entry.date] ?? []
                var cause = CognitiveReflectionCause(text: content,
                    sources: sources, material: reflectionMaterial)
                cause.sourcePeerIds = DreamEntryProvenance.peerIds(in: content)
                reflectionMaterial["dream_diary/\(entry.filename ?? "\(entry.date).md")"] = cause
            }
        }
        let sourcePeers = CognitiveReflectionCause.unionPeerIds(entries.map { entry, _ in
            reflectionMaterial["dream_diary/\(entry.filename ?? "\(entry.date).md")"]?.sourcePeerIds
        })

        return (entries, unavailableSections, resolver, identities, reflectionMaterial, sourcePeers)
    }

    private func selectREMProposals(evidence: REMDreamEvidence, tombStore: REMTombstoneStore) async throws
        -> (kept: [REMProposalRow], tombSkips: Int) {
        let growthBody = try readGrowthBody()
        let contextDocs = try await readDreamPersonaDocs(
            dataRoot: dataRoot, personaRoot: personaRoot, surface: "rem", preview: false
        )
        let bypassSystem = try Self.remBypassSystemPrompt(contextDocs: contextDocs)
        let entries = evidence.entries
        guard !entries.isEmpty else { return ([], 0) }
        let distilled = try await consolidate(
            entries: entries, growthBody: growthBody, identities: evidence.identities, reflectionMaterial: evidence.reflectionMaterial, tombStore: tombStore,
            system: bypassSystem, surface: "rem", systemGrowthBody: contextDocs["GROWTH.md"])
        let parseErrors = distilled.parseErrors
        let evidenceDrops = distilled.evidenceDateDrops
        let targetDrops = distilled.targetMismatchDrops
        let passageDrops = distilled.passageDrops
        if !parseErrors.isEmpty || evidenceDrops > 0 || targetDrops > 0 || passageDrops > 0 {
            let msg = "REMConsolidator: distill drops — parseErrors=\(parseErrors.count) "
                + "evidenceDateDrops=\(evidenceDrops) targetMismatchDrops=\(targetDrops) "
                + "unverifiedPassageDrops=\(passageDrops) "
                + "(kept \(distilled.boundProposals) of the LLM's output)\n"
                + parseErrors.map { "  parse: \($0)\n" }.joined()
            FileHandle.standardError.write(Data(msg.utf8))
        }
        if distilled.boundProposals == 0 {
            let zeroMsg = "REMConsolidator: LLM distillation yielded ZERO usable proposals over "
                + "\(entries.count) diary entries — check the drops above; an empty week "
                + "should be the model returning {\"proposals\": []}, not a parse casualty.\n"
            FileHandle.standardError.write(Data(zeroMsg.utf8))
        }
        return (distilled.proposals, distilled.tombstoneSkips)
    }

    private func appendREMProposals(_ kept: [REMProposalRow], store: REMProposalStore, rollback: (@Sendable () async -> Void)?) async throws
        -> (REMProposalStore.AppendReceipt, (@Sendable () async -> Void)?) {
        try Task.checkCancellation()
        let saved: Result<(REMProposalStore.AppendReceipt, (@Sendable () async -> Void)?), Error> = await settle { [rollback] in
            do {
                let appendReceipt = try await store.appendPendingWithReceipt(kept)
                return .success((appendReceipt, appendReceipt.appended > 0 ? nil : rollback))
            } catch { return .failure(error) }
        }
        return try saved.get()
    }

    private func settleREMEffects(store: REMProposalStore, resolver: ConversationHistory.ExperienceResolver,
                                  growthProposalRows: [REMProposalRow]) async throws -> (evicted: Int, moved: Int) {
        // Stage and stamp under the shared owner so retries cannot create duplicate cards; failed stages remain owed.
        try Task.checkCancellation()
        var stagingFailure: (any Error)?
        do { try await stagePendingUnstagedRows(store, resolver: resolver) }
        catch let stopped as CancellationError { throw stopped }
        catch { stagingFailure = error }

        do {
            try Task.checkCancellation()
            let evicted = try await runGrowthEviction(proposalRows: growthProposalRows)

            try Self.emitREMPinsIndex(dataRoot: dataRoot)

            try Task.checkCancellation()
            let moved = try await archiveDreams()
            if let stagingFailure { throw stagingFailure }

            return (evicted, moved)
        } catch let stopped as CancellationError {
            throw stagingFailure ?? stopped
        }
    }

    private func assembleREMReport(appendReceipt: REMProposalStore.AppendReceipt, tombSkips: Int, evicted: Int, moved: Int,
                                   kept: [REMProposalRow], evidence: REMDreamEvidence, store: REMProposalStore) async throws -> REMReport {
        let (entries, unavailableSections, _, _, reflectionMaterial, sourcePeers) = evidence
        let dweltOnKept = kept.filter { $0.support == .dweltOn }.count
        let unavailableKept = kept.filter { $0.support == .provenanceUnavailable }.count
        var report = REMReport(
            proposalsGenerated: appendReceipt.appended,
            evidenceDatesMin: REMConstants.minimumEvidenceCount,
            tombstoneSkips: tombSkips,
            growthMDEvicted: evicted,
            archivedEntries: moved,
            personaTargetDrops: appendReceipt.droppedByTarget.isEmpty
                ? nil : appendReceipt.droppedByTarget,
            passageBoundDrops: appendReceipt.droppedOverBound.isEmpty
                ? nil : appendReceipt.droppedOverBound,
            dweltOnKept: dweltOnKept == 0 ? nil : dweltOnKept,
            provenanceUnavailableKept: unavailableKept == 0 ? nil : unavailableKept
        )
        report.unavailableDreamSections = unavailableSections.isEmpty ? nil : unavailableSections
        let keptIds = Set(kept.map(\.id))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let committed = try await store.loadAllStrictly().filter { keptIds.contains($0.id) }
        report.reflectionMaterial = committed.isEmpty ? [:] : reflectionMaterial
        for row in committed {
            let sources = (row.supportingPassages ?? []).flatMap { passage in
                passage.sourceRefs + entries.filter { $0.entry.date == passage.dreamDate }
                    .map { "dream_diary/\($0.entry.filename ?? "\($0.entry.date).md")" }
            }
            var cause = CognitiveReflectionCause(
                text: String(decoding: try encoder.encode(row), as: UTF8.self),
                sources: sources, material: report.reflectionMaterial)
            cause.sourcePeerIds = sourcePeers
            report.reflectionMaterial["rem_proposal:\(row.id)"] = cause
        }
        return report
    }

    /// Write a bounded counter-only run summary so a quiet completed week remains distinguishable from a missed invocation.
    private func persistRunReport(
        outcome: REMRunReportPayload.Outcome,
        reason: String? = nil,
        report: REMReport? = nil,
        error: (any Error)? = nil,
        startedAt: Date
    ) async {
        let payload = REMRunReportPayload(
            outcome: outcome,
            reason: reason,
            report: report
        )
        let output: String
        if let data = try? JSONEncoder().encode(payload),
           let encoded = String(data: data, encoding: .utf8) {
            output = encoded
        } else {
            // Keep an explicit encoding-failure sentinel if the scalar payload ever stops encoding.
            output = "{\"schemaVersion\":\"rem.run_report.v1\",\"outcome\":\"failed\",\"reason\":\"report_encoding_failed\"}"
        }
        await RunLedger.append(
            kind: "rem_weekly_consolidation",
            status: outcome.rawValue,
            output: output,
            error: error.map { String(describing: $0) },
            createdAt: startedAt,
            durationSeconds: max(0, Date().timeIntervalSince(startedAt)),
            dataRoot: dataRoot
        )
    }

    private nonisolated static func runFailureReason(_ error: any Error) -> String {
        if case DreamREMCycleError.cycleDisabled(let code, _) = error {
            return code
        }
        if error is CancellationError {
            return "cancelled"
        }
        return "execution_failed"
    }


    private func readGrowthBody() throws -> String {
        let url = personaRoot.appendingPathComponent("GROWTH.md")
        do { return try SwiftNativePersonaEngine.readPersonaDocument(at: url) }
        catch {
            throw PersonaEngineError.rootUnreadable(
                reason: "cannot read \(url.path): \(error.localizedDescription). Repair or restore this document before continuing."
            )
        }
    }

    fileprivate static func remBypassSystemPrompt(
        contextDocs: [String: String]
    ) throws -> String {
        return try completionPolicy("rem-proposal", section: "system", arguments: [renderDreamPersonaDocs(contextDocs)])
    }


    /// Repair committed work without generating another proposal set.
    public func repairPendingWork() async throws -> Int {
        guard gate.remEnabled else {
            throw DreamREMCycleError.cycleDisabled(error: "rem_cycle_disabled", detail: DreamREMGatePolicy.remDisabledDetail)
        }
        let directory = dataRoot.appendingPathComponent("body", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let reservation = try DreamRunReservation.acquire(at: directory.appendingPathComponent(".rem_run.lock")) else {
            throw ToolFailureError("REM is still running; its repair remains owed until the current pass ends.", effects: .none)
        }
        defer { reservation.release() }
        try await stagePendingUnstagedRows(REMProposalStore(dataRoot: dataRoot),
            resolver: ConversationHistory.ExperienceResolver(dataRoot: dataRoot))
        return try await archiveDreams()
    }

    private func archiveDreams() async throws -> Int {
        do {
            let moved = try await DreamArchiver(dataRoot: dataRoot).archiveOlderThan(
                daysOld: REMConstants._REM_ARCHIVE_DAYS, now: clock())
            await RepairOwed.settle(dataRoot, operation: "rem.archive",
                evidence: .init(source: "dream_diary/archive", id: NativeTimestampFormat.fractionalZulu(clock()))).value
            return moved
        } catch let stopped as CancellationError {
            throw stopped
        } catch {
            await RepairOwed.owe(dataRoot, id: "rem-archive-repair:" + UUID().uuidString, kind: .run,
                operation: "rem.archive", owner: "dream_diary archival",
                words: "REM archival failed: \(error.localizedDescription)",
                nextCall: ToolFailureError.call("app", ["action": .string("mind.rem"), "args": .object(["repair": .bool(true)])])).value
            throw error
        }
    }

    private func stagePendingUnstagedRows(_ store: REMProposalStore, resolver: ConversationHistory.ExperienceResolver) async throws {
        try await store.stagePendingApprovals({ [stageApproval] row, experiences in
            try Task.checkCancellation()
            guard let stageApproval else {
                throw ToolFailureError("REM approval staging has no connected owner.", effects: .none)
            }
            return try await stageApproval(row, experiences)
        }, resolver: resolver)
    }


    /// Share pin derivation across REM, decisions and persona invalidation.
    public static func emitREMPinsIndex(dataRoot: URL) throws {
        // Hold the proposal lock across derivation so an older rebuild cannot publish over a newer approval.
        try CredentialFileLock.withLock(dataRoot.appendingPathComponent("rem_proposals.jsonl")) {
            try emitREMPinsIndexLocked(dataRoot: dataRoot)
        }
    }

    private static func emitREMPinsIndexLocked(dataRoot: URL) throws {
        let pinsURL = dataRoot.appendingPathComponent("rem_pins.json")
        // Read through the store so approvals compacted into its base remain pinned.
        let rows = try REMProposalStore(dataRoot: dataRoot).loadAllStrictly()
        let approved = rows.filter {
            $0.status == "approved" && REMProposalStore.supportsProposalTarget($0.targetDoc)
        }
        // Retain a pin only while its approved lesson remains a standalone live entry.
        let personaRoot = PersistenceCore.defaultPersonaRoot(dataRoot: dataRoot)
        var out: [String: [REMPin]] = [:]
        if !approved.isEmpty {
            let doc = "GROWTH.md"
            let url = personaRoot.appendingPathComponent(doc)
            let document: String
            do {
                document = try SwiftNativePersonaEngine.readPersonaDocument(at: url)
            } catch {
                throw PersistenceCoreError.ioFailure(
                    "REM pins could not be derived from \(url.path): \(error.localizedDescription). "
                        + "Preserve the existing index and repair the document before rebuilding pins.")
            }
            let live = approved.filter { Self.pinIsLive($0.proposalText, inDocument: document) }
            let sorted = live.sorted { $0.createdAt > $1.createdAt }.prefix(3)
            out[doc] = sorted.map { REMPin(id: $0.id, text: $0.proposalText, createdAt: $0.createdAt) }
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .prettyPrinted]
        let data = try enc.encode(out)
        try SwiftNativePersistenceCore.writeDataAtomicDurable(data, to: pinsURL)
    }

    static func pinIsLive(_ text: String, inDocument document: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return REMGrowthWriter.containsEntryParagraph(document, trimmed)
    }


}
