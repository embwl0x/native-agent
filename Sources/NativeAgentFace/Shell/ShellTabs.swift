import SwiftUI
import NativeAgentShared

// Blueprint: | `ShellTabs.swift` | Shell page/tab components: `ShellTabs`, words with a "here" bar under the chosen one that travels on a spring, one keyboard stop whose arrows move the choice, a tab group to VoiceOver, scrolling sideways (keeping the choice in view) when the words outgrow their column; tabbed page layout (a tab once opened stays mounted and reads only while it is in front) and the dissolve a page's scrolling content fades by at its top (its foot fades into the ask bar, `ShellPageSpace`; the gap held as the scroll content's own margin so a list and a stack both keep it; a hard edge under Reduce Transparency) |

struct ShellTabs<Key: Hashable>: View {
    let tabs: [ShellTab<Key>]
    @Binding var selection: Key
    var label = "Sections"
    var reach: ((Key, Bool) -> Void)? = nil
    @Namespace private var bar
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ViewThatFits(in: .horizontal) {
            words(barID: "shell.tabs.bar")
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) { words(barID: "shell.tabs.bar.scrolling") }
                    .onAppear { reveal(selection, in: proxy, animated: false) }
                    .onChange(of: selection) { _, key in reveal(key, in: proxy, animated: true) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusable(interactions: .activate)
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { step(-1) }
        .onKeyPress(.rightArrow) { step(1) }
        .accessibilityRepresentation {
            Picker(label, selection: choice) {
                ForEach(tabs) { tab in
                    if let identifier = tab.identifier {
                        spoken(tab).accessibilityIdentifier(identifier).tag(tab.key)
                    } else {
                        spoken(tab).tag(tab.key)
                    }
                }
            }
            .pickerStyle(.segmented)
        }
    }

    private func words(barID: String) -> some View {
        HStack(spacing: NativeAgentSpacing.lg) {
            ForEach(tabs) { tab in
                ShellTabWord(tab: tab, isSelected: tab.key == selection, bar: bar, barID: barID,
                             reach: { near in reach?(tab.key, near) }) { choose(tab.key) }
                    .id(tab.key)
            }
        }
        .fixedSize()
        .padding(NativeAgentSpacing.xs)
        .shellFocusRing(RoundedRectangle(cornerRadius: ShellRadius.inline, style: .continuous), focused: focused)
        .padding(-NativeAgentSpacing.xs)
        .animation(Animation.respecting(NativeAgentMotion.spring, reduceMotion: reduceMotion), value: selection)
    }

    private var choice: Binding<Key> {
        Binding(get: { selection }, set: { choose($0) })
    }

    private func spoken(_ tab: ShellTab<Key>) -> Text {
        Text(tab.title).accessibilityLabel(tab.needsYou ? "\(tab.title), waiting for you" : tab.title)
    }

    private func choose(_ key: Key) {
        guard key != selection else { return }
        selection = key
    }

    private func step(_ offset: Int) -> KeyPress.Result {
        guard let index = tabs.firstIndex(where: { $0.key == selection }) else { return .ignored }
        let next = index + offset
        if tabs.indices.contains(next) { choose(tabs[next].key) }
        return .handled
    }

    private func reveal(_ key: Key, in proxy: ScrollViewProxy, animated: Bool) {
        withAnimation(animated ? Animation.respecting(NativeAgentMotion.quickCurve, reduceMotion: reduceMotion) : nil) {
            proxy.scrollTo(key, anchor: animated ? .center : nil)
        }
    }
}

private struct ShellTabWord<Key: Hashable>: View {
    let tab: ShellTab<Key>
    let isSelected: Bool
    let bar: Namespace.ID
    let barID: String
    let reach: (Bool) -> Void
    let choose: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: NativeAgentSpacing.xs) {
            Text(tab.title)
                .font(ShellType.labelMedium)
                .foregroundStyle(isSelected || hovering ? ShellInk.text : ShellInk.quiet)
                .lineLimit(1)
                .animation(Animation.respecting(NativeAgentMotion.quick, reduceMotion: reduceMotion), value: hovering)
            if tab.needsYou { NeedsYouDot() }
        }
        .padding(.bottom, NativeAgentSpacing.xs + NativeAgentShellLayout.barWidth)
        .overlay(alignment: .bottom) {
            if isSelected {
                Capsule(style: .continuous)
                    .fill(ShellInk.text)
                    .frame(height: NativeAgentShellLayout.barWidth)
                    .matchedGeometryEffect(id: barID, in: bar)
                    .transition(.opacity)
            }
        }
        .frame(minHeight: NativeAgentShellLayout.controlHeight, alignment: .bottom)
        .contentShape(Rectangle())
        .onTapGesture(perform: choose)
        .onHover { hovering = $0; reach($0) }
        .onDisappear { hovering = false; reach(false) }
    }
}

struct ShellTabbedPage<Key: Hashable, Content: View>: View {
    let title: String
    let tabs: [ShellTab<Key>]
    @Binding var selection: Key
    @ViewBuilder let content: (Key) -> Content
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @Environment(\.quietRailTab) private var quietRailTab
    @State private var opened: Set<Key> = []

    var body: some View {
        let shown = quietOffscreenRead
            ? (tabs.first { ($0.key as? String) == quietRailTab } ?? tabs.first)?.key ?? selection
            : selection
        VStack(alignment: .leading, spacing: 0) {
            ShellTabs(tabs: tabs, selection: quietOffscreenRead ? .constant(shown) : $selection)
                .padding(.top, NativeAgentSpacing.md)
                .pageColumn()
            ZStack(alignment: .topLeading) {
                ForEach(tabs.filter { $0.key == shown || opened.contains($0.key) }) { tab in
                    let front = tab.key == shown
                    content(tab.key)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background(ShellPageFocusRelease(shown: front))
                        .faceStage(\.facePageStage, shown: front)
                        .animation(front ? NativeAgentMotion.crossfade : nil) { $0.opacity(front ? 1 : 0) }
                        .allowsHitTesting(front)
                        .accessibilityHidden(!front)
                        .accessibilityElement(children: front ? .contain : .ignore)
                }
            }
            .animation(nil, value: shown)
            .onChange(of: shown, initial: true) { opened.insert($1) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .scrollContentBackground(.hidden)
        .tint(NativeAgentShell.text)
        .navigationTitle(title)
        .navigationBarBackButtonHidden(true)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    }
}

private let aliveTopClearBand = NativeAgentSpacing.sm

private struct AliveDissolve: ViewModifier {
    let gap: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        content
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
    func aliveTopDissolve(gap: CGFloat = NativeAgentSpacing.pageInset) -> some View {
        safeAreaPadding(.top, gap).modifier(AliveDissolve(gap: gap))
    }

    func aliveScrollDissolve(gap: CGFloat) -> some View {
        contentMargins(.top, gap, for: .scrollContent).modifier(AliveDissolve(gap: gap))
    }
}
