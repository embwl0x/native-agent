import SwiftUI
// Blueprint: | `HeldControlSize.swift` | A native control sized once per text size: its ideal size is measured the first time it is asked at the text size its surroundings carry and answered from then on, and it is placed at that size, so a question from above never reaches the platform control or looks a font up |

struct HeldControlSize<Control: View>: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @ViewBuilder let control: Control

    var body: some View {
        HeldControlLayout(textSize: textSize) { control }
    }
}

private struct HeldControlLayout: Layout {
    struct Held {
        var textSize: DynamicTypeSize
        var size: CGSize
    }

    let textSize: DynamicTypeSize

    func makeCache(subviews: Subviews) -> Held? { nil }

    func updateCache(_ cache: inout Held?, subviews: Subviews) {}

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Held?) -> CGSize {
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
