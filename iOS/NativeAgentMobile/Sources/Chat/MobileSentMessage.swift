import SwiftUI
import NativeAgentShared
// Blueprint: | `MobileSentMessage.swift` | A message of ours in a contact's thread with one quiet line under it: when it went and what became of it, saying more when pressed |

struct MobileSentMessage: View {
    let text: String
    let time: String?
    let standing: ContactMessageStanding
    @State private var isOpen = false

    private var line: String { [time, standing.word].compactMap { $0 }.joined(separator: " · ") }

    var body: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            Text(text).textSelection(.enabled)
            VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
                if let detail = standing.detail, !detail.isEmpty {
                    Button { isOpen.toggle() } label: {
                        Text(line).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(isOpen ? "Hides what I know about this message" : "Says what I know about this message")
                    if isOpen { Text(detail).textSelection(.enabled) }
                } else {
                    Text(line)
                }
            }
            .font(.footnote)
            .foregroundStyle(AlivePalette.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
