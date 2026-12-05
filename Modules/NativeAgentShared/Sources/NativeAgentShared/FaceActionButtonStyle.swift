import SwiftUI
// Blueprint: | `FaceActionButtonStyle.swift` | SwiftUI action button appearance and press state |

struct FaceActionButtonStyle: ButtonStyle {
    let fill: Color?

    func makeBody(configuration: Configuration) -> some View {
        FaceActionButtonBody(configuration: configuration, fill: fill)
    }
}

private struct FaceActionButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let fill: Color?
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        configuration.label
            .font(.callout)
            .lineLimit(1)
            .foregroundStyle(fill == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(Color.white))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background { if let fill { shape.fill(fill) } else { shape.fill(.quaternary) } }
            .contentShape(shape)
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
    }
}
