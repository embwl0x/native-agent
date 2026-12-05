import SwiftUI
// Blueprint: | `MobileChatComposerField.swift` | Composer draft field, layout and focus binding |

struct MobileChatComposerField: View {
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    let draft: MobileChatDraft
    let placeholder: String
    @Binding var focused: Bool
    let accessibilitySize: Bool
    let isSwitchingSession: Bool
    let onSubmit: () -> Void

    var body: some View {
        let maxLines = verticalSizeClass == .compact ? 2 : (accessibilitySize ? 8 : 5)
        MobileComposerTextView(text: draft.text, placeholder: placeholder, isFocused: focused, maxLines: maxLines,
                               enabled: !isSwitchingSession, onChange: { draft.text = $0 }, onFocus: { focused = $0 }, onSubmit: onSubmit)
            .overlay(alignment: .topLeading) {
                if draft.isEmpty {
                    Text(placeholder)
                        .font(.system(.body, weight: .regular))
                        .foregroundStyle(AlivePalette.secondary)
                        .lineLimit(1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, 11)
            .frame(minHeight: 44)
    }
}
