// Blueprint: | `HUDPanel+Resize.swift` | A pane's size under a hand or the keyboard: an edge pressed claims nothing until it moves, then stages only the strip that edge can reach on its display and draws the newest size once a frame; let go, the frame goes to the controller's one decision, Escape puts back the frame it began with; and arranging by key (`arranging`): the arrow keys move the pane, with Shift they size it, Return keeps it, Escape puts it back; the edge resize yields where a showing knob is under the pointer |

import AppKit
import NativeAgentShared

@MainActor protocol HUDSized: NSView {
    func hudSized()
}

struct HUDResizeSides: OptionSet, Sendable {
    let rawValue: Int
    static let left = HUDResizeSides(rawValue: 1), right = HUDResizeSides(rawValue: 2)
    static let top = HUDResizeSides(rawValue: 4), bottom = HUDResizeSides(rawValue: 8)

    var cursor: NSCursor {
        let position: NSCursor.FrameResizePosition = switch self {
        case [.top, .left]: .topLeft
        case [.top, .right]: .topRight
        case [.bottom, .left]: .bottomLeft
        case [.bottom, .right]: .bottomRight
        case .top: .top
        case .bottom: .bottom
        case .left: .left
        default: .right
        }
        return NSCursor.frameResize(position: position, directions: .all)
    }

    func resized(_ start: NSRect, dx: CGFloat, dy: CGFloat, in visible: NSRect, least: NSSize) -> NSRect {
        let minWidth = least.width + 2 * HUDPanel.margin
        let minHeight = least.height + 2 * HUDPanel.margin
        var frame = start
        if contains(.right) {
            frame.size.width = min(max(minWidth, start.width + dx), max(minWidth, visible.maxX - start.minX))
        } else if contains(.left) {
            frame.size.width = min(max(minWidth, start.width - dx), max(minWidth, start.maxX - visible.minX))
            frame.origin.x = start.maxX - frame.width
        }
        if contains(.top) {
            frame.size.height = min(max(minHeight, start.height + dy), max(minHeight, visible.maxY - start.minY))
        } else if contains(.bottom) {
            frame.size.height = min(max(minHeight, start.height - dy), max(minHeight, start.maxY - visible.minY))
            frame.origin.y = start.maxY - frame.height
        }
        return frame
    }

    func reach(_ start: NSRect, in visible: NSRect) -> NSRect {
        let far = visible.width + visible.height
        return resized(start, dx: contains(.left) ? -far : far, dy: contains(.bottom) ? -far : far, in: visible, least: .zero).union(start)
    }
}

extension HUDPanel {
    struct Resize {
        let sides: HUDResizeSides
        let point: NSPoint
        let frame: NSRect
        let visible: NSRect
        var now: NSRect
        var link: CADisplayLink?
    }

    private static let edgeGrab: CGFloat = 9, cornerGrab: CGFloat = 22
    private static let keyStep: CGFloat = 16

    func sides(at point: NSPoint) -> HUDResizeSides {
        guard Self.resizable(pane), !lift.away else { return [] }
        let glass = paneRect.insetBy(dx: Self.margin, dy: Self.margin)
        guard glass.insetBy(dx: -3, dy: -3).contains(point) else { return [] }
        let left = point.x - glass.minX, right = glass.maxX - point.x
        let bottom = point.y - glass.minY, top = glass.maxY - point.y
        var sides: HUDResizeSides = []
        let horizontal: HUDResizeSides = left < right ? .left : .right, vertical: HUDResizeSides = bottom < top ? .bottom : .top
        let nearX = min(left, right), nearY = min(bottom, top)
        if nearX < Self.edgeGrab { sides.insert(horizontal) }
        if nearY < Self.edgeGrab { sides.insert(vertical) }
        if nearX < Self.edgeGrab, nearY < Self.cornerGrab { sides.insert(vertical) }
        if nearY < Self.edgeGrab, nearX < Self.cornerGrab { sides.insert(horizontal) }
        if !sides.isEmpty, HUDScroller.grabbed(at: point, in: self) { return [] }
        return sides
    }

    func beginResize(_ sides: HUDResizeSides, at point: NSPoint) {
        HUDMotion.stopSettling(self)
        resize = Resize(sides: sides, point: point, frame: frame, visible: HUDMotion.visibleFrame(at: point, for: self) ?? frame, now: frame)
        sides.cursor.set()
    }

    func resized(to point: NSPoint) {
        guard var going = resize else { return }
        going.now = going.sides.resized(going.frame, dx: point.x - going.point.x, dy: point.y - going.point.y, in: going.visible,
                                        least: Self.minSize(pane))
        if going.link == nil {
            guard going.now != going.frame else { return }
            stage(on: going.sides.reach(going.frame, in: going.visible))
            going.link = displayLink(target: self, selector: #selector(stepResize(_:)))
            going.link?.add(to: .main, forMode: .common)
        }
        going.link?.isPaused = false
        resize = going
    }

    @objc private func stepResize(_ link: CADisplayLink) {
        link.isPaused = true
        guard let now = resize?.now else { return }
        FaceLinkLog.moves(.size)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stagePane(now)
        contentView?.layoutSubtreeIfNeeded()
        CATransaction.commit()
    }

    private func endResize(at last: NSRect) -> Resize? {
        guard let done = resize else { return nil }
        done.link?.invalidate()
        if done.link != nil {
            FaceLinkLog.moves(.size)
            stagePane(last)
            unstage()
        }
        resize = nil
        return done
    }

    func finishResize() {
        guard let now = resize?.now, let done = endResize(at: now) else { return }
        guard now != done.frame else { return HUDController.shared.settle(self) }
        handled = true
        HUDController.shared.move(self, to: now, by: .user, sized: true)
        HUDTouch.shared.sense()
    }

    func dropResize() {
        if let now = resize?.now { _ = endResize(at: now) }
    }

    func cancelResize() -> Bool {
        guard let start = resize?.frame, endResize(at: start) != nil else { return false }
        HUDController.shared.settle(self)
        return true
    }

    func beginArranging() {
        guard !HUDMotion.locked, arranging == nil else { return }
        HUDMotion.stopSettling(self)
        arranging = paneFrame
        lift.armed = true
        NSApp.activate()
        makeKey()
    }

    func arrange(_ event: NSEvent) -> Bool {
        guard arranging != nil else { return false }
        let sizes = event.modifierFlags.contains(.shift) && Self.resizable(pane) && !lift.away
        let step: (dx: CGFloat, dy: CGFloat)
        switch event.keyCode {
        case 123: step = (-Self.keyStep, 0)
        case 124: step = (Self.keyStep, 0)
        case 125: step = (0, -Self.keyStep)
        case 126: step = (0, Self.keyStep)
        case 36, 76: return endArranging(keeping: true)
        default: return true
        }
        let from = frame
        guard let visible = HUDController.screen(containing: from)?.visibleFrame else { return true }
        let to = sizes ? HUDResizeSides([.right, .bottom]).resized(from, dx: step.dx, dy: step.dy, in: visible, least: Self.minSize(pane))
            : WindowFrame.fit(from.offsetBy(dx: step.dx, dy: step.dy), in: visible)
        setFrame(to, display: true)
        return true
    }

    @discardableResult
    func endArranging(keeping: Bool) -> Bool {
        guard let start = arranging else { return false }
        arranging = nil
        lift.armed = false
        guard keeping, frame != start else {
            HUDController.shared.settle(self)
            return true
        }
        handled = true
        HUDController.shared.move(self, to: frame, by: .user, sized: frame.size != start.size)
        return true
    }
}
