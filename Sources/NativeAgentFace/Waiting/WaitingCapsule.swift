import NativeAgentShared
import SwiftUI
// Blueprint: | `WaitingCapsule.swift` | The chat header's one sign of what the user doesn't know yet: how many things wait on them, or that it could not be read, else what is new in Today's words, pressing to the thing itself or the card, which opens here from the menu bar and the Dock with nothing new too |

struct WaitingCapsule: View {
    var takesLanding = false
    @Environment(AppModel.self) private var appModel
    @Environment(\.chatStage) private var chatStage
    @State private var press = WaitingPress()

    var body: some View {
        let list = appModel.waitingList, words = appModel.forYou
        ZStack {
            Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
            if let words {
                Button { press.press(appModel) } label: {
                    HStack(spacing: NativeAgentShellLayout.dotGap) {
                        if !list.matters.isEmpty { NeedsYouDot() }
                        Text(words).font(ShellType.labelMedium).foregroundStyle(ShellInk.text).lineLimit(1)
                    }
                    .padding(.horizontal, NativeAgentSpacing.md)
                    .padding(.vertical, NativeAgentSpacing.xs)
                    .background(NativeAgentShell.softFill, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.shellPlain)
                .help(list.issue ?? (list.matters.isEmpty ? "What's new for you" : "What waits on you"))
                .accessibilityHint(press.only(appModel) == nil ? "Opens the list" : "Opens it with its answers")
                .accessibilityIdentifier("chat.waiting.capsule")
                .transition(NativeAgentMotion.pop())
            }
        }
        .waitingPopover(press)
        .animation(NativeAgentMotion.spring, value: words == nil)
        .waitingLands(on: press, when: takesLanding && chatStage.shown)
    }
}
