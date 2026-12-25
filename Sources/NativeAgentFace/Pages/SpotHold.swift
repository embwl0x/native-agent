import AppKit
import NativeAgentShared
import QuartzCore
// Blueprint: | `SpotHold.swift` | `SpotHold`: a press held still over a picture or a movie, which shows the one before it for as long as it is held (`peeks`), or, dragged, draws the area it takes and hands it on as parts of the whole when it is let go, with a movie's moment, or a sound's where the area begins on its wave; the area that is held stays drawn, at one width however far the picture is zoomed, and breathes while the change asked for there is being made, still under Reduce Motion (`SpotHolding`, what the place that shows the picture knows of it); until the user has held an area once, a faint corner frame follows the pointer over it |

struct SpotHolding {
    var spot: InHand.Spot?
    var making = false
    var pressing: @MainActor (Bool) -> Void = { _ in }
    let hold: @MainActor (InHand.Spot?) -> Void
}

@MainActor
final class SpotHold: NSObject {
    private static let known = "nativeagent.hasHeldArea"
    private static let breath = "breath"
    private static let come = "come"
    private static let frameSide: CGFloat = 56
    private static let frameInk: Float = 0.6

    var room: () -> CGRect = { .zero }
    var moment: () -> Double? = { nil }
    var wave: (CGRect) -> Double? = { _ in nil }
    var starts: (CGPoint) -> Bool = { _ in true }
    var begins: () -> Void = {}
    var peeks: (Bool) -> Void = { _ in }
    private(set) var holding: SpotHolding?
    private let press = NSPressGestureRecognizer()
    private let mark = CAShapeLayer()
    private let corners = CAShapeLayer()
    private weak var view: NSView?
    private weak var canvas: NSView?
    private var tracking: NSTrackingArea?
    private var resting: CGPoint?
    private var start: CGPoint?
    private var gesture: SpotHolding?
    private var time: Double?
    private var drawn: InHand.Spot?

    init(on view: NSView, canvas: NSView) {
        (self.view, self.canvas) = (view, canvas)
        super.init()
        press.minimumPressDuration = 0.3
        press.allowableMovement = 4
        press.delaysPrimaryMouseButtonEvents = false
        press.isEnabled = false
        press.target = self
        press.action = #selector(pressed)
        view.addGestureRecognizer(press)
        for line in [mark, corners] {
            line.fillColor = nil
            line.strokeColor = .white
            line.shadowColor = .black
            line.shadowOpacity = 0.8
            line.shadowOffset = .zero
            line.zPosition = 1
        }
        corners.opacity = 0
    }

    var spot: InHand.Spot? { holding?.spot }

    func take(_ holding: SpotHolding?) {
        self.holding = holding
        press.isEnabled = holding != nil
        if start == nil { draw(holding?.spot) }
        breathe(holding?.making == true)
        watch()
    }

    func letGo() {
        guard spot != nil else { return }
        holding?.hold(nil)
    }

    func draw(_ spot: InHand.Spot?) {
        drawn = spot
        redraw()
    }

    func rect(of spot: InHand.Spot) -> CGRect {
        let room = room(), area = spot.area, flipped = canvas?.isFlipped == true
        return CGRect(x: room.minX + area.minX * room.width, y: room.minY + (flipped ? area.minY : 1 - area.maxY) * room.height,
                      width: area.width * room.width, height: area.height * room.height)
    }

    func redraw() {
        guard let layer = canvas?.layer else { return }
        if mark.superlayer !== layer { layer.addSublayer(mark) }
        still {
            mark.isHidden = drawn == nil
            mark.lineWidth = 2 / zoom
            mark.shadowRadius = 2 / zoom
            mark.path = drawn.map { CGPath(rect: rect(of: $0), transform: nil) }
        }
        frame(at: resting)
    }

    private var zoom: CGFloat { max(canvas?.convert(CGSize(width: 1, height: 1), to: nil).width ?? 1, 0.01) }

