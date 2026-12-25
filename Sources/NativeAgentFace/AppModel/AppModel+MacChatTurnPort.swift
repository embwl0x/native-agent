import Foundation
import NativeAgentShared
// Blueprint: | `AppModel+MacChatTurnPort.swift` | Renderer Stop requests naming the displayed turn; execution, continuations and turn settlement belong to the body |

@MainActor
extension AppModel {
    func stopTurn(_ turn: String?, in session: String) {
        Task { await requestChatStop(session: session, turn: turn.flatMap { $0.isEmpty ? nil : $0 }) }
    }

    func requestChatStop(session: String, turn: String?) async {
        do {
            switch try await checkedFaceAct(.stop(session: session, expectedTurn: turn)) {
            case .acknowledged: break
            case .result(.string(let words)): systemToasts.push(info: words)
            default: throw chatProtocolFailure("a Stop acknowledgement.")
            }
        } catch { setFailureStatus(error, action: "stop the conversation"); systemToasts.push(error: statusText) }
    }
}
