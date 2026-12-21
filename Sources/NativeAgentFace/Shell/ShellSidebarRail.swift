import NativeAgentShared
import SwiftUI

// Blueprint: | `ShellSidebarRail.swift` | The rail, a plate floating one step in from the window on every side; place rows shared with Simple and the HUD (in the word inks the HUD turns to its own), the Desk row's waiting mark, the selection bar that travels on a spring, and the focus ring; `.shellRow`, the one row button for place rows, Simple's and the HUD's fold lines and rows and the HUD's Lock layout: `.shellPlain`'s inks and fills for hover and press, the wash drawn 4 pt in from the row's sides while the whole row rectangle takes the click and the label keeps the row's width, its words on the place words' edge (`shellRowLabel`) |

struct SessionNavigationNotice: View {
    @Environment(AppModel.self) private var appModel
    var body: some View {
        ConversationReadNotice(detail: appModel.face.slot(.sessionNavigation).select("navigationNotice", as: SessionNavigationFace.self) {
            (value: SessionNavigationFace?) -> String? in
            guard let status = value else { return "Waiting on the conversation list…" }
            if let issue = status.issue { return issue }
            return status.hasLoadedIndex ? nil : "Waiting on the conversation list…"
        })
    }
}

struct ConversationReadNotice: View {
    let detail: String?
    var body: some View {
        if let detail {
            Label(detail, systemImage: "exclamationmark.triangle")
                .font(ShellType.caption)
                .foregroundStyle(ShellInk.quiet)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("conversations.read-unavailable")
        }
    }
}

struct ShellRailItem: View {
    var title: String
    var help: String
    var identifier: String
    var isSelected: Bool
    var needsYou: Bool = false
    var attentionUnavailable = false
    var onSelect: () -> Void
    var barNamespace: Namespace.ID
    let reach: (Bool) -> Void

    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: NativeAgentSpacing.xs) {
                Text(title)
                    .font(ShellType.rail)
                    .foregroundStyle(isSelected || hovering ? ShellInk.text : ShellInk.quiet)
                    .animation(
                        Animation.respecting(NativeAgentMotion.quick, reduceMotion: reduceMotion),
                        value: [isSelected, hovering]
                    )
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                if needsYou {
                    NeedsYouDot()
                } else if attentionUnavailable {
                    Image(systemName: "questionmark.circle")
                        .font(ShellType.caption)
                        .foregroundStyle(ShellInk.quiet)
                        .help("I can't tell whether anything is waiting on you. Open Today to see why.")
                }
                Spacer(minLength: 0)
            }
            .shellRowLabel()
            .frame(minHeight: NativeAgentShellLayout.railItemHeight)
            .overlay(alignment: .leading) {
                let bar = ShellRailBar()
                if reduceMotion {
                    bar.opacity(isSelected ? 1 : 0)
                        .animation(NativeAgentMotion.crossfade, value: isSelected)
                } else if isSelected {
                    bar.matchedGeometryEffect(
                        id: ShellSidebarRail.selectionBarID,
                        in: barNamespace
                    )
                }
            }
        }
        .buttonStyle(.shellRow)
        .shellKeyboardTarget(.rail)
        .onKeyPress(.return) { onSelect(); return .handled }
        .onHover { hovering = $0; reach($0) }
        .onDisappear { hovering = false; reach(false) }
        .help(help)
        .accessibilityIdentifier(identifier)
        .accessibilityLabel(attentionUnavailable
            ? "\(title), attention unavailable"
            : needsYou ? "\(title), waiting for you" : title)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

struct ShellRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ShellRowButtonBody(configuration: configuration)
    }
}

private struct ShellRowButtonBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.hudInk) private var hud
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        let pressed = isEnabled && configuration.isPressed
        let lifted = isEnabled && (hovering || configuration.isPressed)
        configuration.label
            .foregroundStyle(ink(lifted: lifted))
            .background {
                RoundedRectangle(cornerRadius: ShellRadius.control, style: .continuous)
                    .fill(fill(pressed: pressed, lifted: lifted))
                    .padding(.horizontal, NativeAgentSpacing.xs)
            }
            .contentShape(Rectangle())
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
}

extension ButtonStyle where Self == ShellRowButtonStyle {
    static var shellRow: ShellRowButtonStyle { ShellRowButtonStyle() }
}

extension View {
    func shellRowLabel(trailing: CGFloat = 0) -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, NativeAgentShellLayout.railWordInset)
            .padding(.trailing, trailing)
    }
}

struct ShellRailBar: View {
    var body: some View {
        Capsule(style: .continuous)
            .fill(ShellInk.text)
            .frame(width: NativeAgentShellLayout.barWidth, height: NativeAgentShellLayout.barHeight)
            .padding(.leading, NativeAgentShellLayout.barInset)
    }
}

