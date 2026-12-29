import NativeAgentShared
import SwiftUI
// Blueprint: | `HUDPaneBar.swift` | `HUDPaneBar`, the one bar over a HUD pane, 44 points tall: what the pane shows leads it (a place's tabs, `ShellSurfaceTabs`; a contact's or helper's name line; else the pane's title, a header in the glass's secondary ink) on the pane's one 20-point inset, with the grip, a double-click that folds, and the pane's acts as its menu and VoiceOver actions; `HUDBarControls`, the words at a bar's end (Fold and Close, the chat's Small and Fold), seen and pressed while the pointer has the pane (`HUDGlassFeel.owns`), the pane has the keyboard or VoiceOver is on, and otherwise faded where they stand and taking no width, so only what leads the bar gives way and the bar's height never changes; and the bar of a destination in place (`PageSheetStage.hud()`), worded Done, always there, its title wrapping whole |

struct HUDPaneBar: View {
    static let inset = NativeAgentSpacing.pageInset
    let title: String
    var word = "Close"
    let closeLabel: String
    var own: OwnControlName? = nil
    var wraps = false
    var folds = true
    var lead: AnyView? = nil
    let close: @MainActor () -> Void
    @Environment(\.hudPane) private var pane

    var body: some View {
        let folding = folds ? pane.flatMap { HUDController.shared.foldable($0) ? $0 : nil } : nil
        HStack(spacing: 0) {
            Group {
                if let lead {
                    lead
                } else {
                    Text(title)
                        .font(ShellType.labelSemibold)
                        .foregroundStyle(ShellInk.quiet)
                        .lineLimit(wraps ? nil : 1)
                        .accessibilityAddTraits(.isHeader)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HUDBarControls(always: !folds) {
                if let folding {
                    Button("Fold") { HUDController.shared.fold(folding) }
                        .buttonStyle(.shellPlain)
                        .font(ShellType.label)
                        .accessibilityLabel("Fold " + title)
                }
                Button(word) { close() }
                    .buttonStyle(.shellPlain)
                    .font(ShellType.label)
                    .accessibilityLabel(closeLabel)
                    .ownControl(own)
            }
        }
        .padding(EdgeInsets(top: NativeAgentSpacing.md, leading: Self.inset, bottom: NativeAgentSpacing.sm,
                            trailing: Self.inset - ShellPlainButtonStyle.wordPad))
        .contentShape(Rectangle())
        .hudGrip()
        .onTapGesture(count: 2) { if let folding { HUDController.shared.fold(folding) } }
        .modifier(HUDPaneActs(pane: folds ? pane : nil))
    }
}

struct HUDBarControls<Words: View>: View {
    let always: Bool
    let words: Words
    @Environment(\.faceDrawing) private var drawing
    @Environment(\.hudFeel) private var feel
    @Environment(\.controlActiveState) private var active
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    init(always: Bool = false, @ViewBuilder words: () -> Words) {
        self.always = always
        self.words = words()
    }

    var body: some View {
        let shown = always || voiceOver || drawing.shown && (feel?.owns == true || active == .key)
        HStack(spacing: NativeAgentSpacing.sm) { words }
            .padding(.leading, NativeAgentSpacing.sm)
            .fixedSize()
            .animation(NativeAgentMotion.quick) { $0.opacity(shown ? 1 : 0.02) }
            .allowsHitTesting(shown)
            .frame(width: shown ? nil : 0, alignment: .trailing)
    }
}

extension PageSheetStage {
    static func hud() -> PageSheetStage {
        PageSheetStage { title, done in
            AnyView(HUDPaneBar(title: title ?? "", word: "Done", closeLabel: "Done", wraps: true, folds: false, close: done))
        }
    }
}
