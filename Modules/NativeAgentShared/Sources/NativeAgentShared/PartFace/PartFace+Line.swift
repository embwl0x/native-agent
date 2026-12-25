// Blueprint: | `PartFace+Line.swift` | The figure a face with no line of its own rests as: its first stat or gauge, with its label and unit |

extension PartFace {
    public var leadingFigure: String? {
        for block in sections.compactMap(\.block) {
            if let stat = block.stat, let figure = stat.figure { return Self.named(figure, stat.label, stat.shownUnit) }
            if let gauge = block.gauge, let value = gauge.value { return Self.named(Self.figure(value, digits: gauge.digits), gauge.label, gauge.unit) }
        }
        return nil
    }

    private static func named(_ figure: String, _ label: String?, _ unit: String?) -> String {
        [label.map { $0 + ":" }, figure, unit].compactMap { $0 }.joined(separator: " ")
    }
}
