import CoreGraphics
import SwiftUI
// Blueprint: | `FaceColumns.swift` | Grouping, spans and measurement for sections drawn beside one another |

struct FaceColumnRun: Identifiable {
    let id: String
    let sections: [FaceDrawn]
    var folds = false

    static func runs(_ sections: [FaceDrawn], foldsTogether: Bool = false) -> [FaceColumnRun] {
        var groups: [(sections: [FaceDrawn], folds: Bool)] = []
        for drawn in sections {
            let section = drawn.section
            let folds = foldsTogether && section.beside == nil && section.folded == true
            if let beside = section.beside, drawn.open, var last = groups.popLast() {
                if last.sections.last?.section.beside == beside { last.sections.append(drawn); groups.append(last) }
                else { groups.append(last); groups.append(([drawn], false)) }
            } else if folds, var last = groups.popLast() {
                if last.folds { last.sections.append(drawn); groups.append(last) }
                else { groups.append(last); groups.append(([drawn], true)) }
            } else { groups.append(([drawn], folds)) }
        }
        return groups.compactMap { group in group.sections.first.map { FaceColumnRun(id: $0.id, sections: group.sections, folds: group.folds) } }
    }
}

struct FaceSpan: LayoutValueKey {
    static let defaultValue = 1
}

struct FaceColumns: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat? = nil
    var columns: Int? = nil
    static let readable: CGFloat = 260
    static let narrowest: CGFloat = 220

    struct Cache {
        var width: CGFloat?
        var frames: [CGRect] = []
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        guard let width = proposal.width, width.isFinite else {
            let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
            if let columns, columns > 1 {
                let whole = (sizes.map(\.width).max() ?? 0) * CGFloat(columns) + spacing * CGFloat(columns - 1)
                return CGSize(width: whole, height: frames(whole, subviews, &cache).map(\.maxY).max() ?? 0)
            }
            let gaps = (lineSpacing ?? spacing) * CGFloat(max(0, sizes.count - 1))
            return CGSize(width: sizes.map(\.width).max() ?? 0, height: sizes.map(\.height).reduce(0, +) + gaps)
        }
        return CGSize(width: width, height: frames(width, subviews, &cache).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        for (view, frame) in zip(subviews, frames(bounds.width, subviews, &cache)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), anchor: .topLeading,
                       proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }

    private func frames(_ width: CGFloat, _ subviews: Subviews, _ cache: inout Cache) -> [CGRect] {
        if cache.width == width { return cache.frames }
        let measured = frames(width, subviews)
        cache = Cache(width: width, frames: measured)
        return measured
    }

    private static func shape(_ width: CGFloat, spacing: CGFloat, columns: Int?, count: Int) -> (across: Int, column: CGFloat) {
        let across: Int
        if let columns {
            across = width.isFinite && width >= CGFloat(columns) * narrowest ? max(1, columns) : 1
        } else {
            let room = width.isFinite ? ((width + spacing) / (readable + spacing)).rounded(.down) : 1
            across = Int(min(CGFloat(max(1, count)), max(1, room)))
        }
        return (across, max(0, (width - spacing * CGFloat(across - 1)) / CGFloat(across)))
    }

    static func width(of span: Int = 1, in width: CGFloat, spacing: CGFloat, columns: Int? = nil, count: Int = 1) -> CGFloat {
        guard width > 0 else { return 0 }
        let fit = shape(width, spacing: spacing, columns: columns, count: count)
        let wide = CGFloat(min(max(1, span), fit.across))
        return fit.column * wide + spacing * (wide - 1)
    }

    private func frames(_ width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        let (across, column) = Self.shape(width, spacing: spacing, columns: columns, count: subviews.count)
        var frames: [CGRect] = []
        var y: CGFloat = 0, tallest: CGFloat = 0, place = 0, row = 0
        for view in subviews {
            let span = min(max(1, view[FaceSpan.self]), across)
            if place > 0, place + span > across { level(&frames, from: row, to: tallest); row = frames.count; y += tallest + (lineSpacing ?? spacing); tallest = 0; place = 0 }
            let wide = column * CGFloat(span) + spacing * CGFloat(span - 1)
            let height = view.sizeThatFits(ProposedViewSize(width: wide, height: nil)).height
            frames.append(CGRect(x: CGFloat(place) * (column + spacing), y: y, width: wide, height: height))
            tallest = max(tallest, height)
            place += span
        }
        level(&frames, from: row, to: tallest)
        return frames
    }

    private func level(_ frames: inout [CGRect], from row: Int, to height: CGFloat) {
        for index in row..<frames.count { frames[index].size.height = height }
    }
}
