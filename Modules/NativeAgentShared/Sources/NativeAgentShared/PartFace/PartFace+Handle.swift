import CoreGraphics
import Foundation
// Blueprint: | `PartFace+Handle.swift` | `PartFace.Handle`: a canvas mark or chart rule that moves a number control of its own face along a line or a turn; the control it holds once bound (`Grip`: its row, bounds, value and setting call, the very ones its slider has), where a value puts the mark from where it was drawn (a mark its face did not redraw stands `drawn` at the value it had), the value a move of the hand gives, landed on the control's own steps; only a control found once, that can move, asks nothing first and is set by the pane's own setter (`Call.sets(row:)`) is bound; and what is left of it in a still, the mark where it stood (`settled`) |

extension PartFace {
    public struct Handle: Codable, Sendable, Equatable {
        public struct End: Codable, Sendable, Equatable {
            public let x: Double
            public let y: Double
            public let value: Double
        }

        public struct Turn: Codable, Sendable, Equatable {
            public let cx: Double
            public let cy: Double
            public let from: Double
            public let to: Double
        }

        public struct Grip: Codable, Sendable, Equatable {
            public let section: String
            public let row: String
            public let title: String
            public let number: Control.Number
            public let call: Call
            public let alone: Bool

            var scale: Control.Number.SliderScale? { number.sliderScale }

            public func setting(_ value: Double) -> Call? {
                number.takes(value) ? Control(call: call, number: number).settingCall(String(value)) : nil
            }
        }

        public static let fields = ["control", "from", "to", "turn", "values", "drawn"]

        public let control: String
        public let from: End?
        public let to: End?
        public let turn: Turn?
        public let values: [Double]?
        public var drawn: Double?
        public var stands: Double?
        public var grip: Grip?

        private var span: (from: Double, to: Double)? {
            if let from, let to, from.value != to.value { return (from.value, to.value) }
            guard turn != nil, let values, values.count == 2, values[0] != values[1] else { return nil }
            return (values[0], values[1])
        }

        private func along(_ value: Double) -> Double {
            span.map { ((value - $0.from) / ($0.to - $0.from)).clamped } ?? 0
        }

        var shift: CGAffineTransform {
            guard let stands, let drawn, stands != drawn else { return .identity }
            let moved = along(stands) - along(drawn)
            if let turn {
                return CGAffineTransform(translationX: -turn.cx, y: -turn.cy)
                    .concatenating(CGAffineTransform(rotationAngle: (turn.to - turn.from) * moved * .pi / 180))
                    .concatenating(CGAffineTransform(translationX: turn.cx, y: turn.cy))
            }
            guard let from, let to else { return .identity }
            return CGAffineTransform(translationX: (to.x - from.x) * moved, y: (to.y - from.y) * moved)
        }

        func moved(_ start: CGPoint, to now: CGPoint) -> Double {
            if let turn {
                func angle(_ point: CGPoint) -> Double { atan2(Double(point.y) - turn.cy, Double(point.x) - turn.cx) * 180 / .pi }
                let whole = turn.to - turn.from
                return whole == 0 ? 0 : (angle(now) - angle(start)).remainder(dividingBy: 360) / whole
            }
            guard let from, let to else { return 0 }
            let across = to.x - from.x, down = to.y - from.y
            let length = across * across + down * down
            return length > 0 ? (Double(now.x - start.x) * across + Double(now.y - start.y) * down) / length : 0
        }

        func value(from held: Double, moved: Double) -> Double? {
            guard let span, let scale = grip?.scale else { return nil }
            return scale.landed(span.from + (along(held) + moved).clamped * (span.to - span.from))
        }

        func settled(_ mark: Canvas.Item) -> Canvas.Item {
            let shift = self.shift
            guard !shift.isIdentity else { return mark }
            var group = Canvas.Item(kind: "group")
            (group.x, group.y) = (Double(shift.tx), Double(shift.ty))
            let turned = atan2(Double(shift.b), Double(shift.a)) * 180 / .pi
            if turned != 0 { group.rotate = turned }
            group.items = [mark]
            return group
        }
    }

    public func bindingHandles() -> PartFace {
        guard sections.contains(where: { $0.block?.canvas?.handled == true || $0.block?.chart?.handled == true }) else { return self }
        var grips: [String: Handle.Grip] = [:]
        let rows = Dictionary(grouping: allRows, by: \.id)
        for section in sections {
            for row in section.allRows where rows[row.id]?.count == 1 {
                guard let control = row.control, control.confirm?.isEmpty != false, let number = control.number, number.moves,
                      let call = control.call, call.sets(row: row.id) else { continue }
                grips[row.id] = .init(section: section.id, row: row.id, title: row.title, number: number, call: call,
                                     alone: row.onlyMarks == true)
            }
        }
        var face = self
        face.sections = sections.map { given in
            guard var block = given.block else { return given }
            if let chart = block.chart, chart.handled {
                block.chart?.references = chart.references?.map { reference in
                    var rule = reference
                    rule.grip = rule.control.flatMap { grips[$0] }
                    guard let grip = rule.grip else { return rule }
                    return rule.placed(grip.number.value)
                }
            }
            block.canvas = block.canvas?.mapping { given in
                guard var handle = given.handle else { return given }
                handle.grip = grips[handle.control]
                handle.stands = handle.grip?.number.value
                handle.drawn = handle.drawn ?? handle.stands
                var item = given
                item.handle = handle
                return item
            }
            var section = given
            section.block = block
            return section
        }
        return face
    }
}

extension PartFace.Chart {
    var handled: Bool { references?.contains { $0.control != nil || $0.grip != nil } == true }
}

extension PartFace.Canvas {
    var handled: Bool { containsItem { $0.handle != nil } }
}

private extension Double {
    var clamped: Double { Swift.min(Swift.max(self, 0), 1) }
}
