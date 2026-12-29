import MacNerves
import MindCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import SenseCore
// Blueprint: | `NativeCognitionRuntime+Expectations.swift` | Refresh the organism's expectation horizon |


enum HorizonSource: CaseIterable, Sendable {
    case desk, memory, approvals, question, jobs, peers
    static let all = Set(HorizonSource.allCases)
    static let dated: [HorizonSource] = [.desk, .memory, .approvals, .question]
}

struct HorizonSources: Sendable {
    var epoch: UInt64?
    var dirty = HorizonSource.all
    var deadlines: [HorizonSource: Date] = [:]
    var settling = false
    var needsRefresh: Bool { settling || !dirty.isEmpty }
    var rows: [HorizonSource: [String]] = [:]
    var jobs: [Job]?
    var contacts: (identity: AgentContactIdentity, here: [String: Date])?
    var peer: (held: Set<String>, jobs: JSONValue, waits: Int)?

    struct Job: Sendable {
        let id, contact, agent, name: String
        let start: Date
        let ended, proofThrough: Date?
        let working: Bool
        let transition: OrganismHorizonRegister.PeerTransition?
    }

    mutating func due(_ source: HorizonSource, at date: Date, after now: Date) {
        if date > now { deadlines[source] = min(deadlines[source] ?? date, date) }
    }
}

extension NativeCognitionRuntime {
    static let horizonApprovalWindow: TimeInterval = 24 * 60 * 60
    static func horizonValenceGuess(for kind: OrganismHorizonSourceKind) -> Double {
        switch kind {
        case .statedPlan: return 0.25
        case .stagedApproval: return -0.20
        case .openQuestion: return -0.15
        case .peerReply: return 0.20
        }
    }


    func considerHorizonExpectations(runNow: Bool = false, reply: MindClockReply? = nil) {
        guard !isAdmissionClosed, sourceWakes.horizonReady, horizonRefreshTask == nil else {
            reply?(.init("held", "Horizon sources are not ready, a refresh is running, or the runtime is stopping.")); return
        }
        let at = now()
        if runNow { sourceWakes.horizon.dirty = HorizonSource.all }
        for (source, date) in sourceWakes.horizon.deadlines where date <= at {
            sourceWakes.horizon.dirty.insert(source)
        }
        guard sourceWakes.horizon.needsRefresh else { return }
        horizonRefreshTask = Task { [weak self] in
            guard let self else { reply?(.init("unavailable", "The runtime was released.")); return }
            let result = await self.refreshHorizonExpectations()
            if let reply { reply(result) } else { await self.beat(.horizon, result) }
            await self.finishHorizonRefresh()
        }
    }

    private func finishHorizonRefresh() async {
        horizonRefreshTask = nil
        await rescheduleResidualRepairDeadline()
    }

