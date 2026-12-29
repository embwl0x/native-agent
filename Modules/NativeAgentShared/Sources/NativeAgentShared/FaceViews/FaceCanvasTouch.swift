import SwiftUI
#if os(iOS)
import UIKit
import UIKit.UIGestureRecognizerSubclass
#endif
// Blueprint: | `FaceCanvasTouch.swift` | The one hand over a canvas: a press holds the mark under it as it was at the real touch-down, its identity and all it means, and before it takes a control, asks or holds a name it finds that same mark in the drawing as it is now; a drag moves the control its mark holds and one that could not starts nothing, a click on empty ground lets go of what was held, and the pointer points at a mark's name and wears its label, also when the mark moves under it; under it (`FaceCanvasStops`) what the keyboard and VoiceOver reach, one quiet element per stop kept by its mark's identity, an ask pressed, a name pointed at and held, a control stepped with its name and value in words; on the phone a tap points or holds and a drag begins only on a handle |

struct FaceCanvasTouch: View {
    typealias Placed = FaceCanvasScene.Placed

    private struct Press {
        let start: CGPoint
        let mark: Placed?
        var took = false
        var drags = false
    }

    private struct Over: Equatable {
        let id: String
        let label: String
        let grabs: Bool
    }

    let scene: FaceCanvasScene
    let hand: FaceCanvasHand
    let still: Bool
    let stirs: Bool
    let ask: ((PartFace.Call) -> Void)?
    let asking: Bool
    let controls: FaceCanvasControls?
    @Environment(FaceAttention.self) private var attention: FaceAttention?
    @State private var press: Press?
    @State private var over: Over?
    @State private var pointer: CGPoint?
    @State private var id = UUID()
    @GestureState private var pressing = false

    var body: some View {
        GeometryReader { proxy in
            let k = max(Double(proxy.size.width) / scene.width, 0.0001)
            ZStack(alignment: .topLeading) {
                FaceCanvasStops(scene: scene, hand: hand, ask: ask, asking: asking, controls: controls, k: k)
                #if os(macOS)
                if stirs, pointer != nil {
                    TimelineView(.animation(minimumInterval: 0.1)) { timeline in
                        Color.clear.onChange(of: timeline.date) { point(k) }
                    }
                    .allowsHitTesting(false).accessibilityHidden(true)
                }
                Color.clear.contentShape(Rectangle())
                    .gesture(drag(k))
                    .onContinuousHover { phase in
                        if case .active(let point) = phase { pointer = point } else { pointer = nil }
                        point(k)
                    }
                    .pointerStyle(over.map { over -> PointerStyle in over.grabs ? (hand.holding ? .grabActive : .grabIdle) : .link })
                    .help(over?.label ?? "")
                    .accessibilityHidden(true)
                #else
                Color.clear.contentShape(Rectangle())
                    .gesture(FaceCanvasTap(began: { pressed(at: $0, k) }, ended: { released(at: $0, k) }))
                    .accessibilityHidden(true)
                if controls != nil {
                    ForEach(scene.stops.filter { $0.grip != nil }) { stop in
                        let grasp = stop.grasp.applying(CGAffineTransform(scaleX: k, y: k))
                        Color.clear
                            .contentShape(grasp.union(grasp.strokedPath(StrokeStyle(lineWidth: PartFace.Ask.reach, lineCap: .round, lineJoin: .round))))
                            .highPriorityGesture(drag(k))
                            .accessibilityHidden(true)
                    }
                }
                #endif
            }
            .onChange(of: scene.version) { point(k) }
            .onChange(of: pressing) { _, now in
                guard !now, let press else { return }
                self.press = nil
                if press.took { hand.release(scene.grips) }
            }
        }
        .onDisappear {
            attention?.point(nil, by: id)
            hand.drop()
        }
    }

    private func at(_ point: CGPoint, _ k: Double) -> CGPoint { CGPoint(x: Double(point.x) / k, y: Double(point.y) / k) }

    private var placed: [Placed] { scene.placed(at: Date(), hand.standing, still: still) }

