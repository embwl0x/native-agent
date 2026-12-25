import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `TurnPresentationReducer+Stream.swift` | `TurnPresentationReducer`: a turn's stream events folded into its one presentation, for every door that renders it |

extension TurnPresentationReducer {
    static func noticePhase(kind: String) -> TurnPresentationPhase {
        let lower = kind.lowercased()
        if lower == "provider.reconnecting" || lower.contains("retry") || lower.contains("recovery") { return .retrying }
        if lower.contains("waiting") { return .waiting }
        if lower.contains("blocked") || lower.contains("approval") { return .blocked }
        if lower.contains("timeout") || lower.contains("stall") { return .stalled }
        return .working
    }

    public static func reduce(
        _ state: TurnPresentationState,
        progress event: TurnStreamEvent,
        accumulatedUTF16Length: Int,
        at instant: Date
    ) -> TurnPresentationState {
        guard !state.isTerminal else { return state }

        switch event {
        case .replyTextSettled, .proseKept, .shown, .final, .error, .unstartedStep:
            return state
        case .toolUse(let id, let name, let input):
            return reduce(
                state,
                lifecycle: .tool(id: id, name: ToolActivityPresentation.title(name),
                                 action: ToolActivityPresentation.progress(name, args: input.stringFields)),
                at: instant
            )

        case .toolResult(let id, let name, let output):
            let reply = ToolResult(output)
            let running = ProcessRun.underWay(reply)
            let detail = [ChatToolOutcome.explanation(reply.payload), ChatToolOutcome.remedy(reply.payload)].compactMap { $0 }.joined(separator: " · ")
            let next = recordActivity(
                state,
                phase: .working,
                detail: ToolActivityPresentation.finished(name,
                    outcome: (running ? ToolResult.ActivityVerdict.underWay : reply.activityVerdict).wireValue,
                    detail: running ? nil : detail),
                delegateName: nil,
                callID: id,
                endsCall: true,
                at: instant
            )
            guard ChatToolOutcome.isWaitingApproval(reply.payload) else { return next }
            return recordWaitingOnUser(next, step: ToolActivityPresentation.title(name))

        case .notice(let kind, let text):
            let phase = noticePhase(kind: kind)
            return recordActivity(state, phase: phase, detail: text, delegateName: nil, at: instant,
                                  resetStreamLength: phase == .retrying)

        case .delta:
            return recordStreamProgress(state, accumulatedUTF16Length: accumulatedUTF16Length, at: instant)
        case .writing(let writing):
            return recordMovement(state, writing: writing, at: instant)
        case .thinking:
            return recordThinking(state, at: instant)
        }
    }
}
