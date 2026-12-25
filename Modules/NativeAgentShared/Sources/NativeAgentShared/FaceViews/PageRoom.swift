import SwiftUI
// Blueprint: | `PageRoom.swift` | A page's column stands in the middle of its page, whatever width a scroll bar takes from the scroll view: `pageRoom()` on the scroll view says how wide the page is, `inPageRoom()` lays a column out at that width from the page's leading edge, so a title, the rows that scroll under it and the bar at the foot share both edges, and nothing moves sideways when the bar comes or goes |

public extension View {
    func pageRoom() -> some View { modifier(PageRoom()) }
    func inPageRoom() -> some View { modifier(InPageRoom()) }
}

private struct PageRoom: ViewModifier {
    @State private var width: CGFloat?

    func body(content: Content) -> some View {
        content.environment(\.pageRoom, width)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

private struct InPageRoom: ViewModifier {
    @Environment(\.pageRoom) private var width

    func body(content: Content) -> some View {
        content.frame(width: width).frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }
}

private extension EnvironmentValues {
    @Entry var pageRoom: CGFloat? = nil
}
