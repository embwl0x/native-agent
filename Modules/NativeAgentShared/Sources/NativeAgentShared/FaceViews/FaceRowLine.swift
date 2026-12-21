import CoreGraphics
import SwiftUI
// Blueprint: | `FaceRowLine.swift` | A row's line laid out in one pass the way a stack with fixed spacing lays it out when one part fills: every other part, in order, is offered an equal share of the room still left and keeps what it takes, and the filling part (the first, or the last when `fillsLast`) takes the rest; each part is measured once per proposal and placed with the very proposal it was measured with, its offers and sizes held until the parts change, so a row never measures a part at nothing and at infinity to rank it and a nested line is never fitted again to be placed; centred across, or top-aligned when `top` |

struct FaceRowLine: Layout {
    let spacing: CGFloat
    var fillsLast = false
    var top = false

    struct Cache {
        var proposal: ProposedViewSize?
        var offers: [ProposedViewSize] = []
        var sizes: [CGSize] = []
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let sizes = measured(proposal, subviews, &cache).sizes
        let width = sizes.map(\.width).reduce(0, +) + spacing * CGFloat(max(0, sizes.count - 1))
        return CGSize(width: width, height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let fit = measured(proposal, subviews, &cache)
        var x = bounds.minX
        for (index, view) in subviews.enumerated() {
            let size = fit.sizes[index]
            let y = top ? bounds.minY : bounds.midY - size.height / 2
            view.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: fit.offers[index])
            x += size.width + spacing
        }
    }

    private func measured(_ proposal: ProposedViewSize, _ subviews: Subviews, _ cache: inout Cache) -> Cache {
        if cache.proposal == proposal, cache.sizes.count == subviews.count { return cache }
        cache = fitted(proposal, subviews)
        return cache
    }

    private func fitted(_ proposal: ProposedViewSize, _ subviews: Subviews) -> Cache {
        guard !subviews.isEmpty else { return Cache(proposal: proposal) }
        guard let width = proposal.width else {
            let offer = ProposedViewSize(width: nil, height: proposal.height)
            return Cache(proposal: proposal, offers: Array(repeating: offer, count: subviews.count),
                         sizes: subviews.map { $0.sizeThatFits(offer) })
        }
        let fill = fillsLast ? subviews.count - 1 : 0
        var offers = Array(repeating: ProposedViewSize.zero, count: subviews.count)
        var sizes = Array(repeating: CGSize.zero, count: subviews.count)
        var room = max(0, width - spacing * CGFloat(subviews.count - 1))
        var left = subviews.count
        for index in subviews.indices where index != fill {
            let offer = ProposedViewSize(width: room / CGFloat(left), height: proposal.height)
            offers[index] = offer
            sizes[index] = subviews[index].sizeThatFits(offer)
            room = max(0, room - sizes[index].width)
            left -= 1
        }
        offers[fill] = ProposedViewSize(width: room, height: proposal.height)
        sizes[fill] = subviews[fill].sizeThatFits(offers[fill])
        return Cache(proposal: proposal, offers: offers, sizes: sizes)
    }
}
