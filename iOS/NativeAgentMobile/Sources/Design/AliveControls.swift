import SwiftUI
import Foundation
import NativeAgentShared
import UIKit
// Blueprint: | `AliveControls.swift` | The presence dot, search, status notes and their worded action, the glass plate and the page's control tint (the text ink, never the haze), and the haze setting |

struct AliveStatusDot: View {
    enum State { case here, working, waiting, away }
    let state: State
    @AppStorage(HazeColor.key) private var colorRaw = HazeColor.defaultValue.rawValue
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let color: Color = state == .away
            ? AlivePalette.tertiary
            : HazeColor(stored: colorRaw).control(dark: colorScheme == .dark, labelled: false)
        Circle()
            .fill(color)
            .frame(width: AliveMetrics.dot, height: AliveMetrics.dot)
            .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
            .shadow(color: color.opacity(state == .away ? 0 : 0.7), radius: state == .here ? 4 : 7)
            .accessibilityHidden(true)
    }
}

struct AliveSearchField: View {
    let prompt: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: NativeAgentSpacing.sm) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(AlivePalette.secondary)
                .accessibilityHidden(true)
            TextField(prompt, text: $text)
                .font(.body)
                .foregroundStyle(AlivePalette.text)
                .submitLabel(.search)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(AlivePalette.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, AliveMetrics.rowInsetH)
        .frame(minHeight: NativeAgentMobileTheme.Layout.controlHeight + NativeAgentSpacing.xs)
        .aliveGlass(in: Capsule(), interactive: true)
    }
}

struct AliveStatusNote: View {
    var systemImage = "clock"
    let text: String
    var actionTitle: String? = nil
    var actionHint: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: NativeAgentSpacing.sm) {
            Image(systemName: systemImage).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(text).fixedSize(horizontal: false, vertical: true)
                if let actionTitle, let action {
                    AliveNoteAction(title: actionTitle, hint: actionHint, action: action)
                }
            }
        }
        .font(.footnote)
        .foregroundStyle(AlivePalette.secondary)
        .padding(.horizontal, NativeAgentSpacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct AliveNoteAction: View {
    let title: String
    var hint: String? = nil
    let action: () -> Void

    var body: some View {
        Button(title, action: action)
            .font(.footnote.weight(.semibold))
            .buttonStyle(.plain)
            .foregroundStyle(AlivePalette.text)
            .frame(minHeight: NativeAgentMobileTheme.Layout.controlHeight)
            .contentShape(Rectangle())
            .accessibilityHint(hint ?? "")
    }
}


extension View {
    func aliveGlass<S: Shape>(in shape: S, interactive: Bool = false, tint: Color? = nil) -> some View {
        modifier(AliveGlass(shape: shape, interactive: interactive, tint: tint))
    }

    @ViewBuilder func aliveHiddenTitle() -> some View {
        toolbar(removing: .title)
    }

    func aliveTint() -> some View { tint(AlivePalette.text) }
}

private struct AliveGlass<S: Shape>: ViewModifier {
    let shape: S
    let interactive: Bool
    let tint: Color?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(tint ?? AlivePalette.solidSurface, in: shape)
                .overlay(shape.stroke(AlivePalette.hairline, lineWidth: NativeAgentMobileTheme.Layout.hairline))
        } else {
            content.glassEffect(glass, in: shape)
        }
    }

    private var glass: Glass {
        var glass = NativeAgentMobileTheme.plateGlass
        if let tint { glass = glass.tint(tint) }
        return interactive ? glass.interactive() : glass
    }
}

extension HazeColor {
    @MainActor static var settingControl: PhoneLocalSetting {
        PhoneLocalSetting(id: "phone.haze_color", label: "iPhone haze", type: "choice",
            choices: HazeColor.allCases.map(\.rawValue), read: {
                guard let saved = UserDefaults.standard.object(forKey: HazeColor.key) else { return HazeColor.defaultValue.rawValue }
                guard let raw = saved as? String, HazeColor(stored: raw) != .unavailable else {
                    throw PhoneLocalSetting.failure("The saved iPhone haze is invalid. Choose a haze in iPhone NativeAgent Settings.")
                }
                return raw
            }, write: { raw, authority in
                guard HazeColor.allCases.contains(where: { $0.rawValue == raw }) else { throw PhoneLocalSetting.failure("Choose a listed haze.") }
                try authority.checkMutation(Self.settingControl.read())
                UserDefaults.standard.set(raw, forKey: HazeColor.key)
            })
    }
}
