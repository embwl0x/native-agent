import BodyRuntime
import Foundation
import SwiftUI
import NativeAgentShared
// Blueprint: | `AppShellMenuPresentation.swift` | `MenuBarStatusPresentation`: Body reachability words and checked rail selection |


/// Render reachability before status detail on one line so conflicting status cannot obscure an unavailable runtime.
enum MenuBarStatusPresentation {
    static func line(statusText: String, health: RuntimeHealth?) -> String {
        let status = statusText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let health else {
            return status.isEmpty ? "My connection status is unknown" : status
        }
        let reachability = health.reachable.map { $0 ? "I'm online" : "I'm unavailable" } ?? "My connection status is unknown"
        guard !status.isEmpty,
              status.caseInsensitiveCompare(reachability) != .orderedSame else {
            return reachability
        }
        return "\(reachability) — \(status)"
    }
}

extension SidebarItem {
    /// Read layout order from the rail so the rail, Navigate shortcuts and palette pages follow the visible rows.
    static func railRows(_ layout: SurfaceLayoutAvailability) -> [ShellRailRow] {
        let names = layout.contentNames("rail", profile: SimpleViewMode.advanced).filter { name in
            // An unreadable layout cannot override the user's Helpers switch.
            layout.failure == nil || name != "bots"
                || (UserDefaults.standard.object(forKey: "uiBotsShelfPreview") as? Bool) != false
        }
        return railRows(names) { name in QuietPages.all.first { $0.id == name }?.item }
    }

    static func rail(_ layout: SurfaceLayoutAvailability) -> [SidebarItem?] {
        rail(railRows(layout))
    }
}
