// Blueprint: | `HUDController+Clear.swift` | Where a new pane given no place opens: the spot nearest the one it would take, inside the visible frame, its glass one margin clear of every rectangle it avoids (the other panes' glass, the chat's composer with it, the pointer's resting spot, the frontmost app's windows), or none when the screen holds no such spot; the frontmost app's windows, read from the window list, are another live app's with usable bounds: the frontmost app's, or when this app is in front the app's whose window stands frontmost behind it, so a pane opened while the user types in the HUD clears the window the user works in; never this app's own, and none when no such window shows |

import AppKit

extension HUDController {
    private static let pointerReach: CGFloat = 16

    static var pointerSpot: NSRect {
        let point = NSEvent.mouseLocation
        return NSRect(x: point.x - pointerReach, y: point.y - pointerReach, width: 2 * pointerReach, height: 2 * pointerReach)
    }

    static func free(_ start: NSRect, in visible: NSRect, avoiding taken: [NSRect]) -> NSRect? {
        let size = start.size, margin = HUDPanel.margin
        let xs = [start.minX, visible.minX, visible.maxX - size.width] + taken.flatMap { [$0.maxX, $0.minX - size.width] }
        let ys = [start.minY, visible.minY, visible.maxY - size.height] + taken.flatMap { [$0.maxY, $0.minY - size.height] }
        return xs.flatMap { x in ys.map { NSRect(x: x, y: $0, width: size.width, height: size.height) } }
            .filter { frame in
                let glass = frame.insetBy(dx: margin, dy: margin)
                return visible.contains(frame) && !taken.contains { $0.intersects(glass) }
            }
            .min { hypot($0.minX - start.minX, $0.maxY - start.maxY) < hypot($1.minX - start.minX, $1.maxY - start.maxY) }
    }

    static func frontWindows() -> (app: String, frames: [NSRect])? {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        let own = ProcessInfo.processInfo.processIdentifier
        let usable = windows.compactMap { window -> (owner: pid_t, frame: NSRect)? in
            guard window[kCGWindowLayer as String] as? Int == 0,
                  let pid = window[kCGWindowOwnerPID as String] as? Int, pid_t(pid) != own,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds), !rect.isEmpty else { return nil }
            return (pid_t(pid), NSRect(x: rect.minX, y: primaryTop - rect.maxY, width: rect.width, height: rect.height))
        }
        let live: (pid_t) -> NSRunningApplication? = { pid in
            NSRunningApplication(processIdentifier: pid).flatMap { $0.isTerminated ? nil : $0 }
        }
        let frontmost = NSWorkspace.shared.frontmostApplication.flatMap { app in
            usable.contains { $0.owner == app.processIdentifier } ? live(app.processIdentifier) : nil
        }
        guard let app = frontmost ?? usable.lazy.compactMap({ live($0.owner) }).first else { return nil }
        return (app.localizedName ?? app.bundleIdentifier ?? "The frontmost app",
                usable.filter { $0.owner == app.processIdentifier }.map(\.frame))
    }
}
