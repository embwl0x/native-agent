import NativeAgentShared
import SwiftUI
// Blueprint: | `MacChatOtherSessionsBanner.swift` | Shared cross-conversation movement with existing navigation; its Stop names the turn it shows |

struct MacChatOtherSessionsBanner: View {
    @Environment(AppModel.self) private var appModel
    let sessionID: String
    var onGoTo: ((String) -> Void)? = nil

    var body: some View {
        let movements = appModel.turnSessionsFace?.movements(outside: sessionID) ?? []
        TurnElsewhereLine(
            movements: movements,
            open: onGoTo ?? { session in
                appModel.openConversation(session)
                ApplicationLifetime.shared.request(.sidebar(.chat))
            },
            stop: { session in appModel.stopTurn(movements.first { $0.identity.sessionId == session }?.identity.turnId, in: session) }
        )
    }
}
