import NativeAgentShared
import SwiftUI
// Blueprint: | `MobileHeldLine.swift` | What the user holds as they write on the phone, on one quiet line inside the box, let go by its x |

struct MobileHeldLine: View {
    let held: InHand
    let letGo: () -> Void

    var body: some View {
        HStack(spacing: NativeAgentSpacing.xs) {
            Label(held.shown, systemImage: held.kind.symbol)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel("Asking about " + held.shown)
            Button(action: letGo) {
                Image(systemName: "xmark.circle.fill")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Let go of this")
        }
        .font(.footnote)
        .foregroundStyle(AlivePalette.secondary)
        .padding(.leading, 12)
    }
}
