import Foundation
import MindCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `NativeCognitionRuntime+ProviderLifecycle.swift` | Observe provider call lifecycle events |

extension NativeCognitionRuntime: LLMCallLifecycleObserving {
    public func observeProviderCall(_ event: LLMCallLifecycleEvent) async {
        await bootstrap()
        recordProviderLifecycleEvidence(event)
        await feedProviderVitals(event)
        let kind: SomaticSignalKind
        let intensity: Double
        let valence: Double?
        switch event.phase {
        case .started:
            kind = .providerStarted
            intensity = 0.35
            valence = nil
        case .succeeded:
            kind = .providerSucceeded
            intensity = 0.55
            valence = 0.20
        case .failed:
            kind = .providerFailed
            intensity = 0.75
            valence = -0.45
        case .cancelled:
            kind = .providerCancelled
            intensity = 0.20
            valence = nil
        }

        var metadata: [String: JSONValue] = [
            "predictionCorrelationId": .string(event.id),
            "providerId": .string(event.providerId),
            "model": .string(event.model),
            "surface": .string(event.surface),
            "streaming": .bool(event.streaming),
            "phase": .string(event.phase.rawValue),
        ]
        if let sessionId = event.sessionId { metadata["sessionId"] = .string(sessionId) }
        if let turnId = event.turnId { metadata["turnId"] = .string(turnId) }

        // Await only in-memory body mutation; persistence coalesces separately because lifecycle evidence is not semantic context.
        await ingestOrganismSignal(
            kind: kind,
            sourceOrgan: "provider.\(event.providerId)",
            intensity: intensity,
            valence: valence,
            metadata: metadata,
            persistSynchronously: false
        )
    }
}
