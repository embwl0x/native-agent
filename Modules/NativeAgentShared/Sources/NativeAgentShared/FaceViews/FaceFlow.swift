import CoreGraphics
import SwiftUI
// Blueprint: | `FaceFlow.swift` | Wrapping layout for controls and actions with explicit line starts |

struct FaceFlowLine: LayoutValueKey {
    static let defaultValue = false
}

struct FaceFlow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let lineProposal = width.isFinite ? ProposedViewSize(width: width, height: nil) : .unspecified
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let full = view[FaceFlowLine.self]
            let size = full ? view.sizeThatFits(lineProposal) : Self.size(of: view, within: width)
            if x > 0, full || x + size.width > width { y += line + spacing; x = 0; line = 0 }
            if full {
                y += size.height + spacing; widest = max(widest, size.width); x = 0; line = 0
            } else {
                x += size.width + spacing; line = max(line, size.height); widest = max(widest, x - spacing)
            }
        }
        let total = line > 0 ? y + line : max(0, y - spacing)
        return CGSize(width: min(widest, width), height: total)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for view in subviews {
            let full = view[FaceFlowLine.self]
            let size = full ? view.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)) : Self.size(of: view, within: bounds.width)
            if x > bounds.minX, full || x + size.width > bounds.maxX { y += line + spacing; x = bounds.minX; line = 0 }
            if full {
                view.place(at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(width: bounds.width, height: size.height))
                y += size.height + spacing; x = bounds.minX; line = 0
            } else {
                view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing; line = max(line, size.height)
            }
        }
    }

    private static func size(of view: LayoutSubview, within width: CGFloat) -> CGSize {
        let ideal = view.sizeThatFits(.unspecified)
        return ideal.width <= width ? ideal : view.sizeThatFits(ProposedViewSize(width: width, height: nil))
    }
}
