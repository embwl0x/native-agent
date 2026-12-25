import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacChatTurnLifecycleReducer.swift` | Reduce checked lifecycle facts into native presentation state |

public enum MacChatTurnLifecycleReducer {
    public static func reduce(
        _ state: MacChatTurnLifecycleState,
        input: MacChatTurnLifecycleInput
    ) -> MacChatTurnLifecycleState {
        guard input.identity == state.identity, !state.presentation.isTerminal else {
            return state
        }

        let nextPresentation: TurnPresentationState
        var nextCancellationRequestedAt = state.cancellationRequestedAt
        var nextTerminalEvidence: MacChatTurnTerminalEvidence?
        var nextReplyTextSettled = false

        switch input.kind {
        case .replyTextSettled(let settled):
            nextPresentation = settled ? state.presentation : TurnPresentationReducer.recordActivity(
                state.presentation, phase: .working, detail: nil, delegateName: nil,
                at: input.occurredAt, resetStreamLength: true,
                additionalRedactor: additionalRedactor
            )
            nextReplyTextSettled = settled
        case .working(let action):
            nextPresentation = lifecycle(
                state.presentation,
                .working(action: action),
                at: input.occurredAt
            )
        case .activity(let activity):
            guard activity.identity == state.identity,
                  !activity.phase.isTerminal else { return state }
            let unstartedID: String? = if case .unstartedStep(let id) = activity.source { id } else { nil }
            nextPresentation = TurnPresentationReducer.recordActivity(
                state.presentation,
                phase: activity.phase,
                detail: activity.actionSummary,
                title: activity.title,
                link: activity.link,
                delegateName: activity.delegateDisplayName,
                outcome: activity.outcome,
                callName: activity.source == .toolUse ? activity.callName : nil,
                callID: activity.callID,
                endsCall: activity.source == .toolResult,
                disposition: activity.disposition,
                unstartedID: unstartedID,
                at: activity.occurredAt,
                resetStreamLength: activity.phase == .retrying,
                additionalRedactor: additionalRedactor
            )
        case .streamProgress(let accumulatedUTF16Length):
            nextReplyTextSettled = state.replyTextSettled
            nextPresentation = TurnPresentationReducer.recordStreamProgress(
                state.presentation,
                accumulatedUTF16Length: accumulatedUTF16Length,
                at: input.occurredAt
            )
        case .moved(let writing):
            nextReplyTextSettled = state.replyTextSettled
            nextPresentation = TurnPresentationReducer.recordMovement(
                state.presentation, writing: writing, at: input.occurredAt, additionalRedactor: additionalRedactor)
        case .thinking:
            nextPresentation = TurnPresentationReducer.recordThinking(state.presentation, at: input.occurredAt)
        case .retrying(let action):
            nextPresentation = lifecycle(
                state.presentation,
                .retrying(action: action),
                at: input.occurredAt
            )
        case .waiting(let action):
            nextPresentation = lifecycle(
                state.presentation,
                .waiting(action: action),
                at: input.occurredAt
            )
        case .blocked(let reason):
            nextPresentation = lifecycle(
                state.presentation,
                .blocked(reason: reason),
                at: input.occurredAt
            )
        case .cancellationRequested:
            nextPresentation = state.presentation
            let requestedAt = max(input.occurredAt, state.presentation.startedAt)
            nextCancellationRequestedAt = state.cancellationRequestedAt.map {
                min($0, requestedAt)
            } ?? requestedAt
        case .completed:
            nextPresentation = lifecycle(
                state.presentation,
                .completed(summary: nil),
                at: max(input.occurredAt, state.cancellationRequestedAt ?? input.occurredAt)
            )
            nextTerminalEvidence = .finalResponsePersisted
        case .failed(let reason):
            nextPresentation = lifecycle(
                state.presentation,
                .failed(reason: reason),
                at: max(input.occurredAt, state.cancellationRequestedAt ?? input.occurredAt)
            )
            nextTerminalEvidence = .explicitTypedFailure
        case .cancellationConfirmed(let reason):
            nextPresentation = lifecycle(
                state.presentation,
                .canceled(reason: reason),
                at: max(input.occurredAt, state.cancellationRequestedAt ?? input.occurredAt)
            )
            nextTerminalEvidence = .cancellationAcknowledged
        case .outcomeUnknown(let reason):
            nextPresentation = lifecycle(
                state.presentation,
                .outcomeUnknown(reason: reason),
                at: max(input.occurredAt, state.cancellationRequestedAt ?? input.occurredAt)
            )
            nextTerminalEvidence = .interruptedOutcomeUnknown
        case .waitingOnPerson(let action):
            nextPresentation = lifecycle(
                state.presentation,
                .waitingOnPerson(action: action),
                at: max(input.occurredAt, state.cancellationRequestedAt ?? input.occurredAt)
            )
            nextTerminalEvidence = .replyWaitsOnPerson
        }

        guard nextPresentation != state.presentation
                || nextCancellationRequestedAt != state.cancellationRequestedAt
                || nextTerminalEvidence != state.terminalEvidence
                || nextReplyTextSettled != state.replyTextSettled else {
            return state
        }
        return MacChatTurnLifecycleState(
            identity: state.identity,
            presentation: nextPresentation,
            cancellationRequestedAt: nextCancellationRequestedAt,
            terminalEvidence: nextTerminalEvidence,
            replyTextSettled: nextReplyTextSettled
        )
    }

    private static func lifecycle(
        _ state: TurnPresentationState,
        _ event: TurnPresentationLifecycleEvent,
        at instant: Date
    ) -> TurnPresentationState {
        TurnPresentationReducer.reduce(
            state,
            lifecycle: event,
            at: instant,
            additionalRedactor: additionalRedactor
        )
    }

    private static let additionalRedactor: TurnPresentationReducer.AdditionalRedactor = {
        NativeAppSecretRedactor.redactText($0)
    }
}
