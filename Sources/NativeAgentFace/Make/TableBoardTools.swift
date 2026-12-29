import AppKit
import NativeAgentShared
import SwiftUI
// Blueprint: | `TableBoardTools.swift` | The standing table's named tools, element actions and live card picker |

private extension TableBoardTool {
    var help: String {
        switch self {
        case .select: "Move a card or drag empty space to pan."
        case .note: "Click the board to write a note."
        case .card: "Choose a Desk item or piece to add a live card."
        case .pen: "Drag to draw a line; click Pen again to finish drawing."
        case .connect: "Click a start card and then a destination card."
        }
    }
}

struct TableBoardTools: View {
    @Binding var tool: TableBoardTool
    @Binding var picking: Bool
    let choices: [[String: PartFace.Value]]
    let percent: Int
    let choose: ([String: PartFace.Value]) -> Void
    let zoom: (CGFloat) -> Void
    let fit: () -> Void
    var popOut: (() -> Void)? = nil
    @Environment(\.facePageStage) private var pageStage
    private var pageShown: Bool { pageStage.shown }

    @MainActor static let windowMinimumSize: NSSize = {
        let toolbar = Self(tool: .constant(.select), picking: .constant(false), choices: [],
                           percent: Int(BoardCamera.maximumScale * 100), choose: { _ in }, zoom: { _ in }, fit: {})
        let compact = toolbar.stacked.labelStyle(.iconOnly).buttonStyle(.shellPlain).font(ShellType.label)
        let host = NSHostingView(rootView: AnyView(compact.padding(NativeAgentSpacing.sm).fixedSize()))
        let insets = FacePageView.standaloneInset + MakeBoardView.tableToolsInset
        return NSSize(width: ceil(host.fittingSize.width) + 2 * insets, height: 360)
    }()

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: NativeAgentSpacing.xs) { tools; Color.clear.frame(width: NativeAgentSpacing.sm, height: 1); camera }.fixedSize()
            stacked
            stacked.labelStyle(.iconOnly)
        }
        .buttonStyle(.shellPlain).font(ShellType.label).padding(NativeAgentSpacing.sm)
        .houseSurface(in: RoundedRectangle(cornerRadius: ShellRadius.card, style: .continuous))
        .onChange(of: picking) { _, now in if !now && tool == .card { tool = .select } }
        .onChange(of: pageShown) { _, shown in if !shown, picking { picking = false } }
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            HStack(spacing: NativeAgentSpacing.xs) { tools }.fixedSize()
            HStack(spacing: NativeAgentSpacing.xs) { camera }.fixedSize()
        }
    }

    private var tools: some View {
        ForEach(TableBoardTool.allCases, id: \.self) { option in
            Button {
                tool = tool == option ? .select : option
                picking = tool == .card
            } label: {
                Label(option.rawValue, systemImage: option.symbol).fixedSize()
            }
            .buttonStyle(BoardToolButtonStyle(selected: tool == option))
            .help(option.help)
            .popover(isPresented: Binding(get: { picking && option == .card && pageShown }, set: { picking = $0 }),
                     attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) { TableCardPicker(choices: choices, choose: choose) }
        }
    }
    @ViewBuilder private var camera: some View {
        Button { zoom(BoardCamera.zoomOutFactor) } label: {
            Label("Zoom out", systemImage: "minus.magnifyingglass").fixedSize()
        }.help("Make the table smaller.")
        Text("\(percent)%").monospacedDigit().foregroundStyle(ShellInk.quiet).fixedSize()
            .padding(.horizontal, NativeAgentSpacing.xs)
        Button { zoom(BoardCamera.zoomInFactor) } label: {
            Label("Zoom in", systemImage: "plus.magnifyingglass").fixedSize()
        }.help("Make the table larger.")
        Button(action: fit) {
            Label("Fit", systemImage: "arrow.up.left.and.arrow.down.right").fixedSize()
        }.help("Centre the table and follow changes.")
        if let popOut {
            Button(action: popOut) {
                Label("Pop out", systemImage: "macwindow.on.rectangle").fixedSize()
            }.help("Open the table in its own window.")
        }
    }
}

private struct BoardToolButtonStyle: ButtonStyle {
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        BoardToolButtonBody(configuration: configuration, selected: selected)
    }
}

private struct BoardToolButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let selected: Bool
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ShellRadius.control, style: .continuous)
        let pressed = isEnabled && configuration.isPressed
        let lifted = isEnabled && (hovering || configuration.isPressed)
        configuration.label
            .padding(.horizontal, NativeAgentSpacing.sm)
            .frame(minHeight: NativeAgentShellLayout.controlHeight)
            .foregroundStyle(!isEnabled ? NativeAgentShell.tertiary : selected || lifted ? NativeAgentShell.text : NativeAgentShell.secondary)
            .background(selected || pressed ? NativeAgentShell.pressedFill : lifted ? NativeAgentShell.quietFill : Color.clear, in: shape)
            .gives(pressed)
            .contentShape(shape)
            .onHover { hovering = $0 }
            .animation(Animation.respecting(NativeAgentMotion.quickCurve, reduceMotion: reduceMotion), value: [hovering, configuration.isPressed])
    }
}

