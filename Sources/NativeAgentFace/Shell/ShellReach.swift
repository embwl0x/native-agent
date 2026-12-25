import NativeAgentShared
import SwiftUI
// Blueprint: | `ShellReach.swift` | `ShellReach`, where the pointer is reaching and where each place opens: a rail row or page tab under the pointer names the page it would open, the place host mounts that page out of sight and lets it read ahead while that control holds the pointer (the control that reached lets go on leaving or disappearing), so the click only shows it; a reached page that comes to be shown is no longer reached; and the pages laid ahead of any reach (`laid`) |

@MainActor @Observable
final class ShellReach {
    private(set) var row: ShellRailRow?
    private(set) var near = false
    var laid: [ShellRailRow] = []
    @ObservationIgnored private var holder: String?
    @ObservationIgnored var last: [ShellSurface: ShellRailRow] = [:]

    func toward(_ row: ShellRailRow?, near: Bool, from control: String) {
        if near {
            holder = control
            if self.row != row { self.row = row }
            if !self.near { self.near = true }
        } else if holder == control {
            holder = nil
            if self.near { self.near = false }
        }
    }

    func landed(_ row: ShellRailRow) {
        guard self.row == row else { return }
        holder = nil
        self.row = nil
        if near { near = false }
    }

    func opening(_ surface: ShellSurface, pages: [ShellRailRow]) -> ShellRailRow? {
        surface.opening(pages, last: last[surface])
    }
}

extension EnvironmentValues {
    @Entry var shellReach: ShellReach? = nil
}
