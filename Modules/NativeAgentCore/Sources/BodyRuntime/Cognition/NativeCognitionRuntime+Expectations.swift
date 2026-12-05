import MacNerves
import MindCore
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
// Blueprint: | `NativeCognitionRuntime+Expectations.swift` | Refresh the organism's expectation horizon |



/// Keep reentrancy and coalesced dirtiness here; the refresh signal must not invalidate its own sources.
extension NativeCognitionRuntime {


    /// Approval age supplies an attention horizon because the inbox has no expiry; it imposes no deadline on the user.
    static let horizonApprovalWindow: TimeInterval = 24 * 60 * 60
    static func horizonValenceGuess(for kind: OrganismHorizonSourceKind) -> Double {
        switch kind {
        case .statedPlan: return 0.25
        case .stagedApproval: return -0.20
        case .openQuestion: return -0.15
        case .peerReply: return 0.20
        }
    }


    /// Detach source reads from the residual deadline so disk work cannot delay signal ingestion.
    func considerHorizonExpectations(runNow: Bool = false, reply: MindClockReply? = nil) {
        guard !isAdmissionClosed, sourceWakes.horizonReady, horizonRefreshTask == nil else {
            reply?(.init("held", "Horizon sources are not ready, a refresh is running, or the runtime is stopping.")); return
        }
        if let due = sourceWakes.horizonNextAt, due <= now() { sourceWakes.horizonDirty = true }
        guard runNow || sourceWakes.horizonDirty else { return }
        horizonRefreshTask = Task { [weak self] in
            guard let self else { reply?(.init("unavailable", "The runtime was released.")); return }
            let result = await self.refreshHorizonExpectationsIfDue()
            if let reply { reply(result) } else { await self.beat(.horizon, result) }
            await self.finishHorizonRefresh()
        }
    }

    private func finishHorizonRefresh() async {
        horizonRefreshTask = nil
        await rescheduleResidualRepairDeadline()
    }

    @discardableResult
    func refreshHorizonExpectationsIfDue() async -> MindClockResult {
        guard !isAdmissionClosed, !Task.isCancelled, !sourceWakes.horizonRunning else { return .waiting("Horizon refresh is running or stopping.") }
        sourceWakes.horizonRunning = true
        sourceWakes.horizonDirty = false
        sourceWakes.horizonNextAt = nil
        defer { sourceWakes.horizonRunning = false }
        return await refreshHorizonExpectations()
    }


    /// Announce settled ledger rows before refresh prunes them so a crash cannot lose their felt moment.
    /// Deterministic IDs make a repeated announcement inert under the substrate's duplicate guard.
    @discardableResult
    func refreshHorizonExpectations() async -> MindClockResult {
        await bootstrap()
        guard let body = await organismKernel.exportPersistentState() else {
            return .off("the organism is disabled")
        }
        let before = body.predictionLedger
        let at = now()
        let settled = OrganismHorizonRegister.settled(in: before)
        let open = OrganismHorizonRegister.open(in: before)
        let composed = await composeHorizonSources(at: at, held: before)
        let expected = composed.tokens.count + composed.peerWaitCount
        // With no open, settled or expected rows, send no signal so a quiet machine stays idle.
        let facing = !settled.isEmpty || !open.isEmpty || expected > 0
        let incomplete = OrganismHorizonSourceKind.allCases.map(\.rawValue).filter { !composed.completeKinds.contains($0) }
        var result = MindClockResult(incomplete.isEmpty ? (facing ? "refreshed" : "nothing") : (facing ? "partial" : "unavailable"),
            "\(open.count) open, \(settled.count) settled, \(expected) expected"
                + (incomplete.isEmpty ? "." : "; \(incomplete.joined(separator: ", ")) unreadable or truncated, so what they hold stays open."), fields: [
            "open": .int(Int64(open.count)), "settled": .int(Int64(settled.count)),
            "expected": .int(Int64(expected)),
            "completeKinds": .array(composed.completeKinds.map(JSONValue.string)),
            "incompleteKinds": .array(incomplete.map(JSONValue.string))
        ], yield: open.count + settled.count + expected)
        guard facing else { return result }

        for row in settled {
            await announceHorizonResolution(row, at: at)
        }

        var unrecorded: [OrganismPrediction] = []
        do {
            let details = try settled.compactMap { try HorizonViolation.detail($0, epoch: body.epoch) }
            if !details.isEmpty { try await ExperienceStore.at(dataRoot).note(details, durable: true) }
        } catch {
            unrecorded = settled.filter { $0.status == .violated }
            result = .init("unavailable", "Could not retain horizon violations: \(error.localizedDescription)", fields: result.fields)
        }
        let acknowledged = settled.filter { !unrecorded.contains($0) }
        var metadata: [String: JSONValue] = [
            OrganismHorizonRegister.metadataKey: .array(composed.tokens.map(JSONValue.string)),
            OrganismHorizonRegister.epochKey: .string(String(body.epoch)),
            OrganismHorizonRegister.acknowledgedKey: .array(acknowledged.map { .string(OrganismHorizonRegister.settlementVersion($0)) }),
        ]
        metadata[OrganismHorizonRegister.peerJobsKey] = composed.peerJobs
        await ingestOrganismSignal(
            kind: .horizonRefresh,
            sourceOrgan: OrganismHorizonRegister.sourceOrgan,
            // Keep activation at its floor because horizon refresh must remain chemically inert.
            intensity: 0,
            metadata: metadata,
            persistSynchronously: false
        )
        // Refresh prunes announced rows and expires horizons without verdicts; retain one coalesced follow-up to feel waiting.
        if let after = await organismKernel.exportPersistentState()?.predictionLedger,
           OrganismHorizonRegister.settled(in: after).contains(where: { !unrecorded.contains($0) }) {
            sourceWakes.horizonDirty = true
        }
        return result
    }

