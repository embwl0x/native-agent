import CoreGraphics
import SwiftUI
// Blueprint: | `FaceGroupCells.swift` | Adaptive inline group layout and width-only marker |

/// Marks a cell drawn unseen only to hold its column's width; a stacked group leaves it out.
struct FaceUnseenCell: LayoutValueKey {
    static let defaultValue = false
}

struct FaceGroupCells: Layout {
    let spacing: CGFloat
    let lineSpacing: CGFloat

    private func across(_ sizes: [CGSize]) -> CGFloat {
        sizes.map(\.width).reduce(0, +) + spacing * CGFloat(max(0, sizes.count - 1))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let wide = across(sizes)
        if proposal.width.map({ wide <= $0 + 0.5 }) ?? true { return CGSize(width: wide, height: sizes.map(\.height).max() ?? 0) }
        let seen = zip(subviews, sizes).filter { !$0.0[FaceUnseenCell.self] }.map(\.1)
        return CGSize(width: seen.map(\.width).max() ?? 0,
                      height: seen.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(0, seen.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        if across(sizes) <= bounds.width + 0.5 {
            var x = bounds.minX
            for (subview, size) in zip(subviews, sizes) {
                subview.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
        } else {
            var y = bounds.minY
            for (subview, size) in zip(subviews, sizes) {
                if subview[FaceUnseenCell.self] {
                    subview.place(at: bounds.origin, proposal: .zero)
                    continue
                }
                subview.place(at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(size))
                y += size.height + lineSpacing
            }
        }
    }
}