    private func still(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    private func breathe(_ breathes: Bool) {
        guard breathes, !NativeAgentMotion.reducesMotion else { return mark.removeAnimation(forKey: Self.breath) }
        guard mark.animation(forKey: Self.breath) == nil else { return }
        let breath = CASpringAnimation(perceptualDuration: NativeAgentMotion.breatheDuration / 2, bounce: 0)
        breath.keyPath = "opacity"
        breath.fromValue = 1
        breath.toValue = 0.35
        breath.duration = NativeAgentMotion.breatheDuration / 2
        breath.autoreverses = true
        breath.repeatCount = .infinity
        breath.isRemovedOnCompletion = false
        breath.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        mark.add(breath, forKey: Self.breath)
    }

    private func watch() {
        let finds = holding != nil && !UserDefaults.standard.bool(forKey: Self.known)
        if finds, tracking == nil, let view {
            let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
            view.addTrackingArea(area)
            tracking = area
        } else if !finds, let tracking {
            view?.removeTrackingArea(tracking)
            self.tracking = nil
            frame(at: nil)
        }
    }

    @objc(mouseEntered:) func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    @objc(mouseMoved:) func mouseMoved(with event: NSEvent) { frame(at: canvas?.convert(event.locationInWindow, from: nil)) }

    @objc(mouseExited:) func mouseExited(with event: NSEvent) { frame(at: nil) }

    private func frame(at place: CGPoint?) {
        let room = room(), side = min(Self.frameSide / zoom, room.width, room.height)
        guard let place, side > 0, start == nil, room.contains(place), starts(place), let layer = canvas?.layer else {
            resting = nil
            corners.opacity = 0
            return corners.removeAnimation(forKey: Self.come)
        }
        if corners.superlayer !== layer { layer.addSublayer(corners) }
        let box = CGRect(x: min(max(place.x - side / 2, room.minX), room.maxX - side), y: min(max(place.y - side / 2, room.minY), room.maxY - side),
                         width: side, height: side)
        still {
            corners.lineWidth = 1.5 / zoom
            corners.shadowRadius = 1.5 / zoom
            corners.path = Self.corners(of: box)
            corners.opacity = Self.frameInk
        }
        if resting == nil {
            let come = CABasicAnimation(keyPath: "opacity")
            come.fromValue = 0
            come.toValue = Self.frameInk
            come.beginTime = corners.convertTime(CACurrentMediaTime(), from: nil) + NativeAgentMotion.pulseDuration
            come.duration = NativeAgentMotion.standardDuration
            come.fillMode = .backwards
            corners.add(come, forKey: Self.come)
        }
        resting = place
    }

    private static func corners(of box: CGRect) -> CGPath {
        let arm = box.width / 4, path = CGMutablePath()
        for (x, along) in [(box.minX, arm), (box.maxX, -arm)] {
            for (y, up) in [(box.minY, arm), (box.maxY, -arm)] {
                path.move(to: CGPoint(x: x + along, y: y))
                path.addLine(to: CGPoint(x: x, y: y))
                path.addLine(to: CGPoint(x: x, y: y + up))
            }
        }
        return path
    }

    @objc private func pressed() {
        guard let canvas else { return }
        let room = room(), at = press.location(in: canvas)
        let point = CGPoint(x: min(room.maxX, max(room.minX, at.x)), y: min(room.maxY, max(room.minY, at.y)))
        switch press.state {
        case .began:
            guard room.contains(at), starts(at) else { return }
            gesture = holding
            gesture?.pressing(true)
            start = point
            begins()
            time = moment()
            NSCursor.crosshair.set()
            draw(nil)
            breathe(false)
            peeks(true)
        case .changed where start != nil:
            let taken = taken(to: point, in: room)
            if taken != nil { peeks(false) }
            draw(taken)
        case .ended where start != nil:
            let taken = taken(to: point, in: room)
            let captured = gesture
            letUp()
            if let taken {
                UserDefaults.standard.set(true, forKey: Self.known)
                captured?.hold(taken)
            } else { take(holding) }
        case .cancelled where start != nil:
            letUp()
            take(holding)
        default: break
        }
    }

    private func letUp() {
        gesture?.pressing(false)
        gesture = nil
        start = nil
        NSCursor.arrow.set()
        peeks(false)
    }

    private func taken(to end: CGPoint, in room: CGRect) -> InHand.Spot? {
        guard let start, room.width > 0, room.height > 0 else { return nil }
        let left = (min(start.x, end.x) - room.minX) / room.width, low = (min(start.y, end.y) - room.minY) / room.height
        let width = abs(end.x - start.x) / room.width, height = abs(end.y - start.y) / room.height
        let top = canvas?.isFlipped == true ? low : 1 - low - height
        let area = CGRect(x: left, y: top, width: width, height: height)
        return InHand.Spot(area, at: wave(area) ?? time)
    }
}