    private func refreshHorizonExpectations() async -> MindClockResult {
        await bootstrap()
        guard !isAdmissionClosed, !Task.isCancelled else { return .waiting("Horizon refresh is stopping.") }
        var dirty = sourceWakes.horizon.dirty
        sourceWakes.horizon.dirty.removeAll()
        sourceWakes.horizon.settling = false
        guard let body = await organismKernel.horizonReading() else {
            sourceWakes.horizon = HorizonSources(dirty: sourceWakes.horizon.dirty)
            return .off("the organism is disabled")
        }
        if sourceWakes.horizon.epoch != body.epoch {
            sourceWakes.horizon = HorizonSources(epoch: body.epoch, dirty: sourceWakes.horizon.dirty)
            dirty = HorizonSource.all
        }
        for source in dirty { sourceWakes.horizon.deadlines[source] = nil }
        let before = body.predictionLedger
        let at = now()
        let settled = OrganismHorizonRegister.settled(in: before)
        let open = before.predictions.values.count { $0.status == .pending && $0.horizon != nil }
        let composed = await composeHorizonSources(at: at, held: before, dirty: dirty)
        let expected = composed.tokens.count + composed.peerWaitCount
        let facing = !settled.isEmpty || open > 0 || expected > 0
        let incomplete = OrganismHorizonSourceKind.allCases.map(\.rawValue).filter { !composed.completeKinds.contains($0) }
        var result = MindClockResult(incomplete.isEmpty ? (facing ? "refreshed" : "nothing") : (facing ? "partial" : "unavailable"),
            "\(open) open, \(settled.count) settled, \(expected) expected"
                + (incomplete.isEmpty ? "." : "; \(incomplete.joined(separator: ", ")) unreadable or truncated, so what they hold stays open."), fields: [
            "open": .int(Int64(open)), "settled": .int(Int64(settled.count)),
            "expected": .int(Int64(expected)),
            "completeKinds": .array(composed.completeKinds.map(JSONValue.string)),
            "incompleteKinds": .array(incomplete.map(JSONValue.string))
        ], yield: open + settled.count + expected)
        guard facing || organismSaveFailed || body.pending else { return result }

        for row in settled {
            await announceHorizonResolution(row)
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
        sourceWakes.horizon.settling = !settled.isEmpty
        await ingestOrganismSignal(
            kind: .horizonRefresh,
            sourceOrgan: OrganismHorizonRegister.sourceOrgan,
            intensity: 0,
            metadata: metadata,
            persistSynchronously: false
        )
        sourceWakes.horizon.settling = false
        if let after = await organismKernel.horizonReading()?.predictionLedger {
            sourceWakes.horizon.settling = after.predictions.values.contains {
                $0.horizon != nil && $0.status != .pending && !unrecorded.contains($0)
            }
            if after == before, incomplete.isEmpty, settled.isEmpty { result.outcome = "nothing" }
        }
        return result
    }

    public func towardRead() async -> OrganismTowardRead? {
        await organismKernel.frozenRead(at: now()).toward
    }


    private func announceHorizonResolution(_ row: OrganismPrediction) async {
        guard let horizon = row.horizon, !horizon.label.isEmpty else { return }
        let label = horizon.label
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
        let moment = unsafe horizon.peerJobID == nil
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


    private func composeHorizonSources(at now: Date, held: OrganismPredictionLedger, dirty: Set<HorizonSource>) async
        -> (tokens: [String], completeKinds: [String], peerJobs: JSONValue?, peerWaitCount: Int) {
        for source in HorizonSource.dated where dirty.contains(source) || sourceWakes.horizon.rows[source] == nil {
            let rows = await datedSources(source, at: now)
            sourceWakes.horizon.rows[source] = rows
        }
        let rows = sourceWakes.horizon.rows
        let peer = peerReplySources(held: held, at: now, dirty: dirty)
        var complete: [OrganismHorizonSourceKind] = []
        if rows[.desk] != nil && rows[.memory] != nil { complete.append(.statedPlan) }
        if rows[.approvals] != nil { complete.append(.stagedApproval) }
        if rows[.question] != nil { complete.append(.openQuestion) }
        if peer.complete { complete.append(.peerReply) }
        let tokens = HorizonSource.dated.flatMap { rows[$0] ?? [] }
        return (tokens, complete.map(\.rawValue).sorted(), peer.jobs, peer.waitCount)
    }

    private func datedSources(_ source: HorizonSource, at now: Date) async -> [String]? {
        func token(_ kind: OrganismHorizonSourceKind, _ label: String, _ date: Date, concern: String? = nil) -> String? {
            let width = OrganismHorizonRegister.maximumHorizon
            for boundary in [date.addingTimeInterval(-width), date, Self.afterInclusiveBoundary(date.addingTimeInterval(width))] {
                sourceWakes.horizon.due(source, at: boundary, after: now)
            }
            guard abs(date.timeIntervalSince(now)) <= width else { return nil }
            return OrganismHorizonRegister.encodeSource(
                sourceKind: kind, label: label, valence: Self.horizonValenceGuess(for: kind), dueAt: date, concern: concern)
        }
        switch source {
        case .memory:
            guard let plans = try? await MemoryStore.resolvedStorage(dataRoot: dataRoot).standingPlans(at: now) else { return nil }
            return plans.compactMap { plan in
                guard let due = plan.due else { return nil }
                sourceWakes.horizon.due(source, at: min(plan.expires ?? due.dayEnds, due.dayEnds), after: now)
                return token(.statedPlan, plan.words, due.at)
            }
        case .desk:
            guard let state = try? await DeskStore(dataRoot: dataRoot).liveState() else { return nil }
            return state.items.compactMap { item in
                guard !item.status.isTerminal, let raw = item.deferUntil?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !raw.isEmpty, let until = DeskSequencing.parseDeferStamp(raw), until > now else { return nil }
                return token(.statedPlan, item.title, until)
            }
        case .approvals:
            guard let pending = try? await ApprovalInbox(root: dataRoot).list(filter: .pending) else { return nil }
            return pending.compactMap { record in
                guard let created = DeskClock.parseISO(record.createdAt) else { return nil }
                let concern = record.action == CognitiveSubstrate.careLifeApprovalAction
                    ? Self.careLifeCardCareID(record).map { "care:" + $0.uuidString } : nil
                return token(.stagedApproval, record.action, created.addingTimeInterval(Self.horizonApprovalWindow), concern: concern)
            }
        case .question:
            guard let open = await substrate.openCompletion(at: now) else { return [] }
            sourceWakes.horizon.due(source, at: Self.afterInclusiveBoundary(open.expiresAt), after: now)
            return [token(.openQuestion, "an-answer", open.expiresAt, concern: open.careID.map { "care:" + $0.uuidString })].compactMap { $0 }
        case .jobs, .peers: return nil
        }
    }

    private func peerReplySources(held: OrganismPredictionLedger, at now: Date, dirty: Set<HorizonSource>)
        -> (jobs: JSONValue?, waitCount: Int, complete: Bool) {
        let heldIDs = Set(held.predictions.values.compactMap { $0.status == .pending ? $0.horizon?.peerJobID : nil })
        if dirty.contains(.peers) { sourceWakes.horizon.contacts = nil }
        if dirty.contains(.jobs) || sourceWakes.horizon.jobs == nil {
            sourceWakes.horizon.jobs = try? AgentJobStore(dataRoot: dataRoot).jobs().map { job in
                let end: OrganismHorizonRegister.PeerTransition?
                var ended = job.endedAt
                switch job.state {
                case .working where job.ending == .finished:
                    end = .satisfied
                    ended = job.attempt?.ending?.at
                case .working: end = nil
                case .needsYou: end = job.awaitingRelayReport ? .satisfied : .close
                case .done, .delivered: end = .satisfied
                case .failed: end = .violated
                case .stopped:
                    end = job.stoppedByHer != true && (job.stoppedByHer == false || job.restored == true) ? .violated : .close
                }
                return HorizonSources.Job(id: job.id, contact: job.contact, agent: job.agent, name: job.name,
                    start: job.startedAt, ended: ended, proofThrough: job.endedAt, working: job.state == .working, transition: end)
            }
            sourceWakes.horizon.peer = nil
        }
        guard let jobs = sourceWakes.horizon.jobs else { return (nil, 0, false) }
        if !dirty.contains(.peers), let peer = sourceWakes.horizon.peer, peer.held == heldIDs { return (peer.jobs, peer.waits, true) }
        sourceWakes.horizon.peer = nil
        let needsPeers = !heldIDs.isEmpty || jobs.contains { $0.contact != AgentJob.own && $0.working }
        if needsPeers, sourceWakes.horizon.contacts == nil, let peers = try? AgentPeerStore(dataRoot: dataRoot).list() {
            let identity = AgentContactIdentity(contacts: peers)
            var here: [String: Date] = [:]
            for peer in peers {
                guard let stamp = peer.provenInboundAt, let at = NativeTimestampFormat.parseISO8601FractionalFirst(stamp) else { continue }
                if at > now { sourceWakes.horizon.due(.peers, at: at, after: now); continue }
                let who = identity.canonical("peer:" + peer.id)
                here[who] = max(here[who] ?? at, at)
            }
            sourceWakes.horizon.contacts = (identity, here)
        }
        let contacts = sourceWakes.horizon.contacts
        var tokens: [JSONValue] = [], waits = 0
        for job in jobs where job.contact != AgentJob.own {
            var end = job.transition, ended = job.ended
            if let contacts, let at = contacts.here[contacts.identity.canonical(job.agent)], at > job.start, at <= (job.proofThrough ?? now) {
                end = .satisfied
                ended = at
            }
            if let end {
                guard heldIDs.contains(job.id) else { continue }
                tokens.append(.string(OrganismHorizonRegister.encodePeerEnd(
                    contactID: job.contact, jobID: job.id, transition: end, endedAt: ended)))
            } else if contacts != nil {
                tokens.append(.string(OrganismHorizonRegister.encodePeerWait(contactID: job.contact, jobID: job.id,
                    label: job.name, startedAt: job.start, valence: Self.horizonValenceGuess(for: .peerReply))))
                waits += 1
            }
        }
        let missing = heldIDs.subtracting(jobs.map(\.id)).sorted()
        let update = JSONValue.object(["updates": .array(tokens), "missing": .array(missing.map(JSONValue.string))])
        let complete = !needsPeers || contacts != nil
        if complete { sourceWakes.horizon.peer = (heldIDs, update, waits) }
        return (update, waits, complete)
    }
}
