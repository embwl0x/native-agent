import Foundation
import NativeAgentCore
// Blueprint: | `MacChatTurnLifecycleRestartRepair.swift` | Reconcile persisted lifecycle state with exact transcript proof |

public enum MacChatTurnLifecycleRestartRepair {
    public static func repair(
        record: MacChatPersistedTurnLifecycle,
        transcriptProof: MacChatTurnTranscriptTerminalProof,
        hasCheckpoint: Bool,
        at instant: Date
    ) -> MacChatTurnLifecycleState? {
        guard let restored = record.restoredState() else { return nil }
        guard !restored.presentation.isTerminal else {
            // The file keeps a waiting ending as outcome unknown, the pair builds that exist read; the saved reply's own terminal state tells them apart.
            return record.phase == .outcomeUnknown && transcriptProof == .waitingOnPerson ? record.restoredState(waitingOnPerson: true) : restored
        }
        let kind: MacChatTurnLifecycleInput.Kind
        switch transcriptProof {
        case .completed: kind = .completed
        case .incomplete:
            kind = .outcomeUnknown(reason: "This reply was saved, but the turn did not finish.")
        case .waitingOnPerson: kind = .waitingOnPerson(action: nil)
        case .failed: kind = .failed(reason: nil)
        case .canceled: kind = .cancellationConfirmed(reason: nil)
        case .absent, .unavailable:
            if hasCheckpoint { return restored }
            kind = .outcomeUnknown(reason: "This reply did not finish before the app restarted.")
        }
        return MacChatTurnLifecycleReducer.reduce(
            restored,
            input: MacChatTurnLifecycleInput(
                identity: restored.identity,
                kind: kind,
                occurredAt: max(instant, restored.presentation.lastMovementAt)
            )
        )
    }
}
