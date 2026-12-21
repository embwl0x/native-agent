import SwiftUI
// Blueprint: | `ShellRoom.swift` | A region that takes the room it is given: a size offered from above is answered here without measuring what is inside; only a question with no size offered asks the content, and it has no alignment of its own, so none is found by measuring what is inside |

struct ShellRoom: Layout {
    var anchor: UnitPoint = .center

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        if let width = proposal.width, let height = proposal.height { return CGSize(width: width, height: height) }
        var widest: CGFloat = 0, tallest: CGFloat = 0
        for subview in subviews {
            let fit = subview.sizeThatFits(proposal)
            widest = max(widest, fit.width)
            tallest = max(tallest, fit.height)
        }
        return CGSize(width: proposal.width ?? widest, height: proposal.height ?? tallest)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let point = CGPoint(x: bounds.minX + bounds.width * anchor.x, y: bounds.minY + bounds.height * anchor.y)
        for subview in subviews { subview.place(at: point, anchor: anchor, proposal: ProposedViewSize(bounds.size)) }
    }

    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
                           cache: inout ()) -> CGFloat? { nil }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
                           cache: inout ()) -> CGFloat? { nil }
}
