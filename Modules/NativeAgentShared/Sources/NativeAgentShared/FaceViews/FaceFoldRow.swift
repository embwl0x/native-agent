import SwiftUI
// Blueprint: | `FaceFoldRow.swift` | `FaceFoldRow`: the one fold row every folded section and any page's own fold draw: its title in the door's row title type at the row's height and insets, a chevron that turns as it opens, the door's hover wash outside a list, the toggle on a snappy spring (none under Reduce Motion), and its state spoken as open or folded; the card around it is the caller's |

public struct FaceFoldRow: View {
    private let title: String
    private let open: Bool
    private let toggle: () -> Void
    @Environment(\.faceStyle) private var style
    @Environment(\.faceListWidth) private var listWidth
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    public init(title: String, open: Bool, toggle: @escaping () -> Void) {
        self.title = title
        self.open = open
        self.toggle = toggle
    }

    public var body: some View {
        let inList = listWidth != nil
        Button {
            withAnimation(Animation.respecting(.snappy, reduceMotion: reduceMotion)) { toggle() }
        } label: {
            HStack(spacing: NativeAgentSpacing.sm) {
                Text(title).font(style.title).foregroundStyle(.primary)
                Spacer(minLength: NativeAgentSpacing.sm)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(open ? 90 : 0))
            }
            .frame(minHeight: max(0, style.minimumHeight - style.insets.top - style.insets.bottom))
            .padding(inList ? EdgeInsets() : style.insets)
            .background {
                (!inList && hovering ? style.elevation : Color.clear)
                    .animation(Animation.respecting(.faceHover, reduceMotion: reduceMotion), value: hovering)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .onDisappear { hovering = false }
        .accessibilityValue(open ? "Open" : "Folded")
    }
}
