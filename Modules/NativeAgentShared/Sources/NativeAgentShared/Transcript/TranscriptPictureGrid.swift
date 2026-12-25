import SwiftUI
// Blueprint: | `TranscriptPictureGrid.swift` | Pictures at one point in a message, in reading order at the width of the conversation, with their places held while the originals arrive |

public struct TranscriptPictureGrid: Layout {
    private let gap = NativeAgentSpacing.xs

    public init() {}

    private func fit(_ proposed: CGFloat?, count: Int) -> (columns: Int, side: CGFloat, size: CGSize) {
        guard count > 0 else { return (1, 0, .zero) }
        let width = max(0, proposed ?? NativeAgentSpacing.chatRoomWidth)
        let across = Int((Double(count) * 2).squareRoot())
        let room = min(CGFloat(across), (width + gap) / (88 + gap))
        let columns = max(1, Int(room))
        let rows = (count + columns - 1) / columns
        let side = max(0, min(240, (width + gap) / CGFloat(columns) - gap))
        return (columns, side, CGSize(width: CGFloat(columns) * (side + gap) - gap, height: CGFloat(rows) * (side + gap) - gap))
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        fit(proposal.width, count: subviews.count).size
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (columns, side, _) = fit(bounds.width, count: subviews.count)
        for (index, view) in subviews.enumerated() {
            let x = bounds.minX + CGFloat(index % columns) * (side + gap) + side / 2
            let y = bounds.minY + CGFloat(index / columns) * (side + gap) + side / 2
            view.place(at: CGPoint(x: x, y: y), anchor: .center, proposal: ProposedViewSize(width: side, height: side))
        }
    }
}
