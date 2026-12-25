import AppKit
import NativeAgentShared
import QuartzCore
import SwiftUI
// Blueprint: | `MadeFlight.swift` | `MadeFlight`: a small picture pressed outside a made piece's room (the chat's, whichever window or HUD pane it is in) flying to the place the piece takes in that room, over every window and by the wall's own spring, its goal read again each frame so a pane still arriving is met where it is; one waits for the room that opens its piece, and none flies under Reduce Motion or to a piece already standing; `MadePerch`: where a view stands on the screen |

@MainActor
final class MadePerch {
    fileprivate weak var view: NSView?

    func onScreen(_ rect: CGRect? = nil) -> NSRect? {
        guard let view, let window = view.window else { return nil }
        return window.convertToScreen(view.convert(rect ?? view.bounds, to: nil))
    }
}

struct MadePerchView: NSViewRepresentable {
    let perch: MadePerch

    func makeNSView(context: Context) -> NSView { MadePerchPlace() }
    func updateNSView(_ view: NSView, context: Context) { perch.view = view }
}

private final class MadePerchPlace: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
final class MadeFlight {
    static var waiting: MadeFlight?

    let reference: String
    let image: NSImage
    private(set) var isUp = false
    private let from: NSRect
    private var goal = NSRect.zero
    private let picture = CALayer()
    private var panel: NSPanel?
    private var animator: HUDPresenceAnimator?

    init?(_ reference: String, _ image: NSImage?, from: NSRect?) {
        guard let image, let from, !from.isEmpty, !NativeAgentMotion.reducesMotion else { return nil }
        self.reference = reference
        self.image = image
        self.from = from
    }

    static func comes(to reference: String?) -> Bool { reference != nil && waiting?.reference == reference }

    static func taken(to reference: String) -> MadeFlight? {
        guard comes(to: reference) else { return nil }
        defer { waiting = nil }
        return waiting
    }

    func fly(to place: @escaping @MainActor () -> NSRect?, landed: @escaping @MainActor () -> Void) {
        guard !isUp, let first = place() else { return }
        (isUp, goal) = (true, first)
        let panel = Self.panel(over: from.union(first))
        picture.contents = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        picture.contentsGravity = .resizeAspectFill
        picture.masksToBounds = true
        picture.cornerCurve = .continuous
        panel.contentView?.layer?.addSublayer(picture)
        self.panel = panel
        stand(at: 0)
        panel.orderFrontRegardless()
        let animator = HUDPresenceAnimator(on: panel, moving: .glide, from: 0, to: 1,
            spring: Spring(response: NativeAgentMotion.springDuration, dampingRatio: NativeAgentMotion.springDamping),
            apply: { [weak self] step in
                if let now = place() { self?.goal = now }
                self?.stand(at: step)
            }, completion: { [weak self] in
                self?.stand(at: 1)
                landed()
                self?.end()
            })
        self.animator = animator
        animator.start()
    }

    func end() {
        animator?.cancel()
        animator = nil
        guard let panel else { return }
        self.panel = nil
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NativeAgentMotion.quickDuration
            panel.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated { panel.orderOut(nil) }
        }
    }

    private func stand(at step: CGFloat) {
        guard let panel else { return }
        let now = HUDMotion.mix(from, goal, step)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if !panel.frame.contains(now) { panel.setFrame(panel.frame.union(now), display: false) }
        picture.frame = now.offsetBy(dx: -panel.frame.minX, dy: -panel.frame.minY)
        picture.cornerRadius = ShellRadius.inline + (ShellRadius.card - ShellRadius.inline) * step
        CATransaction.commit()
    }

    private static func panel(over room: NSRect) -> NSPanel {
        let panel = NSPanel(contentRect: room.insetBy(dx: -room.width * 0.1, dy: -room.height * 0.1),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.sharingType = .readOnly
        panel.contentView = NSView()
        panel.contentView?.wantsLayer = true
        return panel
    }
}
