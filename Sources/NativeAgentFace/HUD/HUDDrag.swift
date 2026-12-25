// Blueprint: | `HUDDrag.swift` | `HUDDrag`: one move of a pane by the user's hand, from its bar, its orb or a view carried out of its conversation, from the lift (a move past the slop, or a second's hold) to its one end: it keeps only the newest point and draws the ghost and the pane together once a frame on the display under the hand, with one haptic tick as an edge first takes hold; let go, it hands the exact point's magnet to the controller's one decision (`HUDController.move`), cancelled, the pane goes back to where it stood; a press that moved nothing claims nothing. `HUDGripView` marks the part of a pane that can be taken hold of, asked by its panel at the press; and the ghost's own window |

import AppKit
import NativeAgentShared
import SwiftUI

extension View {
    func hudGrip() -> some View {
        background(HUDGripReader())
    }
}

private struct HUDGripReader: NSViewRepresentable {
    func makeNSView(context: Context) -> HUDGripView { HUDGripView() }
    func updateNSView(_ nsView: HUDGripView, context: Context) {}
}

final class HUDGripView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        (window as? HUDPanel)?.grips.add(self)
    }

    func holds(_ point: NSPoint, in panel: HUDPanel) -> Bool {
        window === panel && !isHiddenOrHasHiddenAncestor && bounds.contains(convert(point, from: nil))
    }
}

@MainActor
final class HUDDrag: NSObject {
    enum Step { case pending, cancelled, moving }
    private enum Phase { case holding, armed, done }

    private static weak var lifted: HUDDrag?
    static var moving: Bool { lifted != nil }

    static func buttonsUp() {
        _ = lifted?.release()
        lifted = nil
    }

    private weak var panel: HUDPanel?
    private let press: NSPoint
    private var phase = Phase.holding
    private var timer: Timer?
    private var grab = NSPoint.zero
    private var start = NSRect.zero
    private var point: NSPoint
    private var link: CADisplayLink?
    private var display: NSScreen?
    private var ticked = false

    init(panel: HUDPanel, at point: NSPoint) {
        self.panel = panel
        press = point
        self.point = point
        super.init()
        let timer = Timer(timeInterval: HUDMotion.holdDuration, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.arm() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    init(carrying panel: HUDPanel) {
        self.panel = panel
        press = NSEvent.mouseLocation
        point = press
        super.init()
        arm()
    }

    private func arm() {
        timer?.invalidate()
        timer = nil
        guard phase == .holding, let panel, !HUDMotion.locked, NSEvent.pressedMouseButtons & 1 != 0 else { return }
        phase = .armed
        HUDMotion.stopSettling(panel)
        grab = point
        start = panel.frame
        panel.lift.armed = true
        Self.lifted = self
    }

    func moved(to point: NSPoint) -> Step {
        self.point = point
        switch phase {
        case .done: return .moving
        case .holding:
            guard hypot(point.x - press.x, point.y - press.y) > HUDMotion.slop else { return .pending }
            arm()
            guard phase == .armed else { return .cancelled }
            grab = press
        case .armed: break
        }
        follow()
        return .moving
    }

    private func follow() {
        let under = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? panel?.screen
        if link == nil || under !== display {
            link?.invalidate()
            display = under
            link = under?.displayLink(target: self, selector: #selector(step(_:)))
            link?.add(to: .main, forMode: .common)
        }
        link?.isPaused = false
    }

    private var raw: NSRect { start.offsetBy(dx: point.x - grab.x, dy: point.y - grab.y) }

    @objc private func step(_ link: CADisplayLink) {
        link.isPaused = true
        guard phase == .armed, let panel else { return }
        guard let visible = HUDMotion.visibleFrame(at: point, for: panel) else { return panel.setFrame(raw, display: false) }
        let raw = self.raw, magnet = HUDMotion.magnet(raw, at: point, in: visible)
        var shown = raw
        if magnet.edges.isEmpty, magnet.target.size == raw.size {
            HUDGhost.hide()
        } else {
            if !ticked {
                ticked = true
                NativeAgentTick.edge.play()
            }
            HUDGhost.show(at: magnet.target)
            if !HUDMotion.reduceMotion {
                shown = raw.offsetBy(dx: (magnet.target.minX - raw.minX) * HUDMotion.lean, dy: (magnet.target.maxY - raw.maxY) * HUDMotion.lean)
            }
        }
        panel.setFrame(shown, display: false)
    }

    func release(at point: NSPoint = NSEvent.mouseLocation) -> Bool {
        self.point = point
        guard phase == .armed else {
            let ended = phase == .done
            end()
            return ended
        }
        end()
        guard let panel else { return true }
        let hud = HUDController.shared
        guard hypot(point.x - grab.x, point.y - grab.y) > 0, let visible = HUDMotion.visibleFrame(at: point, for: panel) else {
            hud.settle(panel)
            return true
        }
        panel.handled = true
        let magnet = HUDMotion.magnet(raw, at: point, in: visible)
        hud.drop(panel, at: magnet.target, edges: magnet.edges)
        return true
    }

    func cancel(returning: Bool = false) {
        let lifted = phase == .armed
        end()
        if lifted, returning, let panel { HUDController.shared.settle(panel) }
    }

    private func end() {
        timer?.invalidate()
        timer = nil
        link?.invalidate()
        link = nil
        if phase == .armed {
            HUDGhost.hide()
            panel?.lift.armed = false
            Self.lifted = nil
        }
        phase = .done
    }
}

@MainActor
enum HUDGhost {
    private static var panel: NSPanel?
    static var window: NSWindow? { panel }

    static func show(at frame: NSRect) {
        let ghost = panel ?? make()
        if ghost.frame != frame { ghost.setFrame(frame, display: true) }
        if !ghost.isVisible { ghost.orderFrontRegardless() }
    }

    static func hide() {
        panel?.orderOut(nil)
    }

    private static func make() -> NSPanel {
        let ghost = NSPanel(contentRect: .zero,
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered,
                            defer: false)
        ghost.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue - 1)
        ghost.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        ghost.ignoresMouseEvents = true
        ghost.hidesOnDeactivate = false
        ghost.isReleasedWhenClosed = false
        ghost.backgroundColor = .clear
        ghost.isOpaque = false
        ghost.hasShadow = false
        ghost.animationBehavior = .none
        ghost.sharingType = .readOnly
        let host = NSHostingView(rootView: HUDGhostView())
        host.sizingOptions = []
        ghost.contentView = host
        panel = ghost
        return ghost
    }
}

private struct HUDGhostView: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ShellRadius.pane, style: .continuous)
        shape.fill(Color.white.opacity(HUDMotion.ghostFill))
            .overlay(shape.strokeBorder(Color.white.opacity(HUDMotion.ghostLine), style: HUDMotion.ghostStroke).hudInk())
            .padding(HUDPanel.margin)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
    }
}
