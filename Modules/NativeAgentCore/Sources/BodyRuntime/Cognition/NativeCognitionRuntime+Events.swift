import PersistenceCore
import Foundation
import MindCore
import NativeAgentCore
import SenseCore
// Blueprint: | `NativeCognitionRuntime+Events.swift` | Admit cognitive events and record intake failures |

extension NativeCognitionRuntime {
    func inheritNonLiveTurnKind(
        for event: CognitiveEvent
    ) -> (event: CognitiveEvent, completedRunId: String?) {
        guard case .string(let rawRunId)? = event.metadata["runId"] else {
            return (event, nil)
        }
        let runId = rawRunId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !runId.isEmpty else { return (event, nil) }

        var resolved = event
        if event.kind == .userMessageReceived {
            rememberNonLiveTurnKind(event.turnKind, runId: runId)
        } else if let inherited = nonLiveTurnKindByRunId[runId] {
            resolved.turnKind = inherited
            resolved.metadata["turnKind"] = .string(inherited.rawValue)
        }

        let completedRunId: String? = switch event.kind {
        case .assistantTurnCompleted, .providerFailure:
            runId
        default:
            nil
        }
        return (resolved, completedRunId)
    }

    public func observeRemoteAction(
        surface: String,
        action: String,
        payload: [String: String],
        response: [String: String]
    ) async {
        guard let event = NativeCognitiveEventFactory.remoteAction(
            surface: surface,
            action: action,
            payload: payload,
            response: response
        ) else {
            return
        }
        await observe(event)
    }

    public func observeMotorActionState(_ model: MotorActionReadModel) async {
        guard let event = NativeCognitiveEventFactory.motorActionState(model) else {
            return
        }
        guard await admitMotorConsequenceForResident(model, at: event.occurredAt) else { return }
        if dataRoot.standardizedFileURL
            == PersistenceCore.defaultDataRoot().standardizedFileURL {
            Self.recordMotorActionTrace(model)
        }
        await observe(event)
    }

    nonisolated private static func recordMotorActionTrace(_ model: MotorActionReadModel) {
        guard let trace = NativeCognitiveEventFactory.motorActionTrace(model) else { return }
        TurnTraceBus.fire(trace)
    }
}
