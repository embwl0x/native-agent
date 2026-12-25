import CoreGraphics
import SwiftUI
// Blueprint: | `MobileChatComposerField.swift` | Composer draft field, layout and focus binding |

struct MobileChatComposerField: View {
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    let box: ChatBox
    let draft: MobileChatDraft
    let placeholder: String
    @Binding var focused: Bool
    let room: CGFloat?
    @ScaledMetric(relativeTo: .body) private var line: CGFloat = 22
    let isSwitchingSession: Bool
    let onSubmit: () -> Void

    var body: some View {
        let maxLines = room.map { max(1, Int($0 / (3 * line))) } ?? (verticalSizeClass == .compact ? 2 : 5)
        MobileComposerTextView(box: box, draft: draft, timesPut: draft.timesPut, placeholder: placeholder, isFocused: focused, maxLines: maxLines,
                               enabled: !isSwitchingSession, onFocus: { focused = $0 }, onSubmit: onSubmit)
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
