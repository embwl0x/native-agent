import Foundation
import NativeAgentCore
import NativeAgentShared
@_exported import MindCore
// Blueprint: | `MacChatTurnLifecycleState.swift` | Hold payload-free lifecycle state and accepted evidence |

/// Closed, payload-free terminal evidence; retains no provider, tool or transport bodies.
public enum MacChatTurnTerminalEvidence: String, Codable, Sendable, Equatable {
    case finalResponsePersisted = "final_response_persisted"
    case explicitTypedFailure = "explicit_typed_failure"
    case cancellationAcknowledged = "cancellation_acknowledged"
    case interruptedOutcomeUnknown = "interrupted_outcome_unknown"
    /// The saved reply ended `waiting`: the turn did its part and the next move is the user's. Held in memory only: the lifecycle file
    /// stores this ending in the pair builds that exist read (`outcome_unknown`, `interrupted_outcome_unknown`), and the saved reply's own
    /// `terminalState` tells the two apart again on load.
    case replyWaitsOnPerson = "reply_waits_on_person"
}

/// One accepted turn's shared-kernel state; requesting cancellation does not prove it stopped.
public struct MacChatTurnLifecycleState: Sendable, Equatable {
    public let identity: MacChatTurnIdentity
    public let presentation: TurnPresentationState
    public let cancellationRequestedAt: Date?
    public let terminalEvidence: MacChatTurnTerminalEvidence?
    /// Ephemeral display hint only; never written to the lifecycle receipt.
    public let replyTextSettled: Bool

    public init(identity: MacChatTurnIdentity, startedAt: Date) {
        self.identity = identity
        presentation = TurnPresentationReducer.initialState(at: startedAt)
        cancellationRequestedAt = nil
        terminalEvidence = nil
        replyTextSettled = false
    }

    public init(
        identity: MacChatTurnIdentity,
        presentation: TurnPresentationState,
        cancellationRequestedAt: Date?,
        terminalEvidence: MacChatTurnTerminalEvidence?,
        replyTextSettled: Bool = false
    ) {
        self.identity = identity
        self.presentation = presentation
        self.cancellationRequestedAt = cancellationRequestedAt
        self.terminalEvidence = terminalEvidence
        self.replyTextSettled = replyTextSettled
    }
}

public struct MacChatTurnLifecycleInput: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case working(action: String?)
        case activity(MacChatTurnActivity)
        case streamProgress(accumulatedUTF16Length: Int)
        case moved(TurnCallWriting?)
        case replyTextSettled(Bool)
        case retrying(action: String?)
        case waiting(action: String?)
        case blocked(reason: String?)
        case cancellationRequested
        case completed
        case failed(reason: String?)
        case cancellationConfirmed(reason: String?)
        case outcomeUnknown(reason: String?)
        /// A known ending: the turn waits on the user, never interrupted and never unknown.
        case waitingOnPerson(action: String?)
    }

    public let identity: MacChatTurnIdentity
    public let kind: Kind
    public let occurredAt: Date

    public init(identity: MacChatTurnIdentity, kind: Kind, occurredAt: Date) {
        self.identity = identity
        self.kind = kind
        self.occurredAt = occurredAt
    }
}