    private func mark(at point: CGPoint, _ k: Double) -> Placed? { FaceCanvasScene.hit(at(point, k), in: placed, unit: 1 / k) }

    private func drag(_ k: Double) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($pressing) { _, pressing, _ in pressing = true }
            .onChanged { change in
                if press?.start != change.startLocation { pressed(at: change.startLocation, k) }
                guard let press else { return }
                if !press.drags, hypot(change.translation.width, change.translation.height) >= 3 {
                    self.press?.drags = true
                    self.press?.took = take(press, k)
                }
                if self.press?.took == true { hand.move(to: at(change.location, k)) }
            }
            .onEnded { released(at: $0.location, k) }
    }

    private func pressed(at point: CGPoint, _ k: Double) {
        press = Press(start: point, mark: mark(at: point, k))
    }

    private func take(_ press: Press, _ k: Double) -> Bool {
        guard let controls, let mark = press.mark, let held = mark.meaning.handle,
              let now = placed.first(where: { $0.id == mark.id })?.meaning.handle,
              now.id == held.id, let grip = held.handle.grip, grip.call.matches(now.handle.grip?.call) else { return false }
        return hand.take(now, at: at(press.start, k), controls)
    }

    private func released(at point: CGPoint, _ k: Double) {
        guard let press else { return }
        self.press = nil
        if press.took {
            hand.release(scene.grips)
            return
        }
        let now = mark(at: point, k)
        guard let held = press.mark?.meaning else {
            if now == nil { attention?.letGo() }
            return
        }
        if held.handle != nil, press.drags { return }
        if let asked = held.ask, asked.ask.held == nil, let call = asked.ask.call, let ask {
            if !asking, let current = now?.meaning.ask, current.id == asked.id, current.ask.held == nil, call.matches(current.ask.call) { ask(call) }
            return
        }
        if let about = held.about, now?.meaning.about == about { attention?.hold(about.name, canvas: true) }
    }

    private func point(_ k: Double) {
        guard !hand.holding else { return }
        let under = pointer.flatMap { mark(at: $0, k) }
        attention?.point(under?.meaning.about?.name, by: id)
        let next = under.flatMap { mark -> Over? in
            if let asked = mark.meaning.ask, ask != nil {
                return Over(id: asked.id, label: asked.label + (asked.ask.held.map { " (held: " + $0 + ")" } ?? ""), grabs: false)
            }
            if controls != nil, let handle = mark.meaning.handle, let grip = handle.handle.grip { return Over(id: handle.id, label: grip.title, grabs: true) }
            return mark.meaning.about.map { Over(id: mark.id, label: mark.label ?? $0.name, grabs: false) }
        }
        if next != over { over = next }
    }
}

#if os(iOS)
private struct FaceCanvasTap: UIGestureRecognizerRepresentable {
    let began: (CGPoint) -> Void
    let ended: (CGPoint) -> Void

    final class Recognizer: UITapGestureRecognizer {
        var began: (() -> Void)?

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            super.touchesBegan(touches, with: event)
            began?()
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> CoordinateSpaceConverter { converter }

    func makeUIGestureRecognizer(context: Context) -> Recognizer {
        let recognizer = Recognizer()
        listen(recognizer, context.coordinator)
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: Recognizer, context: Context) { listen(recognizer, context.coordinator) }

    func handleUIGestureRecognizerAction(_ recognizer: Recognizer, context: Context) {
        if recognizer.state == .ended { ended(context.converter.localLocation) }
    }

    private func listen(_ recognizer: Recognizer, _ converter: CoordinateSpaceConverter) {
        recognizer.began = { began(converter.localLocation) }
    }
}
#endif

struct FaceCanvasStops: View {
    let scene: FaceCanvasScene
    let hand: FaceCanvasHand
    let ask: ((PartFace.Call) -> Void)?
    let asking: Bool
    let controls: FaceCanvasControls?
    let k: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ForEach(scene.stops.filter { ($0.ask != nil && ask != nil) || ($0.grip != nil && controls != nil) || $0.about != nil }) { stop in
            let frame = stop.frame.applying(CGAffineTransform(scaleX: k, y: k)), reach = CGFloat(PartFace.Ask.reach)
            let wide = max(frame.width, reach), tall = max(frame.height, reach)
            FaceCanvasStop(stop: stop, hand: hand, ask: ask, asking: asking, controls: controls)
                .id([stop.id, stop.about ?? ""])
                .frame(width: wide, height: tall)
                .position(x: frame.midX, y: frame.midY)
                .animation(reduceMotion ? nil : .spring(response: FaceCanvasScene.response, dampingFraction: 1), value: frame)
        }
    }
}

