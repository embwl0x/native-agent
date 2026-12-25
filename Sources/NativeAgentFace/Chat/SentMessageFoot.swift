import NativeAgentShared
import SwiftUI
// Blueprint: | `SentMessageFoot.swift` | `SentMessageFoot`: what stands under the user's own message that did not go, in the transcript and in a helper's thread: why, Send again, Edit and Remove |

struct SentMessageFoot: View {
    let hold: SentMessageHold
    let act: (SentMessageAct) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: NativeAgentSpacing.sm) {
            Text(hold.words)
                .font(ShellType.caption)
                .foregroundStyle(hold.refused ? ShellInk.trouble : ShellInk.quiet)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
            Button(hold.refused ? "Send again" : "Send") { act(.sendAgain) }.fixedSize()
            Button("Edit") { act(.edit) }.fixedSize()
            Button("Remove") { act(.remove) }.fixedSize()
        }
        .buttonStyle(.shellPlain)
        .font(ShellType.captionMedium)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Your message was not sent")
    }
}
