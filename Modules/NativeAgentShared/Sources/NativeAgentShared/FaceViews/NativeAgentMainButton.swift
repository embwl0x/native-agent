import SwiftUI
// Blueprint: | `NativeAgentMainButton.swift` | `NativeAgentMainButton`, the one main button of the Mac window and the phone: the text ink with the room's ink on it, giving under the press, a compact rounded control on the Mac and a full-height capsule on the phone; what answers something waiting on the user wears the teal answer fill instead (`FaceActionButtonStyle`) |

public struct NativeAgentMainButton: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        NativeAgentMainButtonBody(configuration: configuration)
    }
}

public extension ButtonStyle where Self == NativeAgentMainButton {
    static var nativeAgentMain: NativeAgentMainButton { NativeAgentMainButton() }
}

private struct NativeAgentMainButtonBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled

    #if os(iOS)
    private static let shape = AnyShape(Capsule())
    private static let height: CGFloat = 48
    private static let inset = NativeAgentSpacing.lg
    private static let lines: Int? = nil
    #else
    private static let shape = AnyShape(RoundedRectangle(cornerRadius: NativeAgentRadius.control, style: .continuous))
    private static let height: CGFloat = 24
    private static let inset = NativeAgentSpacing.md
    private static let lines: Int? = 1
    #endif

    var body: some View {
        let pressed = isEnabled && configuration.isPressed
        configuration.label
            .font(.body.weight(.semibold))
            .lineLimit(Self.lines)
            .multilineTextAlignment(.center)
            .padding(.horizontal, Self.inset)
            .padding(.vertical, Self.lines == nil ? NativeAgentSpacing.sm : 0)
            .frame(minHeight: Self.height)
            .foregroundStyle(isEnabled ? NativeAgentMaterial.room : NativeAgentMaterial.tertiary)
            .background(isEnabled ? NativeAgentMaterial.text : NativeAgentMaterial.softFill, in: Self.shape)
            .opacity(pressed ? 0.8 : 1)
            .gives(pressed)
            .contentShape(Self.shape)
    }
}
