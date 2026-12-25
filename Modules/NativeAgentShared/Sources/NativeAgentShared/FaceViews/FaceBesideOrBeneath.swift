import CoreGraphics
import SwiftUI
// Blueprint: | `FaceBesideOrBeneath.swift` | Placement of a row title beside or above its inline group or its choice: each part's own width measured once, its plan for a proposed width (beside or beneath, each part's offer and size) made once and held until the parts change, and each part placed by the plan of the proposal it is placed with, so the offer it was measured with |

struct FaceBesideOrBeneath: Layout {
    let spacing: CGFloat
    let lineSpacing: CGFloat

    struct Plan {
        let beside: Bool
        let offers: [ProposedViewSize]
        let sizes: [CGSize]
    }

    struct Cache {
        var ideal: [CGSize]?
        var planned: (width: CGFloat?, plan: Plan)?
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    private func idealSizes(_ subviews: Subviews, _ cache: inout Cache) -> [CGSize] {
        if let held = cache.ideal, held.count == subviews.count { return held }
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        cache.ideal = sizes
        return sizes
    }

    private func arranged(_ width: CGFloat?, _ subviews: Subviews, _ cache: inout Cache) -> Plan {
        if let planned = cache.planned, planned.width == width, planned.plan.sizes.count == subviews.count { return planned.plan }
        let ideal = idealSizes(subviews, &cache)
        let plan: Plan
        if let width, ideal[0].width + spacing + ideal[1].width > width + 0.5 {
            let column = ProposedViewSize(width: width, height: nil)
            plan = Plan(beside: false, offers: [column, column], sizes: [subviews[0].sizeThatFits(column), subviews[1].sizeThatFits(column)])
        } else if let width {
            let lead = ProposedViewSize(width: max(0, width - spacing - ideal[1].width), height: nil)
            plan = Plan(beside: true, offers: [lead, .unspecified], sizes: [subviews[0].sizeThatFits(lead), ideal[1]])
        } else {
            plan = Plan(beside: true, offers: [.unspecified, .unspecified], sizes: ideal)
        }
        cache.planned = (width, plan)
        return plan
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        guard subviews.count == 2 else { return subviews.first?.sizeThatFits(proposal) ?? .zero }
        let plan = arranged(proposal.width, subviews, &cache)
        let lead = plan.sizes[0], trail = plan.sizes[1]
        if plan.beside {
            return CGSize(width: proposal.width ?? lead.width + spacing + trail.width, height: max(lead.height, trail.height))
        }
        return CGSize(width: proposal.width ?? max(lead.width, trail.width), height: lead.height + lineSpacing + trail.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        guard subviews.count == 2 else {
            subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
            return
        }
        let plan = arranged(proposal.width, subviews, &cache)
        if plan.beside {
            subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: plan.offers[0])
            subviews[1].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: plan.offers[1])
        } else {
            subviews[0].place(at: bounds.origin, proposal: plan.offers[0])
            subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + plan.sizes[0].height + lineSpacing), proposal: plan.offers[1])
        }
    }
}
