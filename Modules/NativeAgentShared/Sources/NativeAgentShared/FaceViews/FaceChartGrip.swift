import Charts
import SwiftUI
// Blueprint: | `FaceChartGrip.swift` | A chart rule's label moves its slider through the same hand as a canvas mark. The proxy gives the travel of the whole control on this plot once at pickup. Only the label takes a drag, arrow keys and VoiceOver steps. The live chart follows the hand until the pane answers. |

struct FaceChartRules: View {
    let chart: PartFace.Chart
    let key: String
    let controls: FaceCanvasControls
    @State private var hand = FaceCanvasHand()

    var body: some View {
        let rules = chart.references ?? []
        let held = hand.standing.flatMap { standing in rules.first { $0.control == standing.control }?.grip }
        FaceChartView(chart: standing, drawing: key)
            .environment(\.chartHand, FaceChartHand(hand: hand, controls: controls))
            .onChange(of: held) { hand.drawn($0, $1) }
            .onChange(of: held.map { controls.writes($0) } == true) { _, writing in
                if !writing { hand.answered(held, controls) }
            }
            .onDisappear { hand.drop() }
    }

    private var standing: PartFace.Chart {
        guard let held = hand.standing else { return chart }
        var drawing = chart
        drawing.references = chart.references?.map { $0.control == held.control ? $0.placed(held.value) : $0 }
        return drawing
    }
}

@MainActor struct FaceChartHand {
    let hand: FaceCanvasHand
    let controls: FaceCanvasControls
}

extension EnvironmentValues {
    @Entry var chartHand: FaceChartHand? = nil
}

struct FaceChartGrip: ViewModifier {
    let rule: PartFace.Chart.Reference
    let grip: PartFace.Handle.Grip
    let owner: FaceChartHand
    let proxy: ChartProxy
    @GestureState private var dragging = false
    @State private var picked = false

    private var hand: FaceCanvasHand { owner.hand }
    private var vertical: Bool { rule.y != nil }

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .highPriorityGesture(drag)
            .onChange(of: dragging) { _, down in
                if !down && picked { release() }
            }
            #if os(macOS)
            .focusable()
            .onKeyPress(keys: [.upArrow, .rightArrow], phases: [.down, .repeat]) { _ in step(true); return .handled }
            .onKeyPress(keys: [.downArrow, .leftArrow], phases: [.down, .repeat]) { _ in step(false); return .handled }
            #endif
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(grip.title))
            .accessibilityValue(Text(PartFace.amount(hand.value(grip))))
            .modifier(FaceCanvasSteps(steps: step))
    }

    private func step(_ up: Bool) { hand.step(grip, up: up, owner.controls) }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($dragging) { _, down, _ in down = true }
            .onChanged { change in
                if !picked, let handle = handle() {
                    picked = hand.take(.init(id: grip.row, handle: handle, within: .identity), at: change.startLocation, owner.controls)
                }
                if picked { hand.move(to: change.location) }
            }
            .onEnded { change in
                guard picked else { return }
                hand.move(to: change.location)
                release()
            }
    }

    private func release() {
        picked = false
        hand.release([grip.row: grip])
    }

    private func handle() -> PartFace.Handle? {
        func value(_ position: CGFloat) -> Double? {
            vertical ? proxy.value(atY: position, as: Double.self) : proxy.value(atX: position, as: Double.self)
        }
        let length = vertical ? proxy.plotSize.height : proxy.plotSize.width
        guard let range = grip.scale?.range, length > 0, let start = value(0), let end = value(length), start != end else { return nil }
        let travel = Double(length) * ((range.upperBound - range.lowerBound) / (end - start))
        guard travel.isFinite, travel != 0 else { return nil }
        return PartFace.Handle(control: grip.row, from: .init(x: 0, y: 0, value: range.lowerBound),
                               to: .init(x: vertical ? 0 : travel, y: vertical ? travel : 0, value: range.upperBound),
                               turn: nil, values: nil, grip: grip)
    }
}
