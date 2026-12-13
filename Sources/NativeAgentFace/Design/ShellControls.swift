import NativeAgentShared
import SwiftUI
// Blueprint: | `ShellControls.swift` | The Mac's control treatments: `.shellPlain` words and `.shellGlyph` glyphs (quiet ink that lifts on hover, a fill on press, eased unless Reduce Motion is on; inside the HUD a wash of the HUD's ink for both), `.shellProminent` and `.shellAnswer` fills, and `ShellCloseGlyph`, the one close glyph for bars too tight for a word |

struct ShellPlainButtonStyle: ButtonStyle {
    enum Fit { case word, glyph }
    static let wordPad = NativeAgentSpacing.sm
    var fit: Fit = .word

    func makeBody(configuration: Configuration) -> some View {
        ShellPlainButtonBody(configuration: configuration, fit: fit)
    }
}

private struct ShellPlainButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let fit: ShellPlainButtonStyle.Fit
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.hudInk) private var hud
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        let pressed = isEnabled && configuration.isPressed
        let lifted = isEnabled && (hovering || configuration.isPressed)
        let shape = fit == .glyph
            ? AnyShape(Circle())
            : AnyShape(RoundedRectangle(cornerRadius: ShellRadius.control, style: .continuous))
        sized
            .foregroundStyle(ink(lifted: lifted))
            .background(fill(pressed: pressed, lifted: lifted), in: shape)
            .contentShape(shape)
            .onHover { hovering = $0 }
            .animation(Animation.respecting(NativeAgentMotion.quickCurve, reduceMotion: reduceMotion), value: [hovering, configuration.isPressed])
    }

    private func fill(pressed: Bool, lifted: Bool) -> AnyShapeStyle {
        if hud { return lifted ? AnyShapeStyle(ForegroundStyle().opacity(HUDGlass.wash)) : AnyShapeStyle(Color.clear) }
        if pressed { return AnyShapeStyle(NativeAgentShell.pressedFill) }
        return AnyShapeStyle(lifted ? NativeAgentShell.quietFill : Color.clear)
    }

    private func ink(lifted: Bool) -> AnyShapeStyle {
        switch (hud, isEnabled, lifted) {
        case (true, false, _): AnyShapeStyle(.tertiary)
        case (true, true, true): AnyShapeStyle(.primary)
        case (true, true, false): AnyShapeStyle(.secondary)
        case (false, false, _): AnyShapeStyle(NativeAgentShell.tertiary)
        case (false, true, true): AnyShapeStyle(NativeAgentShell.text)
        case (false, true, false): AnyShapeStyle(NativeAgentShell.secondary)
        }
    }

    @ViewBuilder private var sized: some View {
        switch fit {
        case .word:
            configuration.label
                .lineLimit(1)
                .padding(.horizontal, ShellPlainButtonStyle.wordPad)
                .frame(minHeight: NativeAgentShellLayout.controlHeight)
        case .glyph:
            configuration.label
                .frame(minWidth: NativeAgentShellLayout.controlHeight, minHeight: NativeAgentShellLayout.controlHeight)
        }
    }
}

struct ShellProminentButtonStyle: ButtonStyle {
    var answersAsk = false

    func makeBody(configuration: Configuration) -> some View {
        ShellProminentButtonBody(configuration: configuration, answersAsk: answersAsk)
    }
}

private struct ShellProminentButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let answersAsk: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ShellRadius.control, style: .continuous)
        let fill = answersAsk ? NativeAgentBrand.accentDeep : NativeAgentShell.text
        let ink = answersAsk ? Color.white : NativeAgentShell.room
        configuration.label
            .font(ShellType.labelSemibold)
            .lineLimit(1)
            .padding(.horizontal, NativeAgentSpacing.md)
            .frame(minHeight: NativeAgentShellLayout.controlHeight)
            .foregroundStyle(isEnabled ? ink : NativeAgentShell.tertiary)
            .background(isEnabled ? fill : NativeAgentShell.quietFill, in: shape)
            .opacity(isEnabled && configuration.isPressed ? 0.8 : 1)
            .contentShape(shape)
    }
}

extension ButtonStyle where Self == ShellPlainButtonStyle {
    static var shellPlain: ShellPlainButtonStyle { ShellPlainButtonStyle() }
    static var shellGlyph: ShellPlainButtonStyle { ShellPlainButtonStyle(fit: .glyph) }
}

extension ButtonStyle where Self == ShellProminentButtonStyle {
    static var shellProminent: ShellProminentButtonStyle { ShellProminentButtonStyle() }
    static var shellAnswer: ShellProminentButtonStyle { ShellProminentButtonStyle(answersAsk: true) }
}

struct ShellCloseGlyph: View {
    var label = "Close"
    var cancels = false
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(ShellType.glyph)
        }
        .buttonStyle(.shellGlyph)
        .keyboardShortcut(cancels ? KeyboardShortcut.cancelAction : nil)
        .help(label)
        .accessibilityLabel(label)
    }
}