struct TableElementTools: View {
    let starting: Bool
    let connectable: Bool
    let colours: Bool
    let color: String?
    let recolor: (String) -> Void
    let cross: (title: String, act: () -> Void)?
    let connect: () -> Void
    let remove: () -> Void
    var open: (() -> Void)?
    var body: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            ViewThatFits(in: .horizontal) {
                actions.fixedSize()
                actions.labelStyle(.iconOnly).fixedSize()
            }
            if colours {
                HStack(spacing: NativeAgentSpacing.sm) {
                    ForEach(BoardPalette.names, id: \.self) { name in
                        Button { recolor(name) } label: {
                            Circle().fill(BoardPalette.fill(name)).frame(width: 18, height: 18)
                                .overlay(Circle().stroke((color ?? "white") == name
                                    ? BoardPalette.words(name, table: true) : TodayPalette.cardStroke, lineWidth: 1))
                        }.buttonStyle(.plain).accessibilityLabel(name.capitalized).help("Colour the selected card " + name + ".")
                    }
                }
            }
        }
        .buttonStyle(.shellPlain).font(ShellType.label).padding(NativeAgentSpacing.sm)
        .houseSurface(in: RoundedRectangle(cornerRadius: ShellRadius.card, style: .continuous))
    }

    private var actions: some View {
        HStack(spacing: NativeAgentSpacing.xs) {
            if starting { Text("Start").font(ShellType.caption).foregroundStyle(ShellInk.quiet) }
            if let cross {
                Button(action: cross.act) { Label(cross.title, systemImage: cross.title == "Uncross" ? "arrow.uturn.backward" : "checkmark") }
                    .help("\(cross.title): the selected element.")
            }
            Button(action: connect) { Label("Connect", systemImage: "arrow.up.right") }.disabled(!connectable)
                .help("Start an arrow from the selected card.")
            Button(action: remove) { Label("Delete", systemImage: "trash") }.help("Delete the selected element and attached arrows.")
            if let open {
                Button(action: open) { Label("Open", systemImage: "arrow.up.forward.square") }.help("Open the piece in Make.")
            }
        }
    }
}

struct TableCardPicker: View {
    let choices: [[String: PartFace.Value]]
    let choose: ([String: PartFace.Value]) -> Void
    @State private var search = ""

    private struct IdentifiedChoice: Identifiable {
        let id: String
        let choice: [String: PartFace.Value]
    }

    private func identifiedMatches() -> [IdentifiedChoice] {
        let words = search.split(whereSeparator: \.isWhitespace)
        var seen: Set<String> = []
        var result: [IdentifiedChoice] = []
        for choice in choices {
            let label = choice["label"]?.stringValue ?? ""
            let detail = choice["detail"]?.stringValue ?? ""
            if !words.isEmpty {
                let text = label + " " + detail
                guard words.allSatisfy({ text.localizedStandardContains(String($0)) }) else { continue }
            }
            let base = choice["id"]?.stringValue ?? choice["item"]?.stringValue
                ?? choice["piece"]?.stringValue ?? (label + "\u{1F}" + detail)
            var stableID = base
            var suffix = 1
            while !seen.insert(stableID).inserted {
                stableID = "\(base)#\(suffix)"
                suffix += 1
            }
            result.append(IdentifiedChoice(id: stableID, choice: choice))
        }
        return result
    }

    var body: some View {
        let items = identifiedMatches()
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            NativeSearchField(text: $search, prompt: "Search title or Desk number", identifier: "table.card.search",
                              accessibilityLabel: "Search title or Desk number")
                .faceInput()
            if items.isEmpty {
                NativeEmptyState(title: choices.isEmpty ? "Nothing to add yet" : "Nothing matches these words",
                                 detail: choices.isEmpty ? "There are no Desk items or pieces to add yet." : "")
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
                    ForEach(items) { item in
                        Button { choose(item.choice) } label: {
                            VStack(alignment: .leading) {
                                Text(item.choice["label"]?.stringValue ?? "").foregroundStyle(ShellInk.text)
                                Text(item.choice["detail"]?.stringValue ?? "").font(ShellType.label).foregroundStyle(ShellInk.quiet)
                            }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(.vertical, NativeAgentSpacing.sm)
                        }.buttonStyle(BoardToolButtonStyle())
                    }
                }
            }
        }.font(ShellType.body).padding(NativeAgentSpacing.lg).frame(width: 320, height: 300)
    }
}
