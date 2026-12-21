import NativeAgentShared
import SwiftUI
// Blueprint: | `ShellControls.swift` | The Mac's control treatments: `ShellInk`, the three inks (text, quiet, faint) and the two status inks (trouble, calm) as one style that takes the HUD's own white levels and the glass's status inks wherever it is drawn on HUD glass and the shell's inks everywhere else, `.shellFocusRing(_:focused:)`, `.shellPlain` words and `.shellGlyph` glyphs (quiet ink that lifts on hover, a fill on press, eased unless Reduce Motion is on; inside the HUD a wash of the HUD's ink for both), `.shellProminent` fills, and `ShellCloseGlyph`, the one close glyph for bars too tight for a word |

enum ShellInk: ShapeStyle {
    case text, quiet, faint, trouble, calm

    func resolve(in environment: EnvironmentValues) -> Color {
        guard environment.hudInk else {
            switch self {
            case .text: return NativeAgentShell.text
            case .quiet: return NativeAgentShell.secondary
            case .faint: return NativeAgentShell.tertiary
            case .trouble: return NativeAgentShell.trouble
            case .calm: return NativeAgentShell.calm
            }
        }
        switch self {
        case .text: return .white
        case .quiet: return environment.faceSecondaryInk ?? .white.opacity(HUDGlass.secondaryInk)
        case .faint: return .white.opacity(HUDGlass.tertiaryInk)
        case .trouble: return FaceStyle.Inks.glass.trouble
        case .calm: return FaceStyle.Inks.glass.calm
        }
    }
}

extension View {
    func shellFocusRing<S: InsettableShape>(_ shape: S, focused: Bool) -> some View {
        modifier(ShellFocusRing(shape: shape, focused: focused))
    }
}

private struct ShellFocusRing<S: InsettableShape>: ViewModifier {
    let shape: S
    let focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var window

    func body(content: Content) -> some View {
        content.overlay {
            shape
                .strokeBorder(ShellInk.text, lineWidth: focused && window == .key ? NativeAgentShellLayout.focusRingWidth : 0)
                .animation(Animation.respecting(NativeAgentMotion.quickCurve, reduceMotion: reduceMotion), value: focused)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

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
        if hud { return lifted ? AnyShapeStyle(ForegroundStyle().opacity(HUDGlass.wash * (pressed ? 2 : 1))) : AnyShapeStyle(Color.clear) }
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
    func makeBody(configuration: Configuration) -> some View {
        ShellProminentButtonBody(configuration: configuration)
    }
}

private struct ShellProminentButtonBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ShellRadius.control, style: .continuous)
        let fill = NativeAgentShell.text
        let ink = NativeAgentShell.room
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
