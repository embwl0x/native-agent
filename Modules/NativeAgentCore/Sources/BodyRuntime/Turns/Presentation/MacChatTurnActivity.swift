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

public struct MacChatTurnActivity: Sendable, Equatable {
    public let identity: MacChatTurnIdentity
    public let source: MacChatTurnActivitySource
    public let phase: TurnPresentationPhase
    public let actionSummary: String?
    public let delegateDisplayName: String?
    public let outcome: TurnPresentationActivity.Outcome?
    public let occurredAt: Date
    public let callName: String?
    public let callID: String?
    public let disposition: TurnFace.Step.Disposition?
    public var title: String? = nil
}

public enum MacChatTurnActivityBoundary {
    public static func activity(
        from event: TurnStreamEvent,
        identity: MacChatTurnIdentity,
        shown: ShownToolNames,
        at instant: Date
    ) -> MacChatTurnActivity? {
        switch event {
        case .toolUse(let id, let name, let input):
            let call = shown.use(name, input: input, id: id)
            guard call.name != "turn.plan" else { return nil }
            return toolUse(name: call.name, args: call.input.stringFields, callID: id, identity: identity, at: instant, step: call.step)
        case .toolResult(let id, let name, let output):
            let (action, step) = shown.finish(name, id: id)
            guard action != "turn.plan" else { return nil }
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
                name: action,
                verdict: reply.activityVerdict,
                callID: id,
                identity: identity,
                at: instant,
                disposition: unstartedDisposition(reply) ?? disposition,
                steps: ran(output),
                step: step
            )
        case .unstartedStep(let id, let name, let disposition):
            guard name != "turn.plan" else { return nil }
            return MacChatTurnActivity(identity: identity, source: .unstartedStep(id: id), phase: .working,
                actionSummary: sanitized(ToolActivityPresentation.title(name)), delegateDisplayName: nil,
                outcome: nil, occurredAt: instant, callName: nil, callID: nil, disposition: disposition)
        case .notice(let kind, let text):
            return notice(kind: kind, text: text, identity: identity, at: instant)
        case .delta, .final, .error, .replyTextSettled, .writing:
            return nil
        }
    }

    struct Within: Sendable, Equatable {
        let name: String
        let result: ChatToolOutcome.ExactResultClass

        init?(name: String, receipt: JSONValue?) {
            guard let result = receipt?.objectValue?["resultClass"]?.stringValue.flatMap(ChatToolOutcome.ExactResultClass.init(rawValue:)),
                  result.isFailure else { return nil }
            self.name = name
            self.result = result
        }

        func worse(than earlier: Within?) -> Within {
            guard let earlier, earlier.result == .failed || result != .failed else { return self }
            return earlier
        }
    }

    static func ran(_ output: JSONValue?) -> [String] {
        let fields = output?.objectValue
        return (fields?["ran_titles"] ?? fields?["ran"])?.arrayValue?.compactMap(\.stringValue) ?? called(fields?["calls"]) ?? []
    }

    static func called(_ calls: JSONValue?) -> [String]? {
        calls?.arrayValue?.compactMap { $0.objectValue?["call"]?.stringValue?.split(separator: " ").first.map { String($0) } }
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
            callID: nil,
            disposition: nil
        )
    }

    public static func toolUse(
        name: String,
        args: [String: String],
        callID: String?,
        identity: MacChatTurnIdentity,
        at instant: Date,
        step: String? = nil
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
            callID: callID,
            disposition: nil,
            title: sanitized(step)
        )
    }

    static func toolResult(
        name: String,
        tracedStatus: String?,
        callID: String?,
        identity: MacChatTurnIdentity,
        at instant: Date,
        steps: [String] = [],
        within: Within? = nil,
        step: String? = nil
    ) -> MacChatTurnActivity {
        let verdict: ToolResult.ActivityVerdict = switch tracedStatus {
        case "ok": .result(.succeeded)
        case "failed": .result(.failed)
        case "waiting": .waitingOnPermission
        default: .result(.unknown)
        }
        return toolResult(name: name, verdict: verdict, callID: callID, identity: identity, at: instant, steps: steps, within: within, step: step)
    }

    private static func toolResult(
        name: String,
        verdict: ToolResult.ActivityVerdict,
        callID: String?,
        identity: MacChatTurnIdentity,
        at instant: Date,
        disposition: TurnFace.Step.Disposition? = nil,
        steps: [String] = [],
        within: Within? = nil,
        step: String? = nil
    ) -> MacChatTurnActivity {
        let failedInside: Within? = if case .result(.succeeded) = verdict { within } else { nil }
        let outcome: TurnPresentationActivity.Outcome? = switch failedInside.map({ ToolResult.ActivityVerdict.result($0.result) }) ?? verdict {
        case .result(.succeeded): .ok
        case .result(.refused): .refused
        case .result(.failed), .result(.timeout): .failed
        case .waitingOnPermission, .result(.cancelled), .result(.unknown): nil
        }
        let inside = failedInside.map { "inside it, " + ToolActivityPresentation.title($0.name) + " " + $0.result.receipt.label.lowercased() }
        let shownDisposition: TurnFace.Step.Disposition? = if case .waitingOnPermission = verdict { nil } else { disposition }
        return MacChatTurnActivity(
            identity: identity,
            source: .toolResult,
            phase: .working,
            actionSummary: sanitized(ToolActivityPresentation.finished(name, outcome: verdict.wireValue, detail: inside, steps: steps, title: step)),
            delegateDisplayName: nil,
            outcome: outcome,
            occurredAt: instant,
            callName: name,
            callID: callID,
            disposition: shownDisposition,
            title: sanitized(step)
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

    static func sanitized(_ raw: String?) -> String? {
        TurnPresentationReducer.sanitized(
            raw,
            additionalRedactor: { NativeAppSecretRedactor.redactText($0) }
        )
    }
}
