import Foundation
import Observation
import SwiftUI
#if os(iOS)
import UIKit
#endif
// Blueprint: | `AnswerEdgeLook.swift` | Reader-local exploration of one quantity, one tick per crossing sample, named choices for a leap and a frozen pair only on Ask |

@MainActor @Observable
final class AnswerEdgeLook {
    let edge: AnswerEdge
    let block: String
    let message: String
    @ObservationIgnored weak var reader: TranscriptReaderCore?
    private(set) var count: Int
    private(set) var points: [AnswerEdge.Crossing] = []
    private(set) var open = false

    init(_ edge: AnswerEdge, at block: TranscriptBlock, reader: TranscriptReaderCore) {
        self.edge = edge
        self.reader = reader
        self.block = block.id
        message = block.messageID
        count = edge.form.at
    }

    var selected: AnswerEdge.Crossing? { points.count == 1 ? points.first : nil }

    func show(_ visible: Bool) {
        guard visible != open else { return }
        open = visible
        reader?.reserveCases(block, open: visible)
    }

    func select(_ point: AnswerEdge.Crossing) {
        guard edge.contains(point) else { return }
        count = point.lower + (point.forward ? edge.step : 0)
        points = [point]
        show(true)
    }

    func ask() {
        guard let selected, let held = edge.held(selected, message: message, block: block) else { return }
        reader?.askAboutChange(held)
    }

    private func adjacent(_ forward: Bool) -> Int? {
        if forward { return edge.changes.first { $0 >= count } }
        return edge.changes.last { $0 < count }
    }

    var next: Bool { adjacent(true) != nil }
    var previous: Bool { adjacent(false) != nil }

    func jump(_ forward: Bool) {
        guard let lower = adjacent(forward) else { return }
        select(edge.crossing(lower, forward: forward))
        reader?.revealCases(block)
        #if os(iOS)
        if UIAccessibility.isVoiceOverRunning { UIAccessibility.post(notification: .announcement, argument: spoken) }
        #endif
    }

    func step(_ forward: Bool) {
        move(count + (forward ? edge.step : -edge.step), tick: false)
        reader?.revealCases(block)
    }

    func move(_ target: Int, tick: Bool) {
        if !open { show(true) }
        let x = min(edge.form.through, max(edge.form.from, target))
        guard count != x else { return }
        let forward = count < x
        let crossed = min(count, x)..<max(count, x)
        count = x
        let hits = edge.changes.filter { crossed.contains($0) }
        guard !hits.isEmpty else { return }
        if tick { NativeAgentTick.edge.play() }
        points = (forward ? hits : Array(hits.reversed())).map { edge.crossing($0, forward: forward) }
    }

    var onPair: Bool {
        guard let selected else { return false }
        return count == selected.lower + (selected.forward ? edge.step : 0)
    }

    var spoken: String {
        if let selected, onPair {
            return edge.pair(selected, spoken: true)
        }
        return edge.reading(count)
    }
}

struct AnswerEdgeGrip: View {
    let look: AnswerEdgeLook
    @State private var start: Int?
    @GestureState private var dragging = false
    @FocusState private var focused: Bool

    var body: some View {
        Rectangle().fill(.primary.opacity(look.open ? 0.09 : 0.035))
            .overlay(alignment: .bottom) { Rectangle().fill(.secondary).frame(height: 1) }
            .contentShape(Rectangle())
            .highPriorityGesture(drag)
            .onChange(of: dragging) { _, down in if !down { start = nil } }
            .onTapGesture {
                focused = true
                if look.next { look.jump(true) }
                else if look.previous { look.jump(false) }
                else { look.show(true); look.reader?.revealCases(look.block) }
            }
            #if os(macOS)
            .focusable()
            .focused($focused)
            .onKeyPress(keys: [.upArrow, .rightArrow], phases: [.down, .repeat]) { _ in look.step(true); return .handled }
            .onKeyPress(keys: [.downArrow, .leftArrow], phases: [.down, .repeat]) { _ in look.step(false); return .handled }
            #endif
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(look.edge.form.varying))
            .accessibilityHint("Slide to compare. Use the actions to jump to a change.")
            .accessibilityValue(Text(look.spoken))
            .modifier(FaceCanvasSteps(steps: look.step))
            .accessibilityActions {
                if look.next { Button("Next change") { look.jump(true) } }
                if look.previous { Button("Previous change") { look.jump(false) } }
                if look.selected != nil, look.reader?.takesChange == true { Button("Ask about this") { look.ask() } }
            }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .global)
            .updating($dragging) { _, down, _ in down = true }
            .onChanged { value in
                let delta = value.translation
                guard start != nil || abs(delta.width) > abs(delta.height) else { return }
                if start == nil {
                    start = look.count
                    focused = true
                    look.show(true)
                    look.reader?.revealCases(look.block)
                }
                let edge = look.edge
                let steps = (edge.form.through - edge.form.from) / edge.step
                let travel = min(12, 240 / CGFloat(steps))
                guard let shift = Int(exactly: (delta.width / travel).rounded()), let start else { return }
                look.move(start + min(steps, max(-steps, shift)) * edge.step, tick: true)
            }
            .onEnded { _ in start = nil }
    }
}

struct AnswerEdgeCases: View {
    let look: AnswerEdgeLook

    var body: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
            HStack {
                Button { look.jump(false) } label: { Image(systemName: "chevron.left") }
                    .disabled(!look.previous).accessibilityLabel("Previous change")
                Button("Next change") { look.jump(true) }.disabled(!look.next)
                Spacer(minLength: 0)
                Button { look.show(false) } label: { Image(systemName: "xmark") }
                    .accessibilityLabel("Close comparison")
            }
            .font(.callout)
            ScrollView {
                VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
                    if !look.onPair { Text(look.edge.reading(look.count)).foregroundStyle(.secondary) }
                    if look.points.isEmpty {
                        Text(look.edge.changes.isEmpty ? "No change in this range." : "Slide the number or jump to a change.")
                    } else if let point = look.selected {
                        Text(look.edge.pair(point)).accessibilityLabel(look.edge.pair(point, spoken: true))
                    } else {
                        ForEach(look.points, id: \.self) { point in
                            Button { look.select(point) } label: {
                                Text(look.edge.pair(point)).multilineTextAlignment(.leading).underline()
                            }
                            .accessibilityLabel(look.edge.pair(point, spoken: true))
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .monospacedDigit()
            }
            .font(.subheadline)
            .scrollBounceBehavior(.basedOnSize)
            if look.reader?.takesChange == true {
                Button("Ask about this") { look.ask() }.disabled(look.selected == nil)
                    .font(.callout.weight(.medium))
            }
        }
        .buttonStyle(.plain)
        .padding(.vertical, NativeAgentSpacing.sm)
    }
}