    public func towardRead() async -> OrganismTowardRead? {
        await organismKernel.frozenRead(at: now()).toward
    }


    /// Distinguish waiting from the other resolution states because expiry without a reply is not a verdict.
    /// Use the register's resolution-path label for stakes admission and retain only opaque subject identity.
    private func announceHorizonResolution(_ row: OrganismPrediction, at date: Date) async {
        guard let horizon = row.horizon,
              let label = OrganismHorizonRegister.displayLabel(for: row, at: date) else { return }
        let phase: String
        let summary: String
        let feltValence: Double
        let feltArousal: Double
        switch row.status {
        case .satisfied:
            phase = "relief"
            summary = "Relief — \(label) came round before I had to keep holding it."
            feltValence = 0.35
            feltArousal = 0.15
        case .violated:
            phase = "disappointment"
            summary = "Disappointment — \(label) was the thing I was looking toward, and it fell through."
            feltValence = -0.35
            feltArousal = 0.4
        case .expired:
            phase = "waiting"
            summary = "Still waiting on \(label). The moment came and went."
            feltValence = -0.18
            feltArousal = 0.2
        case .pending:
            return
        }
        let moment = horizon.peerJobID == nil
            ? String(format: "%.0f", row.lastUpdatedAt.timeIntervalSince1970.rounded(.towardZero) + 0)
            : phase
        var metadata: [String: JSONValue] = [
            "feltValence": .double(feltValence),
            "feltArousal": .double(feltArousal),
            "resolutionKind": .string(phase),
            "horizonSource": .string(horizon.sourceKind.rawValue),
            "horizonSubject": .string(label),
        ]
        if let concern = horizon.concern {
            metadata[OrganismSemanticExpectation.mintMetadataKey] = .object([
                OrganismSemanticExpectation.concernField: .string(concern),
            ])
        }
        let event = CognitiveEvent(
            // Derive IDs from the moment and resolution so repeated reads cannot create repeated felt events.
            id: "horizon:\(row.id):\(moment)",
            kind: .organismResolutionFelt,
            subject: CognitiveSubjectReference(
                type: "organism_horizon",
                id: horizon.sourceKind == .statedPlan || horizon.peerJobID != nil
                    || (horizon.sourceKind == .stagedApproval && horizon.concern != nil)
                    ? row.id : "\(horizon.sourceKind.rawValue):\(horizon.label)",
                label: OrganismHorizonRegister.resolutionPathLabel
            ),
            sourceClass: .observed,
            occurredAt: row.lastUpdatedAt,
            summary: summary,
            importance: 0.6,
            metadata: metadata
        )
        if horizon.peerJobID != nil {
            await substrate.ingest(event)
        } else if await substrate.ingestResident(event).accepted {
            scheduleDirtyMicrocycle(
                reason: "horizon_resolution:\(phase)"
            )
        }
    }


    struct HorizonSourceReading: Sendable {
        let kind: OrganismHorizonSourceKind
        let rows: [(token: String, dueAt: Date)]
        let complete: Bool

