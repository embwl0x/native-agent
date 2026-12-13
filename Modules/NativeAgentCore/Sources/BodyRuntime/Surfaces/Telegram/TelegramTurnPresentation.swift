import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `TelegramTurnPresentation.swift` | `TelegramTurnPresentationPhase`: canonical lifecycle semantics |

public typealias TelegramTurnPresentationPhase = TurnPresentationPhase

public enum TelegramTurnPresentationReducer {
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
        case .toolUse(let id, let name, _):
            let action = TelegramPollLoop.progressMessage(for: event) ?? ToolActivityPresentation.progress(name)
            return TurnPresentationReducer.reduce(
                state,
                lifecycle: .tool(id: id, name: ToolActivityPresentation.title(name), action: action),
                at: instant
            )

        case .toolResult(let id, let name, let output):
            let reply = ToolResult(output)
            return TurnPresentationReducer.recordActivity(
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

        case .notice(let kind, let text):
            let lowerKind = kind.lowercased()
            if lowerKind.contains("timeout") || lowerKind.contains("stall") {
                return TurnPresentationReducer.recordActivity(
                    state,
                    phase: .stalled,
                    detail: text,
                    delegateName: nil,
                    at: instant
                )
            }
            if lowerKind.contains("retry") || lowerKind.contains("recovery") {
                return TurnPresentationReducer.reduce(
                    state,
                    lifecycle: .retrying(action: text),
                    at: instant
                )
            }
            if lowerKind.contains("waiting") {
                return TurnPresentationReducer.reduce(
                    state,
                    lifecycle: .waiting(action: text),
                    at: instant
                )
            }
            if lowerKind.contains("blocked") || lowerKind.contains("approval") {
                return TurnPresentationReducer.reduce(
                    state,
                    lifecycle: .blocked(reason: text),
                    at: instant
                )
            }
            return TurnPresentationReducer.reduce(
                state,
                lifecycle: .working(action: text),
                at: instant
            )

        case .delta:
            return TurnPresentationReducer.recordStreamProgress(
                state,
                accumulatedUTF16Length: accumulatedUTF16Length,
                at: instant
            )
        case .writing(let writing):
            return TurnPresentationReducer.recordMovement(state, writing: writing, at: instant)
        }
    }
}
