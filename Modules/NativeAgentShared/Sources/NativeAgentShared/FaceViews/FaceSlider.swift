import Foundation
import SwiftUI
// Blueprint: | `FaceSlider.swift` | A bounded number drawn as a slider that holds the drag and settles once when it ends, on its step, or hands each new step to its row while dragging when the row takes it, and otherwise stands at the number it is given (`FacePageSession.drawn` keeps the user's own there); tick marks only for 10 steps or fewer |

struct FaceSlider: View {
    let label: String
    let value: Double?
    let scale: PartFace.Control.Number.SliderScale
    let settle: (Double) -> Void
    var live: ((Double?) -> Bool)? = nil
    @State private var held: Double?
    @State private var dragging = false
    @State private var lastLive: Double?
    @State private var stepped = false

    static let tickedSteps = 10.0

    private var range: ClosedRange<Double> { scale.range }

    private var ticked: Double? {
        guard let step = scale.step, (range.upperBound - range.lowerBound) / step <= Self.tickedSteps + 1e-9 else { return nil }
        return step
    }

    private var words: String {
        if let held { return PartFace.amount(scale.landed(held)) }
        return value.map(PartFace.amount) ?? "–"
    }

    private var widest: String {
        let magnitude = Swift.max(abs(range.lowerBound), abs(range.upperBound))
        let whole = magnitude < 1e15 ? String(Int64(magnitude)).count : 16
        let digits = scale.digits
        return (range.lowerBound < 0 ? "-" : "") + String(repeating: "8", count: whole)
            + (digits > 0 ? "." + String(repeating: "8", count: digits) : "")
    }

    private var position: Binding<Double> {
        Binding(get: { held ?? value ?? range.lowerBound }, set: { moved in
            if dragging {
                held = moved
                let landed = scale.landed(moved)
                if let live, landed != (lastLive ?? value) {
                    lastLive = landed
                    if live(landed) { stepped = true }
                }
                return
            }
            var target = scale.landed(moved)
            if target == value, let step = scale.step, let value, moved != value {
                target = scale.landed(value + (moved > value ? step : -step))
            }
            if target != value { settle(target) }
        })
    }

    private func editing(_ began: Bool) {
        dragging = began
        guard !began else { return }
        let carried = stepped && live?(nil) == true
        stepped = false
        lastLive = nil
        guard let moved = held else { return }
        held = nil
        let target = scale.landed(moved)
        if !carried, target != value { settle(target) }
    }

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if let ticked { Slider(value: position, in: range, step: ticked, onEditingChanged: { editing($0) }) }
                else { Slider(value: position, in: range, onEditingChanged: { editing($0) }) }
            }
            .frame(width: 160)
            .accessibilityLabel(label)
            .accessibilityValue(words)
            ZStack(alignment: .trailing) {
                Text(widest).hidden()
                Text(words)
            }
            .monospacedDigit()
            .lineLimit(1)
            .accessibilityHidden(true)
        }
        .fixedSize()
    }
}
