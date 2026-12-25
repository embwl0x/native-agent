import NativeAgentShared
import QuartzCore
import UIKit
// Blueprint: | `SpotHold.swift` | `SpotHold`: a finger held still and then dragged over a picture or a movie on the phone, drawn as the area it takes and handed on as parts of the whole when it lifts, with a movie's moment; the area that is held stays drawn, at one width however far the picture is zoomed (`SpotHolding`, what the place that shows it knows of it) |

struct SpotHolding {
    var spot: InHand.Spot?
    var pressing: @MainActor (Bool) -> Void = { _ in }
    let hold: @MainActor (InHand.Spot?) -> Void
}

@MainActor
final class SpotHold: NSObject {
    var room: () -> CGRect = { .zero }
    var moment: () -> Double? = { nil }
    var zoom: () -> CGFloat = { 1 }
    var begins: () -> Void = {}
    private(set) var holding: SpotHolding?
    private let press = UILongPressGestureRecognizer()
    private let mark = CAShapeLayer()
    private weak var canvas: UIView?
    private var start: CGPoint?
    private var gesture: SpotHolding?
    private var time: Double?
    private var drawn: InHand.Spot?

    init(on view: UIView, canvas: UIView) {
        self.canvas = canvas
        super.init()
        press.minimumPressDuration = 0.3
        press.isEnabled = false
        press.addTarget(self, action: #selector(pressed))
        view.addGestureRecognizer(press)
        mark.fillColor = nil
        mark.strokeColor = UIColor.white.cgColor
        mark.shadowColor = UIColor.black.cgColor
        mark.shadowOpacity = 0.8
        mark.shadowOffset = .zero
        canvas.layer.addSublayer(mark)
    }

    var spot: InHand.Spot? { holding?.spot }

    func take(_ holding: SpotHolding?) {
        self.holding = holding
        press.isEnabled = holding != nil
        if start == nil { draw(holding?.spot) }
    }

    func letGo() {
        guard spot != nil else { return }
        holding?.spot = nil
        draw(nil)
        holding?.hold(nil)
    }

    func rect(of spot: InHand.Spot) -> CGRect {
        let room = room(), area = spot.area
        return CGRect(x: room.minX + area.minX * room.width, y: room.minY + area.minY * room.height,
                      width: area.width * room.width, height: area.height * room.height)
    }

    func redraw() {
        let zoom = max(zoom(), 0.01)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mark.isHidden = drawn == nil
        mark.lineWidth = 2 / zoom
        mark.shadowRadius = 2 / zoom
        mark.path = drawn.map { CGPath(rect: rect(of: $0), transform: nil) }
        CATransaction.commit()
    }

    private func draw(_ spot: InHand.Spot?) {
        drawn = spot
        redraw()
    }

    @objc private func pressed() {
        guard let canvas else { return }
        let room = room(), at = press.location(in: canvas)
        let point = CGPoint(x: min(room.maxX, max(room.minX, at.x)), y: min(room.maxY, max(room.minY, at.y)))
        switch press.state {
        case .began:
            guard room.contains(at) else { return }
            gesture = holding
            gesture?.pressing(true)
            start = point
            NativeAgentTick.light.play()
            begins()
            time = moment()
            draw(nil)
        case .changed where start != nil:
            draw(taken(to: point, in: room))
        case .ended where start != nil:
            let taken = taken(to: point, in: room)
            let captured = gesture
            letUp()
            draw(taken ?? spot)
            guard let taken else { return }
            holding?.spot = taken
            captured?.hold(taken)
        case .cancelled where start != nil:
            letUp()
            draw(spot)
        default: break
        }
    }

    private func letUp() {
        start = nil
        gesture?.pressing(false)
        gesture = nil
    }

    private func taken(to end: CGPoint, in room: CGRect) -> InHand.Spot? {
        guard let start, room.width > 0, room.height > 0 else { return nil }
        let area = CGRect(x: (min(start.x, end.x) - room.minX) / room.width, y: (min(start.y, end.y) - room.minY) / room.height,
                          width: abs(end.x - start.x) / room.width, height: abs(end.y - start.y) / room.height)
        return InHand.Spot(area, at: time)
    }
}
