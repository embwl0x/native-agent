import SwiftUI
// Blueprint: | `TableChartLayout.swift` | Where a table's lying bars stand: names down one side, no wider than their words, their share or what the bars leave them, then a column for each measure on its own scale, every bar run from that column's zero with room kept for the words at its end, and a row as tall as its name or its bars; it is never narrower than the least at which the words and a readable bar fit, which is what it asks for when no width is given |

struct TableChartPart: LayoutValueKey {
    enum Place: Equatable, Sendable {
        case heading(measure: Int)
        case zero(measure: Int)
        case name(row: Int)
        case bar(row: Int, measure: Int, line: Int, value: Double)
        case words(row: Int, measure: Int, line: Int, value: Double?)
        case target(row: Int, measure: Int, line: Int)
    }

    static let defaultValue: Place? = nil
}

struct TableChartLayout: Layout {
    struct Scale: Equatable, Sendable {
        let low: Double
        let high: Double
        let lines: Int
    }

    let rows: Int
    let scales: [Scale]

    private static let gap = NativeAgentSpacing.md
    private static let near = NativeAgentSpacing.xs
    private static let namesLeast: CGFloat = 120
    private static let namesShare: CGFloat = 0.38
    private static let barLeast: CGFloat = 48
    private static let between: CGFloat = 2

    struct Laid {
        let offered: CGFloat?
        let size: CGSize
        let names: CGFloat
        let column: CGFloat
        let heading: CGFloat
        let line: CGFloat
        let left: [CGFloat]
        let right: [CGFloat]
        let tops: [CGFloat]
        let heights: [CGFloat]
    }

    func makeCache(subviews: Subviews) -> [Laid] { [] }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [Laid]) -> CGSize {
        laid(proposal.width, subviews, &cache).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout [Laid]) {
        let laid = laid(bounds.width, subviews, &cache)
        func start(_ measure: Int) -> CGFloat { bounds.minX + laid.names + Self.gap + CGFloat(measure) * (laid.column + Self.gap) }
        func across(_ value: Double, _ measure: Int) -> CGFloat {
            let scale = scales[measure], span = scale.high - scale.low
            let plot = laid.column - laid.left[measure] - laid.right[measure]
            return start(measure) + laid.left[measure] + (span > 0 ? plot * CGFloat((value - scale.low) / span) : 0)
        }
        func middle(_ row: Int, _ measure: Int, _ line: Int) -> CGFloat {
            let lines = CGFloat(scales[measure].lines), step = laid.line + Self.between
            return bounds.minY + laid.tops[row] + laid.heights[row] / 2 + (CGFloat(line) - (lines - 1) / 2) * step
        }
        for subview in subviews {
            switch subview[TableChartPart.self] {
            case .heading(let measure)?:
                subview.place(at: CGPoint(x: start(measure), y: bounds.minY + laid.heading), anchor: .bottomLeading,
                              proposal: ProposedViewSize(width: laid.column, height: nil))
            case .zero(let measure)?:
                let top = laid.tops.first ?? 0
                subview.place(at: CGPoint(x: across(0, measure), y: bounds.minY + top), anchor: .top,
                              proposal: ProposedViewSize(width: FaceInk.rule, height: laid.size.height - top))
            case .name(let row)?:
                subview.place(at: CGPoint(x: bounds.minX, y: bounds.minY + laid.tops[row] + laid.heights[row] / 2), anchor: .leading,
                              proposal: ProposedViewSize(width: laid.names, height: nil))
            case .bar(let row, let measure, let line, let value)?:
                let zero = across(0, measure), end = across(value, measure)
                subview.place(at: CGPoint(x: min(zero, end), y: middle(row, measure, line)), anchor: .leading,
                              proposal: ProposedViewSize(width: value == 0 ? 0 : max(1, abs(end - zero)), height: laid.line - Self.between))
            case .words(let row, let measure, let line, let value)?:
                let falls = (value ?? 0) < 0
                subview.place(at: CGPoint(x: across(value ?? 0, measure) + (falls ? -Self.near : Self.near), y: middle(row, measure, line)),
                              anchor: falls ? .trailing : .leading, proposal: .unspecified)
            case .target(let row, let measure, let line)?:
                let height = scales[measure].lines == 1 ? laid.heights[row] : laid.line + Self.between
                subview.place(at: CGPoint(x: start(measure), y: middle(row, measure, line)), anchor: .leading,
                              proposal: ProposedViewSize(width: laid.column, height: height))
            case nil: subview.place(at: bounds.origin, proposal: .zero)
            }
        }
    }

    private func laid(_ offered: CGFloat?, _ subviews: Subviews, _ cache: inout [Laid]) -> Laid {
        let offered = offered.flatMap { $0.isFinite ? $0 : nil }
        if let laid = cache.first(where: { $0.offered == offered }) { return laid }
        var natural: CGFloat = 0, line: CGFloat = 0
        var left = scales.map { _ in CGFloat(0) }, right = left
        for subview in subviews {
            switch subview[TableChartPart.self] {
            case .name?: natural = max(natural, subview.sizeThatFits(.unspecified).width.rounded(.up))
            case .words(_, let measure, _, let value)?:
                let size = subview.sizeThatFits(.unspecified), room = size.width.rounded(.up) + Self.near
                line = max(line, size.height)
                if (value ?? 0) < 0 { left[measure] = max(left[measure], room) } else { right[measure] = max(right[measure], room) }
            default: break
            }
        }
        let count = CGFloat(max(1, scales.count)), gaps = Self.gap * count
        let least = zip(left, right).map { $0 + $1 + Self.barLeast }.max() ?? Self.barLeast, across = offered ?? 0
        let names = min(natural, max(Self.namesLeast, min(across * Self.namesShare, across - gaps - least * count)))
        let column = max(least, (across - names - gaps) / count)
        var heading: CGFloat = 0, heights = Array(repeating: CGFloat(0), count: rows)
        for subview in subviews {
            switch subview[TableChartPart.self] {
            case .heading?: heading = max(heading, subview.sizeThatFits(ProposedViewSize(width: column, height: nil)).height)
            case .name(let row)?: heights[row] = subview.sizeThatFits(ProposedViewSize(width: names, height: nil)).height
            default: break
            }
        }
        let lines = CGFloat(scales.map(\.lines).max() ?? 1), bars = lines * line + (lines - 1) * Self.between
        heights = heights.map { max($0, bars) + Self.near * 2 }
        var tops: [CGFloat] = [], reached = heading > 0 ? heading + Self.near : 0
        for height in heights {
            tops.append(reached)
            reached += height
        }
        let laid = Laid(offered: offered, size: CGSize(width: names + gaps + column * count, height: reached), names: names, column: column,
                        heading: heading, line: line, left: left, right: right, tops: tops, heights: heights)
        cache.append(laid)
        return laid
    }
}
