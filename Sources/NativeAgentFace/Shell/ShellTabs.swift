import AppKit
import SwiftUI
import NativeAgentShared

// Blueprint: | `ShellTabs.swift` | Shell page/tab components: shared scroll gutter and tabbed page layout |

extension View {
    func pageScrollColumn() -> some View {
        modifier(PageScrollColumn())
    }
}

@MainActor @Observable
final class ShellScrollGutter {
    static let shared = ShellScrollGutter()
    private(set) var width: CGFloat = ShellScrollGutter.current()
    @ObservationIgnored private var observer: NSObjectProtocol?

    private init() {
        observer = NotificationCenter.default.addObserver(
            forName: NSScroller.preferredScrollerStyleDidChangeNotification,
            object: nil, queue: .main
        ) { _ in
            Task { @MainActor in ShellScrollGutter.shared.width = ShellScrollGutter.current() }
        }
    }

    private static func current() -> CGFloat {
        NSScroller.preferredScrollerStyle == .legacy
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
            : 0
    }
}

private struct PageScrollColumn: ViewModifier {
    func body(content: Content) -> some View {
        content.contentMargins(.trailing, ShellScrollGutter.shared.width, for: .scrollContent)
    }
}

struct ShellTabs<Key: Hashable>: View {
    let tabs: [ShellTab<Key>]
    @Binding var selection: Key

    var body: some View {
        HStack(spacing: 0) {
            Picker("Sections", selection: $selection) {
                ForEach(tabs) { tab in
                    if let identifier = tab.identifier {
                        word(tab).accessibilityIdentifier(identifier).tag(tab.key)
                    } else {
                        word(tab).tag(tab.key)
                    }
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Spacer(minLength: 0)
        }
        .accessibilityLabel("Sections")
    }

    private func word(_ tab: ShellTab<Key>) -> Text {
        guard tab.needsYou else { return Text(tab.title) }
        return Text("\(tab.title) \(Text("●").foregroundStyle(NativeAgentShell.needsYou))")
            .accessibilityLabel("\(tab.title), waiting for you")
    }
}

struct ShellTabbedPage<Key: Hashable, Content: View>: View {
    let title: String
    let tabs: [ShellTab<Key>]
    @Binding var selection: Key
    @ViewBuilder let content: (Key) -> Content
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @Environment(\.quietRailTab) private var quietRailTab

    var body: some View {
        let shown = quietOffscreenRead
            ? (tabs.first { ($0.key as? String) == quietRailTab } ?? tabs.first)?.key ?? selection
            : selection
        VStack(alignment: .leading, spacing: 0) {
            ShellTabs(tabs: tabs, selection: quietOffscreenRead ? .constant(shown) : $selection)
                .padding(.top, NativeAgentSpacing.md)
                .padding(.horizontal, NativeAgentSpacing.pageInset)
                .frame(maxWidth: TodayMetrics.contentWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
            content(shown)
                .id(shown)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .scrollContentBackground(.hidden)
        .tint(NativeAgentShell.text)
        .navigationTitle(title)
        .navigationBarBackButtonHidden(true)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    }
}

private let aliveTopClearBand: CGFloat = 8

private struct AliveTopDissolve: ViewModifier {
    let gap: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        content.safeAreaPadding(.top, gap)
            .mask(alignment: .top) {
                VStack(spacing: 0) {
                    Color.clear
                        .frame(height: reduceTransparency ? gap : aliveTopClearBand)
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: reduceTransparency ? 0 : gap - aliveTopClearBand)
                    Color.black
                }
                .ignoresSafeArea(edges: .bottom)
            }
    }
}

extension View {
    func aliveTopDissolve(gap: CGFloat = 20) -> some View {
        modifier(AliveTopDissolve(gap: gap))
    }
}
