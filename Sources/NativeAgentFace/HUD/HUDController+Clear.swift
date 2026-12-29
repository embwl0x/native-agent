// Blueprint: | `HUDController+Clear.swift` | HUDDesk reads the front app’s windows for placement. A pane opens in the nearest free spot clear of the pointer, other panes and those windows. Folded panes can share the transparent margin. |

import AppKit

struct HUDDesk {
    let front: (app: String, frames: [NSRect])?

    @MainActor static func read() -> HUDDesk? {
        guard let listed = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        let own = ProcessInfo.processInfo.processIdentifier, top = HUDController.primaryTop
        var windows: [(owner: pid_t, frame: NSRect)] = []
        for window in listed {
            guard let layer = window[kCGWindowLayer as String] as? Int, layer == 0,
                  let pid = window[kCGWindowOwnerPID as String] as? Int, pid_t(pid) != own,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds), !rect.isEmpty else { continue }
            let frame = NSRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
            windows.append((pid_t(pid), frame))
        }
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier
        var checked = Set<pid_t>()
        func desk(_ owner: pid_t) -> HUDDesk? {
            guard checked.insert(owner).inserted, let app = NSRunningApplication(processIdentifier: owner), !app.isTerminated else { return nil }
            let frames = windows.compactMap { $0.owner == owner ? $0.frame : nil }
            return HUDDesk(front: (app.localizedName ?? app.bundleIdentifier ?? "The frontmost app", frames))
        }
        if let window = windows.first(where: { $0.owner == frontmost }), let front = desk(window.owner) { return front }
        for window in windows { if let front = desk(window.owner) { return front } }
        return HUDDesk(front: nil)
    }
}

extension HUDController {
    private static let pointerReach: CGFloat = 16

    fileprivate static var pointerSpot: NSRect {
        let point = NSEvent.mouseLocation
        return NSRect(x: point.x - pointerReach, y: point.y - pointerReach, width: 2 * pointerReach, height: 2 * pointerReach)
    }

    static func free(_ start: NSRect, in visible: NSRect, avoiding all: [NSRect], vertical: Bool = false, orbs: Bool = false) -> NSRect? {
        let size = start.size, taken = all.filter { $0.intersects(visible) }
        let near = { (spots: [CGFloat], at: CGFloat) in Set(spots).sorted { (abs($0 - at), $0) < (abs($1 - at), $1) } }
        let margin = vertical || orbs ? HUDPanel.margin : 0
        let sides: [CGFloat] = vertical ? [] : taken.flatMap { [$0.maxX - margin, $0.minX + margin - size.width] }
        let xs = vertical ? [start.minX] : near([start.minX, visible.minX, visible.maxX - size.width] + sides, start.minX)
        let edges = taken.flatMap { [$0.maxY - margin, $0.minY + margin - size.height] }
        let ys = near([start.minY, visible.minY, visible.maxY - size.height] + edges, start.minY)
        var best: (frame: NSRect, far: CGFloat)?
        for x in xs {
            if let best, abs(x - start.minX) >= best.far { break }
            for y in ys {
                let frame = NSRect(x: x, y: y, width: size.width, height: size.height), far = hypot(x - start.minX, y - start.minY)
                if let best, far >= best.far { break }
                let glass = frame.insetBy(dx: HUDPanel.margin, dy: HUDPanel.margin)
                guard visible.contains(frame), !taken.contains(where: { $0.intersects(glass) }) else { continue }
                best = (frame, far)
                break
            }
        }
        return best?.frame
    }

    func clear(_ start: NSRect, of panel: HUDPanel, desk: HUDDesk?) -> NSRect {
        let visible = Self.screen(containing: start)?.visibleFrame ?? start
        let spots = visiblePanels.filter { $0 !== panel }.map { resting($0) }
        let taken = spots.map { $0.insetBy(dx: HUDPanel.margin, dy: HUDPanel.margin) } + [Self.pointerSpot]
        if let free = Self.free(start, in: visible, avoiding: taken + (desk?.front?.frames ?? [])) ?? Self.free(start, in: visible, avoiding: taken) {
            return free
        }
        let corners = spots.map { NSPoint(x: $0.minX, y: $0.maxY) }
        var frame = start
        for _ in corners.indices where corners.contains(where: { abs($0.x - frame.minX) < 8 && abs($0.y - frame.maxY) < 8 }) {
            frame = WindowFrame.fit(frame.offsetBy(dx: 32, dy: -32), in: visible)
        }
        return frame
    }
}
