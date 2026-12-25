import AppKit
import ApplicationServices
import CoreGraphics
import NativeAgentCore
// Blueprint: | `MacSeat+Show.swift` | `MacSeat.uncover`: a covered page's window, or a drop's window at its point, slides until about 2 points of it show, and is raised behind the front window only when no slide does it; only an act takes that step, a look asks `inView`, whether any of a window shows, and moves nothing |

extension MacSeat {
    private static let sliver: CGFloat = 2

    static func uncover(_ window: MacAXNativeElementIdentity, at point: CGPoint? = nil) -> (shown: Bool, moved: Moved?) {
        guard let number = number(window), let (frame, free) = open(around: number) else { return (false, nil) }
        if shows(frame, at: point, in: free) { return (true, nil) }
        let slides = free.compactMap { slide(frame, at: point, into: $0) }
        var left: Moved?
        if let slide = slides.min(by: { hypot($0.dx, $0.dy) < hypot($1.dx, $1.dy) }), let from = position(of: window) {
            _ = place(window, at: CGPoint(x: from.x + slide.dx, y: from.y + slide.dy))
            let landed = position(of: window)
            let moved = Moved(window: window, from: from, landed: landed == from ? nil : landed)
            if let landed {
                let (dx, dy) = (landed.x - from.x, landed.y - from.y)
                if shows(frame.offsetBy(dx: dx, dy: dy), at: point.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }, in: free) { return (true, moved) }
            }
            if place(window, at: from) != .success { left = moved }
        }
        PersonOnlyWindows.noteAgentMotor()
        _ = MacAXExecutionLane.sync { AXUIElementPerformAction(window.element, kAXRaiseAction as CFString) }
        return (open(around: number).map { shows($0.frame, at: point, in: $0.free) } == true, left)
    }

    func showPage() -> String? {
        guard let element, Self.drawsPage(element, pid: pid) else { return nil }
        let (shown, moved) = Self.uncover(element)
        if let moved { note(moved: moved) }
        return shown ? nil : "The page's window had nowhere to show, so the page was not drawn during the act."
    }

    static func inView(_ number: Int) -> Bool? {
        open(around: number).map { shows($0.frame, at: nil, in: $0.free) }
    }

    private static func drawsPage(_ window: MacAXNativeElementIdentity, pid: pid_t) -> Bool {
        let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        if bundle == "com.apple.Safari" || bundle == "com.apple.SafariTechnologyPreview" { return true }
        if (try? MacChromiumAccessibility.looksChromium(bundleId: bundle, pid: pid)) == true { return true }
        guard let number = number(window), let frame = SystemMacVisualObstructionProbe.windows(including: CGWindowID(number)).first?.frame.rect
        else { return false }
        return isPage(pid: pid, at: CGPoint(x: frame.midX, y: frame.midY))
    }

    private static func open(around number: Int) -> (frame: CGRect, free: [CGRect])? {
        let windows = SystemMacVisualObstructionProbe.windows(own: true)
        guard let index = windows.firstIndex(where: { $0.number == number }) else { return nil }
        let height = NSScreen.screens.first?.frame.height ?? 0
        let screens = NSScreen.screens.map { screen in
            CGRect(x: screen.visibleFrame.minX, y: height - screen.visibleFrame.maxY, width: screen.visibleFrame.width, height: screen.visibleFrame.height)
        }
        let dock = Int(CGWindowLevelForKey(.dockWindow))
        let covers = windows[..<index].filter { $0.alpha > 0.05 && (0..<dock).contains($0.layer) }.map(\.frame.rect)
        let free = covers.reduce(screens) { left, cover in left.flatMap { subtract(cover, from: $0) } }
        return (windows[index].frame.rect, free.filter { $0.width >= 2 * sliver && $0.height >= 2 * sliver })
    }

    private static func shows(_ frame: CGRect, at point: CGPoint?, in free: [CGRect]) -> Bool {
        free.contains { open in
            if let point { return open.contains(point) }
            let part = open.intersection(frame)
            return !part.isNull && part.width >= sliver && part.height >= sliver
        }
    }

    private static func slide(_ frame: CGRect, at point: CGPoint?, into open: CGRect) -> CGVector? {
        func shift(_ low: CGFloat, _ high: CGFloat, _ from: CGFloat, _ to: CGFloat) -> CGFloat {
            high < from ? from - high : low > to ? to - low : 0
        }
        let box = point.map { CGRect(origin: $0, size: .zero) } ?? frame
        let slide = CGVector(dx: shift(box.minX, box.maxX, open.minX + sliver, open.maxX - sliver).rounded(.awayFromZero),
                             dy: shift(box.minY, box.maxY, open.minY + sliver, open.maxY - sliver).rounded(.awayFromZero))
        return slide == .zero ? nil : slide
    }

    private static func subtract(_ cover: CGRect, from open: CGRect) -> [CGRect] {
        let cut = open.intersection(cover)
        guard !cut.isNull, cut.width > 0, cut.height > 0 else { return [open] }
        return [
            CGRect(x: open.minX, y: open.minY, width: open.width, height: cut.minY - open.minY),
            CGRect(x: open.minX, y: cut.maxY, width: open.width, height: open.maxY - cut.maxY),
            CGRect(x: open.minX, y: cut.minY, width: cut.minX - open.minX, height: cut.height),
            CGRect(x: cut.maxX, y: cut.minY, width: open.maxX - cut.maxX, height: cut.height),
        ].filter { $0.width > 0 && $0.height > 0 }
    }
}
