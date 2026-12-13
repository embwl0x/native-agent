import NativeAgentShared
import SwiftUI

// Blueprint: | `ShellSidebarRail.swift` | The rail; place rows shared with Simple, the Desk row's waiting mark, selection bar and focus ring |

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
                .foregroundStyle(NativeAgentShell.secondary)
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

    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: NativeAgentSpacing.xs) {
                Text(title)
                    .font(ShellType.rail)
                    .foregroundStyle(isSelected ? NativeAgentShell.text
                        : (hovering ? NativeAgentShell.hoverInk : NativeAgentShell.secondary))
                    .animation(
                        Animation.respecting(NativeAgentMotion.quick, reduceMotion: reduceMotion),
                        value: [isSelected, hovering]
                    )
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                if needsYou {
                    Circle()
                        .fill(NativeAgentShell.needsYou)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                } else if attentionUnavailable {
                    Image(systemName: "questionmark.circle")
                        .font(ShellType.caption)
                        .foregroundStyle(NativeAgentShell.secondary)
                        .help("I can't tell whether anything is waiting on you. Open Today to see why.")
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, NativeAgentShellLayout.railWordInset)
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
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .shellKeyboardTarget(.rail)
        .onKeyPress(.return) { onSelect(); return .handled }
        .onHover { hovering = $0 }
        .onDisappear { hovering = false }
        .help(help)
        .accessibilityIdentifier(identifier)
        .accessibilityLabel(attentionUnavailable
            ? "\(title), attention unavailable"
            : needsYou ? "\(title), waiting for you" : title)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

struct ShellRailBar: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 1, style: .continuous)
            .fill(NativeAgentShell.text)
            .frame(width: 2, height: 20)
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
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(ringColor, lineWidth: colorScheme == .light || contrast == .increased ? 2 : 1.5)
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
            Animation.respecting(NativeAgentMotion.standard, reduceMotion: reduceMotion),
            value: surface
        )
        }
        .padding(.top, 14 - NativeAgentShellLayout.railPlateInset)
        .padding(.bottom, 14 - NativeAgentShellLayout.railPlateInset)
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
        .padding(.trailing, 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Places")
    }

    private func row(_ shown: ShellSurfacePages) -> some View {
        ShellPlaceRow(place: shown, isSelected: shown.surface == surface, barNamespace: selectionBar) { choose(shown.surface, shown.pages) }
    }
}

struct ShellPlaceRow: View {
    @Environment(AppModel.self) private var appModel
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
                                      barNamespace: barNamespace, onSelect: onSelect)
            } else {
                ShellRailItem(title: title, help: help, identifier: identifier, isSelected: isSelected,
                              onSelect: onSelect, barNamespace: barNamespace)
            }
        }.modifier(ShellPageWordObservation(pages: place.pages))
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

    var body: some View {
        let waiting = appModel.waitingOnPerson
        ShellRailItem(title: title, help: help, identifier: identifier, isSelected: isSelected, needsYou: waiting == true,
                      attentionUnavailable: waiting == nil, onSelect: onSelect, barNamespace: barNamespace)
    }
}
