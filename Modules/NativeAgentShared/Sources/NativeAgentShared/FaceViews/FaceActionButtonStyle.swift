import SwiftUI
// Blueprint: | `FaceActionButtonStyle.swift` | SwiftUI action button appearance and press state; an unfilled one takes the style's `lever` look when the door supplies one |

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
    @Environment(\.faceStyle) private var style

    var body: some View {
        if fill == nil, let lever = style.lever { lever(configuration) } else { filled }
    }

    private var filled: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return configuration.label
            .font(.callout)
            .lineLimit(1)
            .foregroundStyle(fill == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(Color.white))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background { if let fill { shape.fill(fill) } else { shape.fill(.foreground.opacity(0.14)) } }
            .contentShape(shape)
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
    }
}
