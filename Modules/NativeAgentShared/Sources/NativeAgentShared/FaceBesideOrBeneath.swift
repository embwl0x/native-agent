import CoreGraphics
import SwiftUI
// Blueprint: | `FaceBesideOrBeneath.swift` | Placement of a row title beside or above its inline group |

/// A row's title and its inline group, placed by what fits: the group beside the title at the trailing edge when both fit the width
/// offered, beneath the title otherwise. One set of views is measured and placed (where `ViewThatFits` would keep a live copy of every
/// switch per arrangement, each with its own confirmation and the same focus value), so every control keeps one identity and one state.
struct FaceBesideOrBeneath: Layout {
    let spacing: CGFloat
    let lineSpacing: CGFloat

    private func beside(_ width: CGFloat?, _ subviews: Subviews) -> Bool {
        guard subviews.count == 2, let width else { return true }
        return subviews[0].sizeThatFits(.unspecified).width + spacing + subviews[1].sizeThatFits(.unspecified).width <= width + 0.5
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return subviews.first?.sizeThatFits(proposal) ?? .zero }
        let lead = subviews[0], trail = subviews[1]
        if beside(proposal.width, subviews) {
            let trailSize = trail.sizeThatFits(.unspecified)
            let leadSize = lead.sizeThatFits(ProposedViewSize(width: proposal.width.map { max(0, $0 - spacing - trailSize.width) }, height: nil))
            return CGSize(width: proposal.width ?? leadSize.width + spacing + trailSize.width, height: max(leadSize.height, trailSize.height))
        }
        let column = ProposedViewSize(width: proposal.width, height: nil)
        let leadSize = lead.sizeThatFits(column), trailSize = trail.sizeThatFits(column)
        return CGSize(width: proposal.width ?? max(leadSize.width, trailSize.width), height: leadSize.height + lineSpacing + trailSize.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else {
            subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
            return
        }
        let lead = subviews[0], trail = subviews[1]
        if beside(bounds.width, subviews) {
            let trailSize = trail.sizeThatFits(.unspecified)
            lead.place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                       proposal: ProposedViewSize(width: max(0, bounds.width - spacing - trailSize.width), height: bounds.height))
            trail.place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: ProposedViewSize(trailSize))
        } else {
            let column = ProposedViewSize(width: bounds.width, height: nil)
            let leadSize = lead.sizeThatFits(column)
            lead.place(at: bounds.origin, proposal: column)
            trail.place(at: CGPoint(x: bounds.minX, y: bounds.minY + leadSize.height + lineSpacing), proposal: column)
        }
    }
}
