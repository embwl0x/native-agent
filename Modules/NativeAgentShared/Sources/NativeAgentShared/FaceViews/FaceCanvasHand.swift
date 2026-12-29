import Observation
import SwiftUI
// Blueprint: | `FaceCanvasHand.swift` | The user's hand on a drawing: `FaceCanvasControls`, the number controls its marks move, every value sent through the pane's own setter (`FacePageSession.drag`: live and one at a time where a slider is, once on letting go where it is not), and `FaceCanvasHand`, the mark held now: it stands on the control's steps under the finger, a turn adding up each change of angle, and after it is let go only until the last write is answered and that answer is drawn, when the drawing is the truth; goes back to the value it had on Escape, sends nothing more when its mark is gone, and steps from the keyboard and VoiceOver |

@MainActor struct FaceCanvasControls {
    typealias Grip = PartFace.Handle.Grip

    let session: FacePageSession
    let door: any FaceDoor

    func item(_ grip: Grip) -> FaceItemID { FaceItemID(section: FaceView.drawnID(grip.section, scope: "face"), row: grip.row) }

    func held(_ grip: Grip) -> Bool { session.held(item(grip)) }
    func writes(_ grip: Grip) -> Bool { session.writes(item(grip)) }
    func answer(_ grip: Grip) -> Double? { session.answer(item(grip))?.value }

    func alone(_ canvas: PartFace.Canvas) -> [FaceItemID] {
        canvas.flat.compactMap { $0.handle?.grip }.filter(\.alone).map { item($0) }
    }

    func move(_ grip: Grip, from standing: Double, to value: Double) -> Bool {
        session.drag(item(grip), row: grip.row, from: String(standing), to: String(value), call: grip.setting(value), door: door, waits: true)
    }

    func finish(_ grip: Grip) -> Bool { session.drag(item(grip), row: grip.row, to: nil, call: nil, door: door) }
    func drop(_ grip: Grip) { session.drop(item(grip)) }
}

@MainActor @Observable final class FaceCanvasHand {
    typealias Grip = PartFace.Handle.Grip
    typealias Standing = FaceCanvasScene.Standing

    private struct Hold {
        let grip: Grip
        let handle: PartFace.Handle
        let within: CGAffineTransform
        let first: Double
        let controls: FaceCanvasControls
        var last: CGPoint
        var moved = 0.0
        var wrote = false
    }

    private(set) var standing: Standing?
    private(set) var holding = false
    @ObservationIgnored private var hold: Hold?
    @ObservationIgnored private var seen: Set<Double> = []
    @ObservationIgnored private var awaits = false

    func value(_ grip: Grip) -> Double {
        if let standing, standing.control == grip.row { standing.value } else { grip.number.value }
    }

    func take(_ held: FaceCanvasScene.Meaning.Handling, at point: CGPoint, _ controls: FaceCanvasControls) -> Bool {
        guard hold == nil, let grip = held.handle.grip, grip.scale != nil, !controls.held(grip) else { return false }
        let first = value(grip), within = held.within.inverted()
        hold = Hold(grip: grip, handle: held.handle, within: within, first: first, controls: controls, last: point.applying(within))
        awaits = false
        holding = true
        standing = Standing(control: grip.row, value: first)
        controls.session.attention.grab { [weak self] in self?.putBack() }
        return true
    }

    func move(to point: CGPoint) {
        guard var hold else { return }
        let point = point.applying(hold.within)
        hold.moved += hold.handle.moved(hold.last, to: point)
        hold.last = point
        self.hold = hold
        guard let value = hold.handle.value(from: hold.first, moved: hold.moved), value != standing?.value else { return }
        standing = Standing(control: hold.grip.row, value: value)
        send(value)
    }

    func release(_ grips: [String: Grip]) {
        guard let hold else { return }
        guard hold.grip.call.matches(grips[hold.grip.row]?.call) else { return drop() }
        end()
        settle(hold)
    }

    func drop() {
        guard let hold else { return }
        end()
        hold.controls.drop(hold.grip)
        standing = nil
    }

    private func putBack() {
        guard let first = hold?.first else { return }
        if hold?.wrote == true, !send(first) { return drop() }
        guard let hold else { return }
        end()
        standing = Standing(control: hold.grip.row, value: first)
        settle(hold)
    }

    @discardableResult private func send(_ value: Double) -> Bool {
        guard let hold, hold.controls.move(hold.grip, from: hold.first, to: value) else { return false }
        self.hold?.wrote = true
        seen = []
        return true
    }

    private func end() {
        hold?.controls.session.attention.ungrab()
        hold = nil
        holding = false
    }

    private func settle(_ hold: Hold) {
        guard hold.wrote, hold.controls.finish(hold.grip) else {
            standing = nil
            return
        }
        if !hold.controls.writes(hold.grip) { answered(hold.grip, hold.controls) }
    }

    func step(_ grip: Grip, up: Bool, _ controls: FaceCanvasControls) {
        guard hold == nil, let scale = grip.scale, !controls.held(grip) else { return }
        let from = value(grip)
        let step = scale.step ?? (scale.range.upperBound - scale.range.lowerBound) / 20
        let target = scale.landed(from + (up ? step : -step))
        guard target != from, controls.move(grip, from: from, to: target), controls.finish(grip) else { return }
        seen = []
        awaits = false
        standing = Standing(control: grip.row, value: target)
        if !controls.writes(grip) { answered(grip, controls) }
    }

    func drawn(_ old: Grip?, _ grip: Grip?) {
        if let hold, !hold.grip.call.matches(grip?.call) { return drop() }
        guard old?.number.value != grip?.number.value else { return }
        if let grip { seen.insert(grip.number.value) }
        guard hold == nil, standing != nil, awaits || grip == nil else { return }
        standing = nil
    }

    func answered(_ grip: Grip?, _ controls: FaceCanvasControls?) {
        guard hold == nil, let standing else { return }
        guard let grip, let answer = controls?.answer(grip), grip.number.value != answer, grip.number.value != standing.value,
              !seen.contains(answer) else {
            self.standing = nil
            return
        }
        awaits = true
    }
}
