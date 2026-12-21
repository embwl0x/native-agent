import SwiftUI
import UIKit
import NativeAgentShared
// Blueprint: | `AlivePage.swift` | The one header law (a tab's root: one row pinned at the top, its title, its line beside it when it fits and under it when not, its controls trailing, the sync notice under it, the list starting a small step below; a pushed page: its title in the list under the navigation bar, the sync notice pinned under the bar), the native list page, its list environment, the shared faces' insets, inks (a failure in the trouble ink) and answer fill, and scroll-edge fades |


private struct AliveInListKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var aliveInList: Bool {
        get { self[AliveInListKey.self] }
        set { self[AliveInListKey.self] = newValue }
    }
}

enum AlivePageStyle { case root, pushed }

struct AlivePageHeader<Trailing: View>: View {
    let title: String
    var line: String?
    var dot: AliveStatusDot.State?
    var style: AlivePageStyle
    var showsStatus: Bool
    let trailing: Trailing
    @ScaledMetric(relativeTo: .title2) private var rootSize: CGFloat = 22
    @ScaledMetric(relativeTo: .title) private var pushedSize: CGFloat = 28
    private let dotLead: CGFloat = AliveMetrics.dot + NativeAgentSpacing.sm

    init(title: String, line: String? = nil, dot: AliveStatusDot.State? = nil, style: AlivePageStyle = .root,
         showsStatus: Bool = false, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.line = line
        self.dot = dot
        self.style = style
        self.showsStatus = showsStatus
        self.trailing = trailing()
    }

    var body: some View {
        if style == .root {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: NativeAgentSpacing.sm) {
                    if let dot { AliveStatusDot(state: dot) }
                    titleText
                    statusLine.lineLimit(1)
                    Spacer(minLength: NativeAgentSpacing.sm)
                    trailing
                }
                .frame(minHeight: AliveMetrics.titleRow)
                stacked
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            stacked
        }
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .center, spacing: NativeAgentSpacing.sm) {
                if let dot { AliveStatusDot(state: dot) }
                titleText
                Spacer(minLength: NativeAgentSpacing.sm)
                trailing
            }
            .frame(minHeight: AliveMetrics.titleRow)
            statusLine
                .padding(.leading, dot == nil ? 0 : dotLead)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var titleText: some View {
        Text(title)
            .font(.system(size: style == .root ? rootSize : pushedSize, weight: .regular, design: .serif))
            .foregroundStyle(AlivePalette.text)
            .lineLimit(3)
            .minimumScaleFactor(style == .root ? 0.8 : 1)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var statusLine: some View {
        if showsStatus {
            AliveConnectionLine(line: line)
        } else {
            AliveHeaderLine(line: line, reservesRow: style == .pushed && line != nil)
        }
    }
}

extension AlivePageHeader where Trailing == EmptyView {
    init(title: String, line: String? = nil, dot: AliveStatusDot.State? = nil, style: AlivePageStyle = .root,
         showsStatus: Bool = false) {
        self.init(title: title, line: line, dot: dot, style: style, showsStatus: showsStatus) { EmptyView() }
    }
}

private struct AliveHeaderLine: View {
    let line: String?
    var reservesRow = false

    var body: some View {
        let shown = line.flatMap { $0.isEmpty ? nil : $0 }
        if shown != nil || reservesRow {
            Text(shown ?? " ")
                .font(.subheadline)
                .foregroundStyle(AlivePalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: AliveMetrics.lineRow, alignment: .leading)
                .opacity(shown == nil ? 0 : 1)
                .accessibilityHidden(shown == nil)
        }
    }
}

private struct AliveConnectionLine: View {
    let line: String?
    @Environment(PairedMacClient.self) private var bridgeClient

    var body: some View {
        if bridgeClient.connection.holds {
            AliveHeaderLine(line: line, reservesRow: true)
        } else {
            MacStatusChip(speaksAsAgent: true)
                .frame(minHeight: AliveMetrics.titleRow, alignment: .leading)
                .padding(.vertical, (AliveMetrics.lineRow - AliveMetrics.titleRow) / 2)
        }
    }
}

struct AliveTitleControlLabel: View {
    let systemImage: String

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(AlivePalette.text)
            .frame(width: AliveMetrics.titleRow, height: AliveMetrics.titleRow)
            .aliveGlass(in: Circle(), interactive: true)
            .contentShape(Circle())
    }
}

struct AliveTitleControlWord: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(AlivePalette.text)
            .lineLimit(1)
            .padding(.horizontal, NativeAgentSpacing.lg)
            .frame(minHeight: AliveMetrics.titleRow)
            .aliveGlass(in: Capsule(), interactive: true)
            .contentShape(Capsule())
    }
}