        static func unavailable(_ kind: OrganismHorizonSourceKind) -> HorizonSourceReading {
            HorizonSourceReading(kind: kind, rows: [], complete: false)
        }
    }

    private func composeHorizonSources(
        at now: Date, held: OrganismPredictionLedger
    ) async -> (tokens: [String], completeKinds: [String], peerJobs: JSONValue?, peerWaitCount: Int) {
        async let statedPlans = statedPlanSources(at: now)
        async let stagedApprovals = stagedApprovalSources(at: now)
        async let openQuestions = openQuestionSources(at: now)
        let readings: [HorizonSourceReading] = [
            await statedPlans,
            await stagedApprovals,
            await openQuestions,
        ]
        let peer = peerReplySources(held: held)
        var rows = readings.flatMap { reading in
            reading.rows.map { (token: $0.token, dueAt: $0.dueAt, kind: reading.kind) }
        }
        rows.sort { lhs, rhs in
            if lhs.dueAt != rhs.dueAt { return lhs.dueAt < rhs.dueAt }
            return lhs.token < rhs.token
        }
        let truncatedKinds = Set(rows.dropFirst(OrganismHorizonRegister.maximumOpen).map(\.kind.rawValue))
        var completeKinds = readings.filter { $0.complete && !truncatedKinds.contains($0.kind.rawValue) }.map(\.kind.rawValue)
        if peer.jobs != nil { completeKinds.append(OrganismHorizonSourceKind.peerReply.rawValue) }
        return (
            // Cap nearest-first before metadata bounds so truncation cannot choose sources by composition order instead of due time.
            rows.prefix(OrganismHorizonRegister.maximumOpen).map(\.token),
            completeKinds.sorted(),
            peer.jobs,
            peer.waitCount
        )
    }

    /// Preserve source time: already-late evidence cannot manufacture anticipation that never existed.
    /// Refresh existing overdue horizons but open no new ones; reject only times outside the register's week.
    private func horizonDue(natural: Date, at now: Date) -> Date? {
        // Keep exact seven-day eligibility boundaries because a source can enter or leave the window without a write.
        let width = OrganismHorizonRegister.maximumHorizon
        for boundary in [natural.addingTimeInterval(-width), natural, Self.afterInclusiveBoundary(natural.addingTimeInterval(width))] where boundary > now {
            sourceWakes.horizonNextAt = min(sourceWakes.horizonNextAt ?? boundary, boundary)
        }
        guard abs(natural.timeIntervalSince(now)) <= OrganismHorizonRegister.maximumHorizon else {
            return nil
        }
        return natural
    }

    private func token(
        _ kind: OrganismHorizonSourceKind,
        label: String,
        natural: Date,
        at now: Date,
        concern: String? = nil
    ) -> (token: String, dueAt: Date)? {
        guard let due = horizonDue(natural: natural, at: now) else { return nil }
        return (
            OrganismHorizonRegister.encodeSource(
                sourceKind: kind,
                label: label,
                valence: Self.horizonValenceGuess(for: kind),
                dueAt: due,
                concern: concern
            ),
            due
        )
    }

    private func statedPlanSources(at now: Date) async -> HorizonSourceReading {
        let desk = await deskDeferralSources(at: now)
        let atoms = await datedMemorySources(at: now)
        // Deduplicate each feed by source identity before the shared cap: Desk names and unnamed atoms' whole-second due instants.
        return HorizonSourceReading(
            kind: .statedPlan,
            rows: desk.rows + atoms.rows,
            complete: desk.complete && atoms.complete
        )
    }

    /// Collapse unnamed memory plans by whole-second instant; labels stay empty so prose cannot masquerade as canonical names.
    private func datedMemorySources(at now: Date) async -> (rows: [(token: String, dueAt: Date)], complete: Bool) {
        guard let records = try? await SwiftNativeMemoryV2.resolvedOwner(dataRoot: dataRoot).listMemory(kind: nil) else {
            // An unreadable store cannot prove that every plan came round.
            return ([], false)
        }
        var seen: Set<String> = []
        var out: [(token: String, dueAt: Date)] = []
        for record in records {
            guard (record.status ?? "active") == "active" else { continue }
            guard let due = MemoryDueDateStamp.dueAt(in: record.extras) else { continue }
            guard let token = token(.statedPlan, label: "", natural: due, at: now) else { continue }
            guard seen.insert(OrganismHorizonRegister.rowID(
                sourceKind: .statedPlan, label: "", dueAt: due
            )).inserted else { continue }
            out.append(token)
        }
        return (out, true)
    }

