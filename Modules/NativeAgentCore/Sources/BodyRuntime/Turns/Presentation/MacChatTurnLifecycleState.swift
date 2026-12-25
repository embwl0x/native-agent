import Foundation
import NativeAgentCore
import NativeAgentShared
@_exported import MindCore
// Blueprint: | `MacChatTurnLifecycleState.swift` | Hold payload-free lifecycle state and accepted evidence |

public enum MacChatTurnTerminalEvidence: String, Codable, Sendable, Equatable {
    case finalResponsePersisted = "final_response_persisted"
    case explicitTypedFailure = "explicit_typed_failure"
    case cancellationAcknowledged = "cancellation_acknowledged"
    case interruptedOutcomeUnknown = "interrupted_outcome_unknown"
    case replyWaitsOnPerson = "reply_waits_on_person"
}

public struct MacChatTurnLifecycleState: Sendable, Equatable {
    public let identity: MacChatTurnIdentity
    public let presentation: TurnPresentationState
    public let cancellationRequestedAt: Date?
    public let terminalEvidence: MacChatTurnTerminalEvidence?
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
        case thinking
        case replyTextSettled(Bool)
        case retrying(action: String?)
        case waiting(action: String?)
        case blocked(reason: String?)
        case cancellationRequested
        case completed
        case failed(reason: String?)
        case cancellationConfirmed(reason: String?)
        case outcomeUnknown(reason: String?)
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
