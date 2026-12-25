import SwiftUI
// Blueprint: | `TranscriptTableLayout.swift` | Rows and columns of a transcript table: every column as wide as its cells ask up to a comfortable width, spare width shared out, a rule under each row; the row order never changes a width |

struct TranscriptTableLayout: Layout {
    let columns: Int
    let spacing: CGFloat
    let comfortable: CGFloat

    struct Measure {
        var natural: [CGFloat]
        var width: CGFloat?
        var columns: [CGFloat] = []
        var heights: [CGFloat] = []
        var rule: CGFloat = 1
    }

    private func rows(_ subviews: Subviews) -> Int { columns > 0 ? (subviews.count + 1) / (columns + 1) : 0 }

    func makeCache(subviews: Subviews) -> Measure {
        var natural = [CGFloat](repeating: 0, count: columns)
        for index in 0..<(rows(subviews) * columns) {
            natural[index % columns] = max(natural[index % columns], subviews[index].sizeThatFits(.unspecified).width.rounded(.up))
        }
        return Measure(natural: natural)
    }

    private func fit(_ width: CGFloat?, subviews: Subviews, _ measure: inout Measure) {
        let base = measure.natural.map { min($0, comfortable) }
        let least = base.reduce(0, +) + spacing * CGFloat(max(0, columns - 1))
        let total = max(least, width.flatMap { $0.isFinite ? $0 : nil } ?? least)
        guard measure.width != total else { return }
        let spare = total - least
        let wants = zip(measure.natural, base).map { $0 - $1 }
        let wanted = wants.reduce(0, +), asked = measure.natural.reduce(0, +)
        measure.columns = base.indices.map { column in
            if spare < wanted { return base[column] + wants[column] * spare / wanted }
            return measure.natural[column] + (asked > 0 ? (spare - wanted) * measure.natural[column] / asked : 0)
        }
        measure.width = total
        let count = rows(subviews)
        measure.heights = (0..<count).map { row in
            (0..<columns).map { column in
                subviews[row * columns + column].sizeThatFits(ProposedViewSize(width: measure.columns[column], height: nil)).height
            }.max() ?? 0
        }
        measure.rule = count > 1 ? subviews[count * columns].sizeThatFits(ProposedViewSize(width: total, height: nil)).height : 0
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Measure) -> CGSize {
        fit(proposal.width, subviews: subviews, &cache)
        return CGSize(width: cache.width ?? 0, height: cache.heights.reduce(0, +) + cache.rule * CGFloat(max(0, cache.heights.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Measure) {
        fit(bounds.width, subviews: subviews, &cache)
        var y = bounds.minY
        for row in cache.heights.indices {
            var x = bounds.minX
            for column in 0..<columns {
                subviews[row * columns + column].place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                    proposal: ProposedViewSize(width: cache.columns[column], height: cache.heights[row]))
                x += cache.columns[column] + spacing
            }
            y += cache.heights[row]
            guard row + 1 < cache.heights.count else { continue }
            subviews[cache.heights.count * columns + row].place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading,
                proposal: ProposedViewSize(width: bounds.width, height: cache.rule))
            y += cache.rule
        }
    }
}
