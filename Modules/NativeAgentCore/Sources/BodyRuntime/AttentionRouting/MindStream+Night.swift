import SenseCore
import MindCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MindStream+Night.swift` | Night and rest admission, cognition settlement and handoff. |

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

    public func night(attended: Attended? = nil, request: Turn? = nil,
                      run: @escaping @Sendable (Turn, Date) async -> JSONValue) async -> NightOutcome {
        guard !closed else {
            if let attended { await giveBack(attended) }
            return .failed(cause: "The mind is closed; no night begins.")
        }
        let id = UUID()
        let task = Task<NightOutcome, Never> {
            let outcome = await self.admitNightWork(attended: attended, request: request, run: run)
            self.retire(id)
            return outcome
        }
        work[id] = Task {
            await withTaskCancellationHandler { _ = await task.value } onCancel: { task.cancel() }
        }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private func admitNightWork(attended: Attended?, request: Turn?,
                                run: @escaping @Sendable (Turn, Date) async -> JSONValue) async -> NightOutcome {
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
        let owner: NativeCognitionRuntime
        do {
            guard let cognition else { throw PersistenceCoreError.ioFailure("The night has no cognition owner.") }
            owner = cognition
            if let attended {
                if let refusal = try await cognition.admitNight(attended, at: beganAt) {
                    await giveBack(attended)
                    return .failed(cause: refusal)
                }
            } else {
                try await cognition.recordRequestedNight(at: beganAt)
            }
        } catch is CancellationError {
            if let attended { await giveBack(attended) }
            return .failed(cause: closed ? "The mind is closed; no night begins." : "The sleep request stopped before admission.")
        } catch {
            await settle {
                if let attended { await self.giveBack(attended) }
                await RepairOwed.owe(self.dataRoot, id: "night-admission", kind: .run, operation: "night", owner: "attention",
                    words: error.localizedDescription, tap: "Repair the night admission record; no night ran.").value
            }
            return .failed(cause: error.localizedDescription)
        }
        let parent: Turn
        if let request { parent = request }
        else { parent = Turn(dataRoot: dataRoot, id: attended?.happeningIDs.first ?? Turn.mintID(), session: Attention.stream) }
        nightBegan = beganAt
        await settle { await owner.fellAsleep() }
        guard !closed, !Task.isCancelled else {
            await settle {
                await owner.woke("the night stopped")
                if let attended { await self.giveBack(attended) }
                await self.releaseNight()
            }
            return .stopped(at: beganAt)
        }
        let id = UUID()
        work[id] = Task.detached {
            await self.finishNight(attended: attended, parent: parent, owner: owner, beganAt: beganAt, run: run)
            await self.retire(id)
        }
        return .started(at: beganAt)
    }

    private func finishNight(attended: Attended?, parent: Turn, owner: NativeCognitionRuntime, beganAt: Date,
                             run: @Sendable (Turn, Date) async -> JSONValue) async {
        let night = await run(parent, beganAt)
        if night.objectValue?["attend"] == .bool(true) {
            await think(Attended(node: nil, drive: nil, happenings: [], readings: nil, mode: "night", night: night))
        }
        let cancelled = Task.isCancelled
        await settle {
            await owner.woke("the night settled")
            if let attended {
                if cancelled { await self.giveBack(attended) }
                else { await Attention.settle(attended.happenings, by: .init(source: "attention", id: parent.id), dataRoot: self.dataRoot) }
            }
            await self.releaseNight()
        }
    }

    private func releaseNight() {
        nightBegan = nil
    }
}
