import NativeAgentShared
import SwiftUI
// Blueprint: | `SimpleMessageStanding.swift` | The quiet word under a message of ours in a helper's thread for what became of it, saying more when pressed |

struct SimpleMessageStanding: View {
    let standing: ContactMessageStanding
    @State private var isOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
            if let detail = standing.detail {
                Button { isOpen.toggle() } label: { Text(standing.word) }
                    .buttonStyle(.plain)
                    .accessibilityHint(isOpen ? "Hides what I know about this message" : "Says what I know about this message")
                if isOpen { Text(detail).textSelection(.enabled) }
            } else { Text(standing.word) }
        }
        .font(ShellType.caption)
        .foregroundStyle(ShellInk.quiet)
    }
}
