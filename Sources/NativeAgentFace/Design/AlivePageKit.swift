import NativeAgentShared

// Blueprint: | `AlivePageKit.swift` | Shared page styles (the window's `.mac`, the HUD page's `.hud`, whose section headings step in to their content's edge, the agent's HUD pane window's `.hudPane`, its face's rows on the pane's own edge and its sections one sheet, as far apart across and down as the pane's own inset, and `.hudLevers`, its strip's levers in the bar's quiet worded control with no hover band, each handing faces the house figure and caption type (the window's its page title and line too), the shell's calm, trouble and needsYou inks on the window and the glass inks on the HUD, the motion glide and the HUD status well), native header and accessibility-aware card surface; `macFaceStyle()` also hands a face the shell's three word inks |

import AppKit
import SwiftUI

enum AliveMetrics {
    static let rowInsetH = NativeAgentSpacing.pageInset
    static let sectionSpacing = NativeAgentSpacing.section
    static let rowHeight: CGFloat = 32
}

enum AlivePalette {
    static let highlight = adaptive(dark: NSColor.white.withAlphaComponent(0.12),
                                    light: NSColor.white.withAlphaComponent(0.7))

    private static func adaptive(dark: NSColor, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
    }
}


struct AlivePageHeader: View {
    let title: String
    var line: String? = nil
    var lineID: String? = nil
    var wrapsLine = false
    @Environment(\.hudInk) private var hud

    var body: some View {
        let shown = line.flatMap { $0.isEmpty ? nil : $0 }
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            if !hud {
                Text(title)
                    .font(ShellType.pageTitle)
                    .foregroundStyle(ShellInk.text)
                    .accessibilityAddTraits(.isHeader)
            }
            Text(shown ?? " ")
                .font(ShellType.pageSentence)
                .foregroundStyle(ShellInk.quiet)
                .lineLimit(wrapsLine ? nil : 1)
                .fixedSize(horizontal: false, vertical: wrapsLine)
                .truncationMode(.tail)
                .opacity(shown == nil ? 0 : 1)
                .accessibilityHidden(shown == nil)
                .accessibilityIdentifier(lineID ?? "alive.page.line")
        }
    }
}


extension View {
    func macContentCard() -> some View {
        shellPlate()
    }
}

extension FaceStyle {
    static let mac: FaceStyle = {
        var style = FaceStyle(
            insets: EdgeInsets(top: NativeAgentSpacing.sm, leading: AliveMetrics.rowInsetH, bottom: NativeAgentSpacing.sm, trailing: AliveMetrics.rowInsetH),
            minimumHeight: AliveMetrics.rowHeight, title: ShellType.rowTitle, detail: ShellType.rowDetail, value: ShellType.rowValue,
            elevation: AlivePalette.highlight, actionSurface: TodayPalette.cardFill, answer: NativeAgentBrand.accentDeep,
            figure: ShellType.display, caption: ShellType.caption, inks: FaceStyle.shellInks, glide: NativeAgentMotion.springDuration,
            well: { AnyView($0.hudStatusWell()) },
            card: { AnyView($0.macContentCard()) })
        style.pageTitle = ShellType.pageTitle
        style.pageLine = ShellType.pageSentence
        return style
    }()

    static let hud = FaceStyle(
        insets: mac.insets, minimumHeight: mac.minimumHeight, title: mac.title, detail: mac.detail, value: mac.value,
        elevation: NativeAgentShell.softFill, actionSurface: TodayPalette.cardFill, answer: NativeAgentBrand.accentDeep,
        groupSurface: .clear, foldGap: 0, headingInset: mac.insets.leading,
        figure: mac.figure, caption: mac.caption, inks: .glass, glide: mac.glide,
        well: { AnyView($0.hudStatusWell()) },
        card: { AnyView($0.clipShape(RoundedRectangle(cornerRadius: ShellRadius.card, style: .continuous))) })

    static let hudPane: FaceStyle = {
        var style = hud
        style.insets = EdgeInsets(top: hud.insets.top, leading: 0, bottom: hud.insets.bottom, trailing: 0)
        style.headingInset = 0
        style.gap = NativeAgentSpacing.pageInset
        return style
    }()

    static let hudLevers: FaceStyle = {
        var style = hudPane
        style.elevation = .clear
        style.lever = { AnyView(ShellPlainButtonStyle().makeBody(configuration: $0).font(ShellType.label)) }
        return style
    }()

    static let shellInks = FaceStyle.Inks(calm: NativeAgentShell.calm, trouble: NativeAgentShell.trouble, needsYou: NativeAgentShell.needsYou)
}

extension View {
    func macFaceStyle() -> some View {
        environment(\.faceStyle, .mac)
            .foregroundStyle(ShellInk.text, ShellInk.quiet, ShellInk.faint)
    }
}
