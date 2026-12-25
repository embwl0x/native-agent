import AppKit
import NativeAgentShared
import SwiftUI
// Blueprint: | `HUDPaneCommand.swift` | `HUDPaneAct`: everything the hand does to a pane, by name, for the pane's own menu and VoiceOver actions (`HUDPaneActs`, on its bar and its orb) and for the command palette, where a query naming one lists it for each pane that can take it, by the pane's own title; each act goes through the one decision a drag and a resize do (`HUDController.move`), a locked layout leaving only folding and the chat's own two sizes, each the way back from the other (`whole`, `small`) |

enum HUDPaneAct: String, CaseIterable {
    case fold, unfold, whole, small, arrange, left, right, top, bottom, topLeft = "top_left", topRight = "top_right", bottomLeft = "bottom_left",
         bottomRight = "bottom_right", larger, smaller, display

    var words: String {
        switch self {
        case .fold: "Fold"
        case .unfold: "Unfold"
        case .whole: "Open the whole chat"
        case .small: "Back to the small chat"
        case .arrange: "Move or size with the arrow keys"
        case .larger: "Make larger"
        case .smaller: "Make smaller"
        case .display: "Move to the next display"
        default: "Snap to the " + rawValue.replacingOccurrences(of: "_", with: " ")
        }
    }
}

extension HUDController {
    private static let actPrefix = "hud.pane|"
    private static let sizeStep: CGFloat = 1.2

    func acts(_ pane: HUDPane, away: Bool) -> [HUDPaneAct] {
        guard pane != .palette else { return [] }
        let sizes = HUDPanel.resizable(pane) && !away
        return HUDPaneAct.allCases.filter { act in
            switch act {
            case .fold: !away && foldable(pane)
            case .unfold: away
            case .whole: pane == .chat && (away ? chatRest : chat) == .small
            case .small: pane == .chat && (away ? chatRest : chat) == .full
            case .larger, .smaller: sizes && !HUDMotion.locked
            case .display: NSScreen.screens.count > 1 && !HUDMotion.locked
            default: !HUDMotion.locked
            }
        }
    }

    func act(_ act: HUDPaneAct, on pane: HUDPane) {
        guard let panel = visiblePanels.first(where: { $0.pane == pane }), acts(pane, away: folded(panel)).contains(act) else { return }
        let now = resting(panel), screen = Self.screen(containing: now)
        guard let visible = screen?.visibleFrame else { return }
        switch act {
        case .fold: return fold(pane)
        case .unfold: return unfold(pane)
        case .whole: return setChat(.full, focus: true)
        case .small: return keepSmall()
        case .arrange: return panel.beginArranging()
        case .larger, .smaller:
            let by = act == .larger ? Self.sizeStep : 1 / Self.sizeStep, least = HUDPanel.minSize(pane), margin = 2 * HUDPanel.margin
            let size = NSSize(width: max(least.width + margin, now.width * by), height: max(least.height + margin, now.height * by))
            move(panel, to: HUDSpot(now, on: screen).placed(size), by: .user, sized: true)
        case .display:
            let screens = NSScreen.screens
            guard let at = screens.firstIndex(where: { $0 === screen }) else { return }
            let next = screens[(at + 1) % screens.count]
            move(panel, to: HUDSpot(now, on: screen).placed(on: next), by: .user)
        default:
            move(panel, to: Self.snapped(now, to: act.rawValue, in: visible), by: .user)
        }
        panel.handled = true
    }

    func commands(for query: String) -> [PartFace.Row] {
        guard isOn else { return [] }
        let asked = query.lowercased().split(separator: " ")
        guard asked.contains(where: { $0.count > 1 }) else { return [] }
        let begins = { (words: [Substring], word: Substring) in words.contains { $0.hasPrefix(word) } }
        return visiblePanels.sorted { rank($0) > rank($1) }.flatMap { panel in
            let title = title(of: panel.pane), named = title.lowercased().split(separator: " ")
            return acts(panel.pane, away: folded(panel)).filter { act in
                let words = act.words.lowercased().split(separator: " ")
                return asked.contains { $0.count > 1 && begins(words, $0) } && asked.allSatisfy { begins(words, $0) || begins(named, $0) }
            }.map { PartFace.Row(id: Self.actPrefix + $0.rawValue + "|" + panel.pane.key, title: $0.words, detail: title) }
        }
    }

    func commitCommand(_ row: String) {
        guard row.hasPrefix(Self.actPrefix) else { return }
        let parts = row.dropFirst(Self.actPrefix.count).split(separator: "|", maxSplits: 1)
        guard parts.count == 2, let act = HUDPaneAct(rawValue: String(parts[0])),
              let panel = visiblePanels.first(where: { $0.pane.key == parts[1] }) else { return }
        closePalette()
        self.act(act, on: panel.pane)
    }
}

struct HUDPaneActs: ViewModifier {
    let pane: HUDPane?
    var away = false

    func body(content: Content) -> some View {
        content
            .contextMenu { menu }
            .accessibilityActions { menu }
    }

    @ViewBuilder private var menu: some View {
        if let pane {
            ForEach(HUDController.shared.acts(pane, away: away), id: \.self) { act in
                Button(act.words) { HUDController.shared.act(act, on: pane) }
            }
        }
    }
}