struct AlivePage<Trailing: View, Content: View>: View {
    let title: String
    var line: String?
    var style: AlivePageStyle
    var freshnessGroup: String?
    let trailing: Trailing
    let content: Content
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.aliveSyncNotice) private var syncNotice

    init(title: String, line: String? = nil, style: AlivePageStyle = .pushed,
         freshnessGroup: String? = nil, @ViewBuilder trailing: () -> Trailing,
         @ViewBuilder content: () -> Content) {
        self.title = title
        self.line = line
        self.style = style
        self.freshnessGroup = freshnessGroup
        self.trailing = trailing()
        self.content = content()
    }

    var body: some View {
        Group {
            if style == .root {
                pinned(list.contentMargins(.top, NativeAgentSpacing.sm, for: .scrollContent))
            } else {
                pinned(list)
            }
        }
        .alivePageChrome(title: title, root: style == .root)
    }

    private func pinned(_ list: some View) -> some View {
        list.safeAreaBar(edge: .top, spacing: 0) { topBar }
    }

    @ViewBuilder private var topBar: some View {
        if style == .root {
            VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
                AlivePageHeader(title: title, line: line, style: .root) { trailing }
                if let syncNotice { MacSyncErrorBanner(hold: syncNotice) }
                if let freshnessGroup { AliveFreshnessNote(group: freshnessGroup) }
            }
            .aliveTabHeaderInsets()
        } else if let syncNotice, syncNotice.visibleMessage != nil {
            MacSyncErrorBanner(hold: syncNotice)
                .padding(.horizontal, AliveMetrics.headerInset)
                .padding(.vertical, NativeAgentSpacing.xs)
        }
    }

    private var list: some View {
        List {
            if style == .pushed {
                Section {
                    VStack(alignment: .leading, spacing: NativeAgentSpacing.md) {
                        AlivePageHeader(title: title, line: line, style: .pushed) { trailing }
                            .padding(.horizontal, NativeAgentSpacing.xs)
                        if let freshnessGroup { AliveFreshnessNote(group: freshnessGroup) }
                    }
                    .aliveListRow(top: NativeAgentSpacing.xs, bottom: NativeAgentSpacing.xs)
                }
            }
            content
                .listRowBackground(reduceTransparency ? AlivePalette.solidSurface : AlivePalette.fill)
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .environment(\.aliveInList, true)
        .faceList()
        .phoneFaceStyle()
    }
}

extension FaceStyle {
    static func phone(reduceTransparency: Bool) -> FaceStyle {
        let surface = reduceTransparency ? AlivePalette.solidSurface : AlivePalette.fill
        return FaceStyle(
            insets: AliveMetrics.rowInsets,
            minimumHeight: NativeAgentMobileTheme.Layout.controlHeight,
            title: .body.weight(.medium), detail: .subheadline, value: .subheadline.monospacedDigit(),
            elevation: surface, actionSurface: surface, answer: AlivePalette.needsYouFill,
            inks: .init(calm: AlivePalette.calm, trouble: AlivePalette.trouble, needsYou: AlivePalette.needsYou,
                        bad: AlivePalette.trouble),
            card: { AnyView($0.background(surface, in: RoundedRectangle(cornerRadius: AliveMetrics.faceCardRadius, style: .continuous))) })
    }
}

private struct PhoneFaceStyleModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        content.environment(\.faceStyle, .phone(reduceTransparency: reduceTransparency))
    }
}

extension AlivePage where Trailing == EmptyView {
    init(title: String, line: String? = nil, style: AlivePageStyle = .pushed,
         freshnessGroup: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title: title, line: line, style: style, freshnessGroup: freshnessGroup,
                  trailing: { EmptyView() }, content: content)
    }
}

extension View {
    func phoneFaceStyle() -> some View {
        modifier(PhoneFaceStyleModifier())
    }

    func aliveTabHeaderInsets() -> some View {
        padding(.horizontal, AliveMetrics.headerInset)
            .padding(.top, AliveMetrics.rootTop)
            .padding(.bottom, AliveMetrics.headerBottom)
    }

    func alivePageChrome(title: String, root: Bool) -> some View {
        mobileReadingScreen()
            .navigationTitle(title)
            .aliveHiddenTitle()
            .toolbar(root ? .hidden : .automatic, for: .navigationBar)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .scrollEdgeEffectStyle(.soft, for: .bottom)
    }

    func aliveListRow(top: CGFloat = 0, bottom: CGFloat = 0) -> some View {
        listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: top, leading: AliveMetrics.pageInset, bottom: bottom,
                                      trailing: AliveMetrics.pageInset))
    }
}
