import PersistenceCore
import MindCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import DeskCore

// Blueprint: | `NativeCognitionRuntime+Notify.swift` | `NativeCognitionRuntime.innerStateReading`. |


extension NativeCognitionRuntime: InnerStateProviding {

    public func moodWarmth() async -> Result<Double, WireFailure> {
        guard let bootstrapTask else {
            return .failure(.init(code: "mood_unavailable", message: "Cognition has yet to open.", cause: nil, effects: .none))
        }
        await bootstrapTask.value
        guard bootstrapFailure == nil else {
            return .failure(.init(code: "mood_unavailable", message: "Cognition could not restore its saved state.", cause: nil, effects: .none))
        }
        return .success(await substrate.moodWarmth())
    }

    public func innerStateReading(
        windowHours: Double,
        detail: CognitiveInnerStateReading.Detail,
        request: CognitiveCapsuleRequest = .init(surface: "inner_state", userMessage: "", turnKind: .live),
        audience: CognitiveInnerStateReading.Audience
    ) async -> CognitiveInnerStateReading {
        guard let bootstrapTask else {
            return .init(generatedAt: now(), windowHours: windowHours, detail: detail, availability: .notRunning)
        }
        await bootstrapTask.value
        if let bootstrapFailure {
            return .init(generatedAt: now(), windowHours: windowHours, detail: detail, availability: .bootstrapFailed(bootstrapFailure))
        }
        let at = now()
        let frozen = await organismKernel.frozenRead(at: at)
        let organism = CognitiveInnerStateOrganismReads(
            projection: frozen.snapshot.enabled ? frozen.projection : nil,
            fatigue: frozen.snapshot.enabled ? frozen.snapshot.chemicalState.fatigue : nil,
            diurnal: frozen.snapshot.enabled ? frozen.projection.diurnal : nil,
            toward: frozen.toward,
            expectations: await pendingStakeBearingExpectations(at: at),
            personDayTitle: AgentScreen.names(dataRoot).person + "'s day, as I know it",
            personDay: knownRhythm()?.claims.map {
                $0.words(person: AgentScreen.names(dataRoot).person, day: at)
                    + ($0.confidence >= 0.7 ? " Sure." : " Fairly sure.")
            } ?? []
        )
        return await substrate.innerStateReading(
            windowHours: windowHours,
            detail: detail,
            organism: organism,
            request: request,
            audience: audience,
            at: at
        )
    }

    private func pendingStakeBearingExpectations(
        at instant: Date
    ) async -> [CognitiveInnerStateReading.Expectation] {
        let kinds: [OrganismPredictionKind] = [
            .approvalResolution, .workflowAdvance, .semanticExpectation,
        ]
        var out: [CognitiveInnerStateReading.Expectation] = []
        for kind in kinds {
            guard let prediction = await organismKernel.latestPrediction(ofKind: kind, includingPeerWaits: false),
                  prediction.status == .pending,
                  prediction.dueAt >= instant
            else { continue }
            out.append(CognitiveInnerStateReading.Expectation(
                label: kind.humanLabel,
                due: prediction.dueAt,
                valenceSign: prediction.confidence >= 0.5 ? 1 : -1
            ))
        }
        return out.sorted { $0.due < $1.due }
    }
}
