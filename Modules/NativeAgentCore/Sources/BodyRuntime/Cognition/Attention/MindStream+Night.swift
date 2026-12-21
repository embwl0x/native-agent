import SenseCore
import MindCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MindStream+Night.swift` | Night and rest admission, cognition settlement and handoff; every night runs on the mind's own turn, whoever asked for it; its dreams reach the mind through the record, as the owed happenings their publication posts, never handed over in memory. |

extension MindStream {
    public func rest(_ attended: Attended) async {
        guard !closed else { await giveBack(attended); return }
        await held { await self.restHeld(attended) }
    }

    private func restHeld(_ attended: Attended) async {
        guard !closed, !Task.isCancelled else { await giveBack(attended); return }
        guard let nightWork else {
            await giveBack(attended)
            await RepairOwed.owe(dataRoot, id: "night-owner", kind: .run, operation: "night", owner: "attention",
                words: "The night owner is not installed; the happening remains owed.", tap: "Restore the mind stream's night owner.").value
            return
        }
        await nightWork(attended)
    }

    public enum NightOutcome: Sendable {
        case started(at: Date)
        case stopped(at: Date)
        case alreadyRunning(since: Date)
        case failed(cause: String)
    }

    public func night(attended: Attended? = nil, run: @escaping @Sendable (Turn, Date) async -> JSONValue) async -> NightOutcome {
        guard !closed else {
            if let attended { await giveBack(attended) }
            return .failed(cause: "The mind is closed; no night begins.")
        }
        let id = UUID()
        let task = Task<NightOutcome, Never> {
            let outcome = await self.admitNightWork(attended: attended, run: run)
            self.retire(id)
            return outcome
        }
        work[id] = Task {
            await withTaskCancellationHandler { _ = await task.value } onCancel: { task.cancel() }
        }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private func admitNightWork(attended: Attended?, run: @escaping @Sendable (Turn, Date) async -> JSONValue) async -> NightOutcome {
        while let admission = nightAdmission, !closed, !Task.isCancelled {
            await admission.park()
        }
        guard !closed else {
            if let attended { await giveBack(attended) }
            return .failed(cause: "The mind is closed; no night begins.")
        }
        guard !Task.isCancelled else {
            if let attended { await giveBack(attended) }
            return .failed(cause: "The sleep request stopped before admission.")
        }
        if let began = nightBegan {
            if let attended { await giveBack(attended) }
            return .alreadyRunning(since: began)
        }
        let admission = ScopedWaiter()
        nightAdmission = admission
        defer { nightAdmission = nil; admission.resume() }
        let beganAt = Date()
        let parent = Turn(dataRoot: dataRoot, id: attended?.happeningIDs.first ?? Turn.mintID(), session: Attention.stream)
        let owner: NativeCognitionRuntime
        var batch: Attention.Batch?
        do {
            guard let cognition else { throw PersistenceCoreError.ioFailure("The night has no cognition owner.") }
            owner = cognition
            if let attended {
                await recoverNightSettlements()
                if let refusal = try await cognition.admitNight(attended, at: beganAt) {
                    await giveBack(attended)
                    return .failed(cause: refusal)
                }
                let id = "night:" + UUID().uuidString
                let members = attended.happeningIDs
                let proposed = Attention.Batch(route: Attention.stream, deliveryID: id, members: members,
                    digest: SHA256Hex.of(utf8: members.joined(separator: "\n")))
                batch = try await Attention.accept(proposed, dataRoot: dataRoot)
                guard try await Attention.claim(proposed, reader: parent.id, dataRoot: dataRoot) else {
                    throw ExperienceStore.LawError.otherAttempt(id, parent.id)
                }
            } else {
                try await cognition.recordRequestedNight(at: beganAt)
            }
        } catch is CancellationError {
            if let batch { await settle { await self.stopUnstartedNight(batch, reader: parent.id) } }
            if let attended { await giveBack(attended) }
            return .failed(cause: closed ? "The mind is closed; no night begins." : "The sleep request stopped before admission.")
        } catch {
            let accepted = batch
            await settle {
                if let accepted { await self.stopUnstartedNight(accepted, reader: parent.id) }
                if let attended { await self.giveBack(attended) }
                await RepairOwed.owe(self.dataRoot, id: "night-admission", kind: .run, operation: "night", owner: "attention",
                    words: error.localizedDescription, tap: "Repair the night admission record; no night ran.").value
            }
            return .failed(cause: error.localizedDescription)
        }
        nightBegan = beganAt
        await settle { await owner.fellAsleep() }
        let retained = batch
        guard !closed, !Task.isCancelled else {
            await settle {
                await owner.woke("the night stopped")
                if let retained { await self.stopUnstartedNight(retained, reader: parent.id) }
                if let attended { await self.giveBack(attended) }
                await self.releaseNight()
            }
            return .stopped(at: beganAt)
        }
        let id = UUID()
        work[id] = Task.detached {
            await self.finishNight(attended: attended, batch: retained, parent: parent, owner: owner, beganAt: beganAt, run: run)
            await self.retire(id)
        }
        return .started(at: beganAt)
    }

    private func finishNight(attended: Attended?, batch: Attention.Batch?, parent: Turn, owner: NativeCognitionRuntime, beganAt: Date,
                             run: @Sendable (Turn, Date) async -> JSONValue) async {
        let night = await run(parent, beganAt)
        let cancelled = Task.isCancelled
        if let batch {
            await settle {
                let evidence = Experience.Ref(source: "attention", id: parent.id)
                let status: Attention.BatchEnd.Status = cancelled ? .stopped : .completed
                do {
                    try await Attention.retainVerdict(batch, reader: parent.id, status: status, by: evidence, dataRoot: self.dataRoot)
                    try await self.settleNight(batch, reader: parent.id, status: status, evidence: evidence)
                } catch { await self.oweNightSettlement(batch, error: error) }
            }
        }
        if case .object(let read) = night, read["attend"] == .bool(true) {
            await think(Attended(node: nil, drive: nil, happenings: [], readings: nil, mode: "night", night: .object(read)))
        }
        await settle {
            await owner.woke("the night settled")
            if cancelled, let attended { await self.giveBack(attended) }
            await self.releaseNight()
        }
    }

    func recoverNightSettlements() async {
        do {
            let states = try await Attention.openBatches(on: Attention.stream, dataRoot: dataRoot)
            for state in states where state.batch.deliveryID.hasPrefix("night:") {
                do {
                    if let verdict = state.verdict, let reader = state.reader {
                        try await settleNight(state.batch, reader: reader, status: verdict.status, evidence: verdict.evidence)
                    } else if state.reader == nil {
                        try await settleNight(state.batch, reader: nil, status: .stopped,
                            evidence: .init(source: "attention", id: state.batch.deliveryID))
                    } else { throw PersistenceCoreError.ioFailure("The night has no recorded verdict for its claimed work.") }
                } catch { await oweNightSettlement(state.batch, error: error) }
            }
        } catch { oweRead(Attention.stream, error: error) }
    }

    private func stopUnstartedNight(_ batch: Attention.Batch, reader: String) async {
        do {
            guard let state = try await Attention.batch(batch.deliveryID, on: batch.route, dataRoot: dataRoot), state.batch == batch,
                  state.reader == nil || state.reader == reader else { throw ExperienceStore.LawError.otherAttempt(batch.deliveryID, reader) }
            try await settleNight(batch, reader: state.reader, status: .stopped, evidence: .init(source: "attention", id: reader))
        } catch { await oweNightSettlement(batch, error: error) }
    }

    private func settleNight(_ batch: Attention.Batch, reader: String?, status: Attention.BatchEnd.Status, evidence: Experience.Ref) async throws {
        try await Attention.finish(batch, reader: reader, status: status, by: evidence, dataRoot: dataRoot)
        await RepairOwed.settle(dataRoot, operation: "night.attention:" + batch.deliveryID, evidence: evidence).value
    }

    private func oweNightSettlement(_ batch: Attention.Batch, error: any Error) async {
        await RepairOwed.owe(dataRoot, id: batch.deliveryID, kind: .run, operation: "night.attention:" + batch.deliveryID, owner: batch.deliveryID,
            words: error.localizedDescription, lever: "Repair the night's retained settlement evidence.").value
    }

    private func releaseNight() {
        nightBegan = nil
    }
}
