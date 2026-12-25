import NativeAgentShared
import SwiftUI
// Blueprint: | `BehindHUD.swift` | `BehindHUD`: what the main window holds while the HUD is the app: the open conversation restored, and the session list and layout observed; no sidebar, page, transcript or composer is built until the window is back |

struct BehindHUD: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .modifier(FaceObservation(demand: .key(.sessions)))
            .modifier(FaceObservation(demand: .key(.layout)))
            .liveTask { await appModel.loadChatState() }
            .onChange(of: appModel.activeChatSessionId) { _, now in WorkPaneState.shared.follow(now) }
    }
}
