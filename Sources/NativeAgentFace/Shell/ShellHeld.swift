import CoreGraphics
import SwiftUI
// Blueprint: | `ShellHeld.swift` | `ShellHeld`: what a window keeps mounted and covered (the chat, a page it has shown) held at the size it last showed at, so sizing the window lays out only what is seen; it takes the room it is given again as it is shown |

struct ShellHeld<Content: View>: View {
    let shown: Bool
    private let content: Content
    @State private var size = ShellHeldSize()

    init(shown: Bool, @ViewBuilder content: () -> Content) {
        self.shown = shown
        self.content = content()
    }

    var body: some View {
        ShellHeldLayout(shown: shown, held: size.held) {
            content.onGeometryChange(for: CGSize.self) { $0.size } action: { [size] now in size.held = now }
        }
    }
}

@MainActor private final class ShellHeldSize {
    var held: CGSize?
}

private struct ShellHeldLayout: Layout {
    let shown: Bool
    let held: CGSize?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil }, height = proposal.height.flatMap { $0.isFinite ? $0 : nil }
        if let width, let height { return CGSize(width: width, height: height) }
        if shown, let content = subviews.first { return content.sizeThatFits(proposal) }
        return CGSize(width: width ?? 0, height: height ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(shown ? bounds.size : held ?? bounds.size))
    }
}
