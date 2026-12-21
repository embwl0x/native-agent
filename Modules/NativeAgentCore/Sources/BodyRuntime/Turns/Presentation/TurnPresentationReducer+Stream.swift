import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `TurnPresentationReducer+Stream.swift` | `TurnPresentationReducer`: a turn's stream events folded into its one presentation, for every door that renders it |

extension TurnPresentationReducer {
    public static func reduce(
        _ state: TurnPresentationState,
        progress event: TurnStreamEvent,
        accumulatedUTF16Length: Int,
        at instant: Date
    ) -> TurnPresentationState {
        guard !state.isTerminal else { return state }

        switch event {
        case .replyTextSettled, .final, .error, .unstartedStep:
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
            let next = recordActivity(
                state,
                phase: .working,
                detail: ToolActivityPresentation.finished(name,
                    outcome: reply.activityVerdict.wireValue,
                    detail: [ChatToolOutcome.explanation(reply.payload), ChatToolOutcome.remedy(reply.payload)].compactMap { $0 }.joined(separator: " · ")),
                delegateName: nil,
                callID: id,
                endsCall: true,
                at: instant
            )
            guard ChatToolOutcome.isWaitingApproval(reply.payload) else { return next }
            return recordWaitingOnUser(next, step: ToolActivityPresentation.title(name))

        case .notice(let kind, let text):
            let lowerKind = kind.lowercased()
            if lowerKind.contains("timeout") || lowerKind.contains("stall") {
                return recordActivity(state, phase: .stalled, detail: text, delegateName: nil, at: instant)
            }
            if lowerKind.contains("retry") || lowerKind.contains("recovery") {
                return reduce(state, lifecycle: .retrying(action: text), at: instant)
            }
            if lowerKind.contains("waiting") {
                return reduce(state, lifecycle: .waiting(action: text), at: instant)
            }
            if lowerKind.contains("blocked") || lowerKind.contains("approval") {
                return reduce(state, lifecycle: .blocked(reason: text), at: instant)
            }
            return reduce(state, lifecycle: .working(action: text), at: instant)

        case .delta:
            return recordStreamProgress(state, accumulatedUTF16Length: accumulatedUTF16Length, at: instant)
        case .writing(let writing):
            return recordMovement(state, writing: writing, at: instant)
        }
    }
}
