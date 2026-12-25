// Blueprint: | `HUDLayout.swift` | `HUDLayout`: the saved HUD layout (each pane's `HUDStanding` by its key, the small chat's own once it has been moved, the panes' depth from back to front, the chat fold, the lock), read and written with only the panes that exist (`trued`), and `HUDPage`, what the page pane can show |

import Foundation
import NativeAgentShared

enum HUDPage: Hashable {
    case place(ShellRailRow)
    case contact(String)
    case helper(String)
}

struct HUDLayout: Codable, Equatable {
    static let key = "NativeAgent.hud.layout"

    var panes: [String: HUDStanding] = [:]
    var chatFolded = true
    var locked = false
    var order: [String]?

    static func load() -> HUDLayout? {
        guard let stored = UserDefaults.standard.object(forKey: key) else { return HUDLayout() }
        guard let data = stored as? Data, let layout = try? JSONDecoder().decode(HUDLayout.self, from: data).trued else { return nil }
        for pane in layout.panes.values {
            guard pane.spot.edgeSet.count == pane.spot.edges.count else { return nil }
            if let orb = pane.orb, orb.edgeSet.count != orb.edges.count { return nil }
        }
        return layout
    }

    private static let own: Set<String> = ["presence", "chat", "chat.small", "page", "work", "palette"]

    var trued: HUDLayout {
        var layout = self
        layout.panes = panes.filter { Self.own.contains($0.key) || $0.key.contains("/") }
        layout.order = order?.filter { Self.own.contains($0) || layout.panes[$0] != nil }
        return layout
    }

    @MainActor func save() {
        do { UserDefaults.standard.set(try JSONEncoder().encode(self), forKey: Self.key) }
        catch { ApplicationLifetime.shared.appModel?.setFailureStatus(error, action: "save the HUD layout") }
    }
}
