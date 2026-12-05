import PersistenceCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import DeskCore
import MacNerves
// Blueprint: | `MacChatTurnActivity.swift` | Classify native chat movement and unstarted results at its activity boundary |

public enum MacChatTurnActivitySource: Sendable, Equatable {
    case toolUse
    case toolResult
    case unstartedStep(id: String)
    case notice(kind: String)
}

/// Retain no payload-capable fields so the activity reducer cannot hold provider, tool, output or reasoning bodies.
public struct MacChatTurnActivity: Sendable, Equatable {
    public let identity: MacChatTurnIdentity
    public let source: MacChatTurnActivitySource
    public let phase: TurnPresentationPhase
    public let actionSummary: String?
    public let delegateDisplayName: String?
    public let outcome: TurnPresentationActivity.Outcome?
    public let occurredAt: Date
    /// The call a use starts or a result ends; results meet their use by this name in arrival order.
    public let callName: String?
    public let disposition: TurnFace.Step.Disposition?
}

public enum MacChatTurnActivityBoundary {
    public static func activity(
        from event: TurnStreamEvent,
        identity: MacChatTurnIdentity,
        shown: ShownToolNames,
        at instant: Date
    ) -> MacChatTurnActivity? {
        switch event {
        case .toolUse(let name, let input):
            let call = shown.use(name, input: input)
            return toolUse(name: call.name, args: call.input.stringFields, identity: identity, at: instant)
        case .toolResult(let name, let output):
            let reply = ToolResult(output)
            let disposition: TurnFace.Step.Disposition? = switch (reply.outcome, reply.effects) {
            case (_, .unknown?): .effectsUnconfirmed
            case (.cancelled, .occurred?), (.cancelled, .partial?): .effectRecorded
            case (.cancelled, .none?): .stopped
            case (.failed, .none?), (.timeout, .none?): .failedWithoutEffect
            case (.succeeded, .occurred?): .landed
            case (.unknown, .none?): .noEffect
            case (.unknown, .occurred?), (.unknown, .partial?): .effectRecorded
            default: nil
            }
            return toolResult(
                name: shown.result(name).name,
                result: reply.outcome,
                identity: identity,
                at: instant,
                disposition: unstartedDisposition(reply) ?? disposition,
                waiting: ChatToolOutcome.permissionCardIsUp(output)
            )
        case .unstartedStep(let id, let name, let disposition):
            return MacChatTurnActivity(identity: identity, source: .unstartedStep(id: id), phase: .working,
                actionSummary: sanitized(ToolActivityPresentation.title(name)), delegateDisplayName: nil,
                outcome: nil, occurredAt: instant, callName: nil, disposition: disposition)
        case .notice(let kind, let text):
            return notice(kind: kind, text: text, identity: identity, at: instant)
        case .delta, .final, .error, .replyTextSettled, .writing:
            return nil
        }
    }

    static func unstartedDisposition(_ reply: ToolResult) -> TurnFace.Step.Disposition? {
        guard reply.payload.objectValue?["execution"] == .string("not_run"),
              reply.effects == ToolFailureError.Effects.none else { return nil }
        return switch reply.payload.objectValue?["reason"] {
        case .string("person_arrival"), .string("owner_withdrawal"): .withdrawnBeforeStart
        case .string("cancelled_before_start"): .stoppedBeforeStart
        default: nil
        }
    }

    public static func notice(
        kind: String,
        text: String,
        identity: MacChatTurnIdentity,
        at instant: Date
    ) -> MacChatTurnActivity {
        let safeKind = sanitized(kind) ?? "notice"
        let safeText = sanitized(text)
        return MacChatTurnActivity(
            identity: identity,
            source: .notice(kind: safeKind),
            phase: noticePhase(kind: kind),
            actionSummary: safeText,
            delegateDisplayName: nil,
            outcome: nil,
            occurredAt: instant,
            callName: nil,
            disposition: nil
        )
    }

    public static func toolUse(
        name: String,
        args: [String: String],
        identity: MacChatTurnIdentity,
        at instant: Date
    ) -> MacChatTurnActivity {
        let delegate = delegateName(forTool: name, args: args)
        return MacChatTurnActivity(
            identity: identity,
            source: .toolUse,
            phase: delegate == nil ? .tool : .delegation,
            actionSummary: sanitized(ToolActivityPresentation.progress(name, args: args)),
            delegateDisplayName: delegate,
            outcome: nil,
            occurredAt: instant,
            callName: name,
            disposition: nil
        )
    }

    /// Stopped and unconfirmed results carry no outcome: neither is a success
    /// nor a failure, and their words already say which they are.
    static func toolResult(
        name: String,
        result: ChatToolOutcome.ExactResultClass,
        identity: MacChatTurnIdentity,
        at instant: Date,
        disposition: TurnFace.Step.Disposition? = nil,
        waiting: Bool = false
    ) -> MacChatTurnActivity {
        let outcome: TurnPresentationActivity.Outcome? = switch result {
        case _ where waiting: nil
        case .succeeded: .ok
        case .refused: .refused
        case .failed, .timeout: .failed
        case .cancelled, .unknown: nil
        }
        return MacChatTurnActivity(
            identity: identity,
            source: .toolResult,
            phase: .working,
            actionSummary: sanitized(ToolActivityPresentation.finished(name, outcome: waiting ? "waiting" : result.rawValue)),
            delegateDisplayName: nil,
            outcome: outcome,
            occurredAt: instant,
            callName: name,
            disposition: waiting ? nil : disposition
        )
    }

    private static func noticePhase(kind: String) -> TurnPresentationPhase {
        if kind == "provider.reconnecting" { return .retrying }
        let lower = kind.lowercased()
        if lower.contains("retry") || lower.contains("recovery") { return .retrying }
        if lower.contains("waiting") { return .waiting }
        if lower.contains("blocked") || lower.contains("approval") { return .blocked }
        if lower.contains("timeout") || lower.contains("stall") { return .stalled }
        return .working
    }

    private static func delegateName(forTool name: String, args: [String: String]) -> String? {
        switch name.lowercased() {
        case "agent_message":
            guard let agent = sanitized(args["agent"]),
                  !agent.hasPrefix("peer:"), !agent.hasPrefix("bot:") else { return "Agent" }
            return agent
        default: return nil
        }
    }

    private static func sanitized(_ raw: String?) -> String? {
        TurnPresentationReducer.sanitized(
            raw,
            additionalRedactor: { NativeAppSecretRedactor.redactText($0) }
        )
    }
}