private struct FaceCanvasStop: View {
    let stop: FaceCanvasScene.Stop
    let hand: FaceCanvasHand
    let ask: ((PartFace.Call) -> Void)?
    let asking: Bool
    let controls: FaceCanvasControls?
    @Environment(FaceAttention.self) private var attention: FaceAttention?
    @Environment(\.canvasQuestion) private var question
    @FocusState private var focused: Bool
    @State private var id = UUID()

    private var asks: PartFace.Call? { ask == nil || asking || stop.ask?.ask.held != nil ? nil : stop.ask?.ask.call }
    private var grip: PartFace.Handle.Grip? { controls == nil ? nil : stop.grip }
    private var label: String {
        if ask != nil, let asked = stop.ask { return asked.label + (asked.ask.held.map { " (held: " + $0 + ")" } ?? "") }
        return grip?.title ?? stop.label ?? stop.about.map { "Point at " + $0 } ?? ""
    }
    private var words: String {
        var values: [String] = []
        if let grip { values.append(PartFace.amount(hand.value(grip))) }
        if let name = stop.about, !label.contains(name) { values.append(name) }
        if let attached = question?.attached { values.append("Attached to question " + attached) }
        return values.joined(separator: ", ")
    }

    var body: some View {
        Color.clear.contentShape(Rectangle())
            .focusable().focused($focused)
            .onChange(of: focused) { _, now in attention?.point(now ? stop.about : nil, by: id) }
            .onKeyPress(keys: [.return, .space]) { key in
                if key.modifiers.contains(.option), let name = stop.about, let question {
                    if NativePersonInput.isPressing { question.ask(name) }
                    return .handled
                }
                return act(byPerson: NativePersonInput.isPressing) ? .handled : .ignored
            }
            .onKeyPress(keys: [.upArrow, .rightArrow], phases: [.down, .repeat]) { _ in step(up: true) ? .handled : .ignored }
            .onKeyPress(keys: [.downArrow, .leftArrow], phases: [.down, .repeat]) { _ in step(up: false) ? .handled : .ignored }
            .onDisappear { attention?.point(nil, by: id) }
            .accessibilityElement()
            .accessibilityLabel(Text(label))
            .accessibilityValue(Text(words))
            .accessibilityAddTraits(traits)
            .accessibilityAction { _ = act(byPerson: false) }
            .accessibilityActions {
                if let name = stop.about, let question { Button("Ask about this") { question.ask(name) } }
            }
            .modifier(FaceCanvasSteps(steps: grip == nil ? nil : { _ = step(up: $0) }))
    }

    private var traits: AccessibilityTraits {
        if stop.about != nil, attention?.canvasSelection == stop.about { return [.isButton, .isSelected] }
        return grip != nil && stop.ask == nil && stop.about == nil ? [] : .isButton
    }

    private func act(byPerson: Bool) -> Bool {
        if ask != nil, stop.ask != nil {
            guard let asks else { return false }
            ask?(asks)
            return true
        }
        guard let name = stop.about, let attention else { return false }
        attention.hold(name, canvas: true, byPerson: byPerson)
        return true
    }

    private func step(up: Bool) -> Bool {
        guard let grip, let controls else { return false }
        hand.step(grip, up: up, controls)
        return true
    }
}

struct FaceCanvasSteps: ViewModifier {
    let steps: ((Bool) -> Void)?

    func body(content: Content) -> some View {
        if let steps {
            content.accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: steps(true)
                case .decrement: steps(false)
                @unknown default: break
                }
            }
        } else { content }
    }
}
