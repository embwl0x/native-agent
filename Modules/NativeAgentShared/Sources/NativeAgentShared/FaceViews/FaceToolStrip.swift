import SwiftUI
// Blueprint: | `FaceToolStrip.swift` | A flow of single-action rows in a section the house look may rearrange (no row `FaceFence.staysPut` holds), on one line: the row whose action the face marks primary drawn as the chip and every other a quiet word, in the face's order as many as fit the width, the rest under a quiet More menu that stands where the first hidden row would, takes that row's keyboard place and moves on with the arrows as a row does, and holds each hidden row's link and action (unavailable or held ones disabled); a tool in flight always stays on the line with its wait and Cancel, and when a tool has an outcome, refusal or reason to show and not every tool fits, or the tools in flight do not fit, the flow wraps as it did before so nothing is hidden; the rows it hides are handed up (`FaceStripHidden`) so arrow keys skip them |

struct FaceToolStrip: View {
    struct Tool: Identifiable {
        let row: PartFace.Row
        let item: FaceItemID
        let running: Bool
        let settled: Bool
        let entries: [Entry]
        var id: String { row.id }
    }

    struct Entry: Identifiable {
        let id: String
        let title: String
        let enabled: Bool
        let run: () -> Void
    }

    private enum Plan { case all, wrap, part(Set<String>) }

    let tools: [Tool]
    let lead: String?
    let cancel: String
    let focus: FocusState<FaceFocus?>.Binding
    let move: (FaceItemID, Int) -> Void
    let cell: (PartFace.Row, Bool) -> FaceRowView
    @Environment(\.faceStyle) private var style
    @State private var widths: [String: CGFloat] = [:]
    @State private var waiting: CGFloat = 0
    @State private var room: CGFloat = 0

    private static var gap: CGFloat { NativeAgentSpacing.sm }
    private static var more: CGFloat { NativeAgentSpacing.xl + NativeAgentSpacing.sm }

    private func width(_ tool: Tool) -> CGFloat { (widths[tool.id] ?? 0) + (tool.running ? waiting : 0) }

    private var plan: Plan {
        guard room > 0, tools.allSatisfy({ widths[$0.id] != nil }) else { return .all }
        let all = tools.reduce(0) { $0 + width($1) } + Self.gap * CGFloat(max(0, tools.count - 1))
        if all <= room { return .all }
        if tools.contains(where: \.settled) { return .wrap }
        var used = tools.filter(\.running).reduce(Self.more) { $0 + Self.gap + width($1) }
        if used > room { return .wrap }
        var shown = Set(tools.filter(\.running).map(\.id))
        for tool in tools where !tool.running {
            let next = used + Self.gap + width(tool)
            if next > room { break }
            used = next
            shown.insert(tool.id)
        }
        return .part(shown)
    }

    var body: some View {
        let plan = self.plan
        Group {
            switch plan {
            case .all: HStack(spacing: Self.gap) { ForEach(tools) { drawn($0) } }
            case .wrap: FaceFlow(spacing: Self.gap) { ForEach(tools) { drawn($0) } }
            case .part(let shown): line(shown)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { room = $0 }
        .background(alignment: .topLeading) { measures }
        .preference(key: FaceStripHidden.self, value: skipped(plan))
    }

    private func skipped(_ plan: Plan) -> Set<FaceItemID> {
        guard case .part(let shown) = plan else { return [] }
        return Set(tools.filter { !shown.contains($0.id) }.dropFirst().map(\.item))
    }

    private func drawn(_ tool: Tool) -> some View {
        cell(tool.row, tool.id == lead).id(tool.item)
    }

    private func line(_ shown: Set<String>) -> some View {
        let hidden = tools.filter { !shown.contains($0.id) }
        let place = hidden.first?.id
        return HStack(spacing: Self.gap) {
            ForEach(tools.filter { shown.contains($0.id) || $0.id == place }) { tool in
                if tool.id == place { menu(hidden, place: tool.item) } else { drawn(tool) }
            }
        }
    }

    private func menu(_ hidden: [Tool], place: FaceItemID) -> some View {
        Menu {
            ForEach(hidden) { tool in
                ForEach(tool.entries) { entry in Button(entry.title, action: entry.run).disabled(!entry.enabled) }
            }
        } label: { Text(Image(systemName: "ellipsis")) }
            .menuStyle(.button).buttonStyle(FaceActionButtonStyle(fill: nil, quiet: true)).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(Text("More"))
            .focused(focus, equals: .row(place))
            .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                guard focus.wrappedValue == .row(place) else { return .ignored }
                move(place, press.key == .downArrow ? 1 : -1)
                return .handled
            }
            .id(place)
            #if os(macOS)
            .help(hidden.map(\.row.title).joined(separator: ", "))
            #endif
    }

    private var measures: some View {
        HStack(spacing: Self.gap) {
            ForEach(tools) { tool in
                Text(tool.row.title).font(.callout).lineLimit(1).fixedSize()
                    .padding(.horizontal, NativeAgentSpacing.md)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { widths[tool.id] = $0 }
            }
            Text(cancel).font(style.detail).fixedSize()
                .padding(.leading, NativeAgentSpacing.lg + NativeAgentSpacing.sm + Self.gap)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { waiting = $0 }
        }
        .fixedSize()
        .hidden()
        .accessibilityHidden(true)
    }
}

struct FaceStripHidden: PreferenceKey {
    static let defaultValue: Set<FaceItemID> = []
    static func reduce(value: inout Set<FaceItemID>, nextValue: () -> Set<FaceItemID>) { value.formUnion(nextValue()) }
}
