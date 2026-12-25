import BodyRuntime
import NativeAgentShared
import SwiftUI
// Blueprint: | `MenuBarAskItems.swift` | The menu bar's first lines: Ask, which brings up the same chat the shortcuts do, and what the user doesn't know yet, in the words the chat's capsule says it, landing on the same card |

struct MenuBarAskItems: View {
    let appModel: AppModel

    var body: some View {
        Button("Ask", systemImage: "bubble.left") { AppDelegate.handOver(HandOver()) }
        let words = appModel.face.slot(.counts).select("forYou.menuBar", as: CountsFace.self) { $0?.words }
        Button(words ?? "What's new", systemImage: "bell") { AppDelegate.showWaitingIfInstalled() }
    }
}
