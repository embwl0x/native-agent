import AppKit
import SwiftUI
// Blueprint: | `HeldControlSize.swift` | A native control sized once per text size: its ideal size is measured the first time it is asked and answered from then on, and it is placed at that size, so a question from above never reaches the platform control |

struct HeldControlSize: Layout {
    struct Held {
        var textSize: CGFloat
        var size: CGSize
    }

    func makeCache(subviews: Subviews) -> Held? { nil }

    func updateCache(_ cache: inout Held?, subviews: Subviews) {}

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Held?) -> CGSize {
        let textSize = NSFont.preferredFont(forTextStyle: .body).pointSize
        if let held = cache, held.textSize == textSize { return held.size }
        var widest: CGFloat = 0, tallest: CGFloat = 0
        for subview in subviews {
            let fit = subview.sizeThatFits(.unspecified)
            widest = max(widest, fit.width)
            tallest = max(tallest, fit.height)
        }
        let size = CGSize(width: widest, height: tallest)
        cache = Held(textSize: textSize, size: size)
        return size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Held?) {
        for subview in subviews { subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size)) }
    }
}
