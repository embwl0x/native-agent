import SwiftUI
// Blueprint: | `FaceActionButtonStyle.swift` | SwiftUI action button appearance and press state, each giving under the press like every button (`gives`): a filled one, the plain chip a row's lead action wears, or a quiet word (secondary ink, the door's hover wash on hover and the chip's wash on press) for the rest, wrapping at accessibility text sizes; an unfilled one takes the style's `lever` look when the door supplies one; `faceQuietButton()` gives a face's own quiet control that look on the Mac and leaves the phone's automatic button, so a tap on its List row still fires it |

struct FaceActionButtonStyle: ButtonStyle {
    let fill: Color?
    var quiet = false

    func makeBody(configuration: Configuration) -> some View {
        FaceActionButtonBody(configuration: configuration, fill: fill, quiet: quiet)
    }
}

private struct FaceActionButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let fill: Color?
    let quiet: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.faceStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var hovering = false

    var body: some View {
        if fill == nil, let lever = style.lever { lever(configuration) }
        else if fill == nil, quiet { word }
        else { filled }
    }

    private static let wash = 0.14

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: NativeAgentRadius.control, style: .continuous) }

    private var filled: some View {
        configuration.label
            .font(.callout)
            .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            .foregroundStyle(fill == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(Color.white))
            .padding(.horizontal, 10)
            .padding(.vertical, NativeAgentSpacing.xs)
            .background { if let fill { shape.fill(fill) } else { shape.fill(.foreground.opacity(Self.wash)) } }
            .contentShape(shape)
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
            .gives(isEnabled && configuration.isPressed)
    }

    private var word: some View {
        let lifted = isEnabled && (hovering || configuration.isPressed)
        return configuration.label
            .font(.callout)
            .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            .foregroundStyle(lifted ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            .padding(.horizontal, NativeAgentSpacing.sm)
            .padding(.vertical, NativeAgentSpacing.xs)
            .background {
                if configuration.isPressed { shape.fill(.foreground.opacity(Self.wash)) } else { shape.fill(lifted ? style.elevation : .clear) }
            }
            .contentShape(shape)
            .opacity(isEnabled ? 1 : 0.45)
            .gives(isEnabled && configuration.isPressed)
            .onHover { hovering = $0 }
            .animation(Animation.respecting(NativeAgentMotion.quickCurve, reduceMotion: reduceMotion), value: lifted)
    }
}

extension View {
    @ViewBuilder func faceQuietButton() -> some View {
        #if os(macOS)
        buttonStyle(FaceActionButtonStyle(fill: nil))
        #else
        self
        #endif
    }
}
