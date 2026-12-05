import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MacChatPersistedTurnLifecycle.swift` | Encode durable lifecycle state and restore proved terminal evidence |

/// Durable state without prompts, replies, raw tool/provider material or accumulated stream text. It holds only phase and evidence values that
/// builds that exist decode: a turn that ended waiting on the user is written as outcome unknown, and restart reads it back from its saved reply.
public struct MacChatPersistedTurnLifecycle: Codable, Sendable, Equatable {
    public let sessionId: String
    public let turnId: String
    public let phase: TurnPresentationPhase
    public let startedAt: Date
    public let lastMovementAt: Date
    public let endedAt: Date?
    public let currentAction: String?
    public let delegateName: String?
    public let cancellationRequestedAt: Date?
    public let terminalEvidence: MacChatTurnTerminalEvidence?

    public init?(state: MacChatTurnLifecycleState) {
        let presentation = state.presentation
        sessionId = state.identity.sessionId
        turnId = state.identity.turnId
        let waitingOnPerson = presentation.phase == .waitingOnPerson
        phase = waitingOnPerson ? .outcomeUnknown : presentation.phase
        startedAt = presentation.startedAt
        lastMovementAt = presentation.lastMovementAt
        endedAt = presentation.endedAt
        currentAction = Self.safeText(presentation.currentAction)
        delegateName = Self.safeText(presentation.delegateName)
        cancellationRequestedAt = state.cancellationRequestedAt
        terminalEvidence = waitingOnPerson ? .interruptedOutcomeUnknown : state.terminalEvidence
        guard isValidRecord else { return nil }
    }

    public var identity: MacChatTurnIdentity {
        MacChatTurnIdentity(sessionId: sessionId, turnId: turnId)
    }

    public var updatedAt: Date {
        endedAt ?? cancellationRequestedAt ?? lastMovementAt
    }

    public var isTerminal: Bool { phase.isTerminal }

    public func restoredState(waitingOnPerson: Bool = false) -> MacChatTurnLifecycleState? {
        guard isValidRecord, !waitingOnPerson || phase == .outcomeUnknown else { return nil }
        let shown: TurnPresentationPhase = waitingOnPerson ? .waitingOnPerson : self.phase

        var presentation = TurnPresentationReducer.initialState(at: startedAt)
        if shown != .acknowledged {
            presentation = TurnPresentationReducer.recordActivity(
                presentation,
                phase: shown,
                detail: Self.safeText(currentAction),
                delegateName: Self.safeText(delegateName),
                at: lastMovementAt,
                resetStreamLength: shown == .retrying,
                additionalRedactor: { NativeAppSecretRedactor.redactText($0) }
            )
        }
        return MacChatTurnLifecycleState(
            identity: identity,
            presentation: presentation,
            cancellationRequestedAt: cancellationRequestedAt,
            terminalEvidence: waitingOnPerson ? .replyWaitsOnPerson : terminalEvidence
        )
    }

    private var isValidRecord: Bool {
        guard NativeAgentChatSessionID.normalizedPathComponent(sessionId) == sessionId,
              Self.safeIdentity(turnId, limit: 128) == turnId,
              Self.safeText(currentAction) == currentAction,
              Self.safeText(delegateName) == delegateName,
              startedAt.timeIntervalSince1970.isFinite,
              lastMovementAt.timeIntervalSince1970.isFinite,
              lastMovementAt >= startedAt,
              endedAt.map({ $0.timeIntervalSince1970.isFinite && $0 == lastMovementAt }) ?? true,
              cancellationRequestedAt.map({
                  $0.timeIntervalSince1970.isFinite && $0 >= startedAt
              }) ?? true,
              cancellationRequestedAt.map({ requestedAt in
                  endedAt.map { requestedAt <= $0 } ?? true
              }) ?? true,
              phase.isTerminal == (endedAt != nil) else { return false }
        switch (phase, terminalEvidence) {
        case (.completed, .finalResponsePersisted),
             (.failed, .explicitTypedFailure),
             (.canceled, .cancellationAcknowledged),
             (.outcomeUnknown, .interruptedOutcomeUnknown):
            return true
        case (.acknowledged, nil), (.working, nil), (.tool, nil),
             (.delegation, nil), (.retrying, nil), (.waiting, nil),
             (.blocked, nil), (.stalled, nil):
            return true
        default:
            return false
        }
    }

    private static func safeIdentity(_ raw: String, limit: Int) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty,
              value.unicodeScalars.count <= limit,
              value.utf8.count <= limit * 4,
              value.unicodeScalars.allSatisfy({
                  !CharacterSet.controlCharacters.contains($0)
              }) else {
            return nil
        }
        return value
    }

    private static func safeText(_ raw: String?) -> String? {
        guard let sanitized = TurnPresentationReducer.sanitized(
            raw,
            additionalRedactor: { NativeAppSecretRedactor.redactText($0) }
        ) else { return nil }
        let scalars = sanitized.unicodeScalars
        guard scalars.count > TurnPresentationReducer.textLimit else { return sanitized }
        return String(scalars.prefix(TurnPresentationReducer.textLimit - 1)) + "…"
    }
}