    private func deskDeferralSources(at now: Date) async -> (rows: [(token: String, dueAt: Date)], complete: Bool) {
        // The Desk's own read decides: its op-log and base reads treat only "no such file" as never written (complete and empty);
        // any other failure (permission, I/O, damage) throws, and an unreadable Desk is incomplete.
        guard let state = try? await SwiftNativeDeskStore(dataRoot: dataRoot).liveState() else {
            return ([], false)
        }
        var seen: Set<String> = []
        var out: [(token: String, dueAt: Date)] = []
        for item in state.items {
            guard item.status != .done, item.status != .canceled else { continue }
            guard let raw = item.deferUntil?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty,
                  let until = DeskSequencing.parseDeferStamp(raw),
                  until > now else { continue }
            guard let token = token(.statedPlan, label: item.title, natural: until, at: now) else {
                continue
            }
            guard seen.insert(OrganismHorizonRegister.rowID(
                sourceKind: .statedPlan, label: item.title, dueAt: until
            )).inserted else { continue }
            out.append(token)
        }
        return (out, true)
    }

    /// Use the approval action as its label; title and reason are content and cannot cross here.
    private func stagedApprovalSources(at now: Date) async -> HorizonSourceReading {
        let inbox = SwiftNativeApprovalInbox(root: dataRoot)
        guard let pending = try? await inbox.list(filter: .pending) else {
            return .unavailable(.stagedApproval)
        }
        var out: [(token: String, dueAt: Date)] = []
        for record in pending {
            guard let created = DeskClock.parseISO(record.createdAt) else { continue }
            let concern = record.action == CognitiveSubstrate.careLifeApprovalAction
                ? Self.careLifeCardCareID(record).map { "care:" + $0.uuidString } : nil
            guard let token = token(
                .stagedApproval,
                label: record.action,
                natural: created.addingTimeInterval(Self.horizonApprovalWindow),
                at: now,
                concern: concern
            ) else { continue }
            out.append(token)
        }
        return HorizonSourceReading(kind: .stagedApproval, rows: out, complete: true)
    }

    /// Keep the unanswered completion's horizon fixed at slot opening so a reply remains distinguishable from aging out.
    private func openQuestionSources(at now: Date) async -> HorizonSourceReading {
        // The substrate slot inventory is complete, but absence cannot distinguish reply from aging out.
        guard let open = await substrate.openCompletion(at: now),
              let token = token(
                  .openQuestion,
                  label: "an-answer",
                  natural: open.expiresAt,
                  at: now,
                  concern: open.careID.map { "care:" + $0.uuidString }
              ) else {
            return HorizonSourceReading(kind: .openQuestion, rows: [], complete: true)
        }
        return HorizonSourceReading(kind: .openQuestion, rows: [token], complete: true)
    }

    private func peerReplySources(
        held: OrganismPredictionLedger
    ) -> (jobs: JSONValue?, waitCount: Int) {
        guard let jobs = try? AgentJobStore(dataRoot: dataRoot).jobs() else { return (nil, 0) }
        let heldIDs = Set(held.predictions.values.filter { $0.status == .pending }.compactMap { $0.horizon?.peerJobID })
        let missing = heldIDs.subtracting(jobs.map(\.id)).sorted()
        var tokens: [String] = []
        var waitCount = 0
        for job in jobs where !job.isOwn {
            let end: OrganismHorizonRegister.PeerTransition
            switch job.state {
            case .working:
                tokens.append(OrganismHorizonRegister.encodePeerWait(
                    contactID: job.contact, jobID: job.id, label: job.name, startedAt: job.startedAt,
                    valence: Self.horizonValenceGuess(for: .peerReply)
                ))
                waitCount += 1
                continue
            case .needsYou: end = .close
            case .done, .delivered: end = .satisfied
            case .failed: end = .violated
            case .stopped:
                end = job.stoppedByHer != true
                    && (job.stoppedByHer == false || job.restored == true) ? .violated : .close
            }
            guard heldIDs.contains(job.id) else { continue }
            tokens.append(OrganismHorizonRegister.encodePeerEnd(
                contactID: job.contact, jobID: job.id, transition: end, endedAt: job.endedAt
            ))
        }
        return (.object(["updates": .array(tokens.map(JSONValue.string)),
                         "missing": .array(missing.map(JSONValue.string))]), waitCount)
    }
}