struct ShellRailFocusRing: View {
    @FacePreference(HazeColor.key) private var hazeRaw = HazeColor.defaultValue.rawValue
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var ringColor: Color {
        if contrast == .increased { return NativeAgentShell.text }
        let haze = HazeColor(stored: hazeRaw)
        return colorScheme == .dark ? haze.edgeLight : Color(nsColor: haze.control(dark: false, labelled: false))
    }

    var body: some View {
        FacePreferences(keys: [HazeColor.key]) { preferenceContent }
    }

    private var preferenceContent: some View {
        RoundedRectangle(cornerRadius: ShellRadius.card, style: .continuous)
            .strokeBorder(ringColor, lineWidth: colorScheme == .light || contrast == .increased ? NativeAgentShellLayout.focusRingWidth : 1.5)
            .padding(NativeAgentSpacing.xs)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct ShellSidebarRail: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.layoutProfile) private var layoutProfile
    var surface: ShellSurface
    var choose: (ShellSurface, [ShellRailRow]) -> Void

    static let selectionBarID = "shell.rail.selection-bar"
    @Namespace private var selectionBar
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HouseGlassContainer(spacing: 0) { rail }
    }

    private var rail: some View {
        SurfaceLayoutContent(appModel.shellLayout) { layout in
        let surfaces = ShellSurface.shown(layout, profile: layoutProfile)
        VStack(spacing: NativeAgentSpacing.xs) {
            SessionNavigationNotice()
            ForEach(surfaces.filter { $0.surface != .diagnostics }) { row($0) }
            Spacer(minLength: NativeAgentSpacing.sm)
            if let foot = surfaces.first(where: { $0.surface == .diagnostics }) { row(foot) }
        }
        .animation(
            Animation.respecting(NativeAgentMotion.spring, reduceMotion: reduceMotion),
            value: surface
        )
        }
        .padding(.vertical, NativeAgentSpacing.sm)
        .frame(width: NativeAgentShellLayout.railWidth)
        .frame(maxHeight: .infinity)
        .background {
            ThinkingGlow(kind: .shimmer, cornerRadius: NativeAgentShellLayout.railPlateRadius)
        }
        .houseSurface(
            in: RoundedRectangle(cornerRadius: NativeAgentShellLayout.railPlateRadius, style: .continuous),
            opaqueFill: nil
        )
        .padding([.top, .bottom, .leading], NativeAgentShellLayout.railPlateInset)
        .padding(.trailing, NativeAgentShellLayout.railPlateInset)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Places")
    }

    private func row(_ shown: ShellSurfacePages) -> some View {
        ShellPlaceRow(place: shown, isSelected: shown.surface == surface, barNamespace: selectionBar) { choose(shown.surface, shown.pages) }
    }
}

struct ShellPlaceRow: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.shellReach) private var reach
    let place: ShellSurfacePages
    let isSelected: Bool
    let barNamespace: Namespace.ID
    var simple = false
    let onSelect: () -> Void

    var body: some View {
        let title = place.surface.title(agentName: appModel.agentDisplayName, simple: simple)
        let words = ShellPageWords(appModel, pages: place.pages)
        let help = place.pages.map { words.title($0) }.joined(separator: ", ")
        let identifier = "sidebar.surface.\(place.surface.rawValue)"
        Group {
            if place.surface == .desk {
                ShellAttentionRailItem(title: title, help: help, identifier: identifier, isSelected: isSelected,
                                      barNamespace: barNamespace, onSelect: onSelect, reach: reaching)
            } else {
                ShellRailItem(title: title, help: help, identifier: identifier, isSelected: isSelected,
                              onSelect: onSelect, barNamespace: barNamespace, reach: reaching)
            }
        }.modifier(ShellPageWordObservation(pages: place.pages))
    }

    private func reaching(_ near: Bool) {
        guard let reach else { return }
        reach.toward(reach.opening(place.surface, pages: place.pages), near: near, from: "rail." + place.surface.rawValue)
    }
}

private struct ShellAttentionRailItem: View {
    @Environment(AppModel.self) private var appModel
    let title: String
    let help: String
    let identifier: String
    let isSelected: Bool
    let barNamespace: Namespace.ID
    let onSelect: () -> Void
    let reach: (Bool) -> Void

    var body: some View {
        let waiting = appModel.waitingOnPerson
        ShellRailItem(title: title, help: help, identifier: identifier, isSelected: isSelected, needsYou: waiting == true,
                      attentionUnavailable: waiting == nil, onSelect: onSelect, barNamespace: barNamespace, reach: reach)
    }
}
