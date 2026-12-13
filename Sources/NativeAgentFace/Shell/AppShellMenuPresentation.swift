import Foundation
import SwiftUI
import NativeAgentShared
// Blueprint: | `AppShellMenuPresentation.swift` | Renderer rail shortcuts and profile selection |

enum NavigateMenuPresentation {
    struct Entry: Equatable, Identifiable {
        let item: SidebarItem
        let shortcut: Character?

        var id: String { item.rawValue }
        var title: String { item.shellRailTitle }
    }

    static func entries(_ layout: SurfaceLayoutAvailability) -> [Entry] {
        SidebarItem.rail(layout).compactMap { $0 }.enumerated().map { index, item in
            Entry(item: item, shortcut: index < 9 ? Character("\(index + 1)") : nil)
        }
    }
}

extension SidebarItem {
    static func railRows(_ layout: SurfaceLayoutAvailability, profile: String) -> [ShellRailRow] {
        railRows(layout.contentNames("rail", profile: profile)) { name in
            QuietPages.all.first { $0.id == name }?.item
        }
    }

    static func rail(_ layout: SurfaceLayoutAvailability) -> [SidebarItem?] {
        rail(railRows(layout, profile: SimpleViewMode.advanced))
    }
}
