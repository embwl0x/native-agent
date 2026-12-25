import NativeAgentShared
import SwiftUI

// Blueprint: | `ChatMarkdownTable.swift` | `ChatMarkdownTableView`: a transcript table: a header with a clear order sorts, reverses, then gives back the written order; Copy hands other apps the rows as shown, or one row from its own menu; a row is asked about from its own cells and dragged out as its cells by the ground beside their words, which are selected as ever, and says where it is drawn when it is gone to, whatever the order; where its rows make a chart (`TableChart`), one press beside Copy, in its menu or for VoiceOver shows them as that and back, in the same card and order, and a row the chart leaves out is gone to in the table; how it was left is its `TableLook`, which Find leaves alone: while the match it stands at is in here, this reader sees the table; a press on its cells' words is seen (`TranscriptHostedWords`), one on a header is not; a table too wide for the column scrolls inside itself |

struct ChatMarkdownTableView: View {
    let contents: TranscriptTableContents
    let look: TableLook
    let tell: (String) -> Void
    let turns: (Bool) -> Void
    let resized: () -> Void
    var sought: Int?
    var landed: (Int, CGRect) -> Void = { _, _ in }
    @Environment(\.findMarks) private var found
    @Environment(\.asksAbout) private var asksAbout
    @State private var kept = KeptSequence()
    @State private var passed: Int?
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovering = false
    @State private var hoveredHeader: Int?
    @FocusState private var focusedHeader: Int?
    @FocusState private var copyFocused: Bool
    @FocusState private var lookFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let fitted: CGFloat = 160
    private static let roomy: CGFloat = 280

    var body: some View {
        let sequence = kept.rows(contents.order, look.choice)
        HStack(alignment: .top, spacing: 0) {
            ZStack(alignment: .topLeading) {
                if charted, let chart = contents.chart {
                    TableChartView(chart, sequence: sequence, sought: sought, landed: landed, ask: asksRow) { menu($0) }
                        .transition(NativeAgentMotion.fade)
                } else {
                    table(sequence).transition(NativeAgentMotion.fade)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let chart = contents.chart { glyph(charted ? "tablecells" : chart.symbol, turning, $lookFocused, rests: 0.5, act: turn) }
            glyph("doc.on.doc", "Copy table", $copyFocused, act: copy)
        }
        .padding(.leading, NativeAgentSpacing.sm)
        .padding(.vertical, NativeAgentSpacing.xs)
        .quietCard(in: RoundedRectangle(cornerRadius: NativeAgentRadius.inline, style: .continuous))
        .contentShape(Rectangle())
        .environment(\.layoutDirection, contents.layout)
        .onHover { hovering = $0 }
        .contextMenu { menu(nil) }
        .onChange(of: found?.currentPlace) { passed = nil }
        .onChange(of: finds) {
            guard look.charted else { return }
            turns(finds)
            resized()
        }
        .onChange(of: sought, initial: true) { _, row in
            guard let row, charted, contents.chart?.holds(row) == false else { return }
            turns(true)
            look.charted = false
        }
        .onChange(of: charted) { resized() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(charted ? "Chart" : "Table")
        .accessibilityActions {
            if contents.chart != nil { Button(turning, action: turn) }
            Button("Copy table", action: copy)
        }
    }

    private var finds: Bool { look.charted && contents.chart != nil && found?.currentPlace != nil && found?.currentPlace != passed }
    private var charted: Bool { look.charted && !finds && contents.chart != nil }
    private var turning: String { charted ? "Show as table" : "Show as chart" }

    private var asksRow: (@MainActor (Int, FaceAttention) -> Void)? {
        guard let asksAbout else { return nil }
        return { row, face in asksAbout(held(row).pointing(at: face.heldPoint), on: face) }
    }

    private func asking(_ row: Int) -> (() -> Void)? {
        guard let asksAbout else { return nil }
        return { asksAbout(held(row)) }
    }

    private func held(_ row: Int) -> InHand { .row(row, cells: contents.plainRows[row], under: contents.plainHeader) }

    private func glyph(_ symbol: String, _ words: String, _ focus: FocusState<Bool>.Binding, rests: Double = 0, act: @escaping () -> Void) -> some View {
        let seen = contrast == .increased || hovering || copyFocused || lookFocused || focusedHeader != nil
        return Button(action: act) { Image(systemName: symbol).font(ShellType.glyph) }
            .buttonStyle(.shellGlyph)
            .focused(focus)
            .opacity(seen ? 1 : rests)
            .animation(Animation.respecting(NativeAgentMotion.quickCurve, reduceMotion: reduceMotion), value: seen)
            .help(words)
            .accessibilityLabel(words)
    }

    private func table(_ sequence: [Int]) -> some View {
        ViewThatFits(in: .horizontal) {
            rows(sequence, comfortable: Self.fitted)
            ScrollViewReader { reader in
                ScrollView(.horizontal) { rows(sequence, comfortable: Self.roomy).padding(.bottom, NativeAgentSpacing.xs) }
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                    .onChange(of: found?.currentSource, initial: true) { _, cell in
                        if let cell { reader.scrollTo(cell, anchor: .center) }
                    }
            }
        }
    }

    private func rows(_ sequence: [Int], comfortable: CGFloat) -> some View {
        TranscriptTableLayout(columns: contents.header.count, spacing: NativeAgentSpacing.md, comfortable: comfortable) {
            ForEach(contents.header.indices, id: \.self) { header($0) }
            ForEach(sequence, id: \.self) { row in
                ForEach(contents.header.indices, id: \.self) { column in
                    let cell = FindMarks.Kind.cell((row + 1) * contents.header.count + column)
                    Text(contents.rows[row][column], found: found, cell)
                        .landsFound(found, cell)
                        .monospacedDigit()
                        .transcriptFont(ShellType.bodySize)
                        .foregroundStyle(ShellInk.text)
                        .multilineTextAlignment(side(column).text)
                        .textSelection(.enabled)
                        .padding(.vertical, NativeAgentSpacing.xs)
                        .frame(maxWidth: .infinity, alignment: side(column).frame)
                        .background { ground(row) }
                        .focusable(column == 0)
                        .contextMenu { menu(asking(row), row: row) }
                        .accessibilityLabel(contents.cellReading(row, column))
                        .accessibilityActions { menu(asking(row), row: row) }
                        .background { if column == 0, row == sought { landing(row) } }
                        .id(FindMarks.Source(cell))
                }
            }
            ForEach(sequence.indices, id: \.self) { Divider().opacity($0 == 0 ? 1 : 0.5) }
        }
        .background { TranscriptHostedWords(selects: true) }
    }

    private func ground(_ row: Int) -> some View {
        Color.clear.contentShape(Rectangle()).onDrag { NSItemProvider(object: contents.taken(row) as NSString) } preview: {
            Text(held(row).shown).font(ShellType.label).foregroundStyle(ShellInk.text).lineLimit(1).padding(NativeAgentSpacing.sm)
        }
    }

    private func landing(_ row: Int) -> some View {
        Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .named(FindMarks.space)) } action: { landed(row, $0) }
    }

    @ViewBuilder private func menu(_ ask: (() -> Void)?, row: Int? = nil) -> some View {
        if let ask { Button("Ask about this", action: ask) }
        if contents.chart != nil { Button(turning, action: turn) }
        if let row { Button("Copy row") { tell(MacClipboard.copy(contents.taken(row)) ? "Copied" : MacClipboard.copyFailure) } }
        Button("Copy table", action: copy)
        if look.choice != nil { Button("Written order") { arrange(nil) } }
    }

    private func header(_ column: Int) -> some View {
        let choice = look.choice, sortable = contents.order.canSort(column)
        let sorted = sortable && choice?.column == column
        let trailing = contents.aligns[column] == .trailing
        return Button { arrange(.after(choice, pressing: column)) } label: {
            HStack(spacing: NativeAgentSpacing.xs) {
                if sortable && trailing { mark(column, sorted: sorted) }
                Text(contents.header[column], found: found, .cell(column))
                    .landsFound(found, .cell(column))
                    .transcriptFont(ShellType.bodySize, weight: .semibold)
                    .foregroundStyle(ShellInk.text)
                    .multilineTextAlignment(side(column).text)
                if sortable && !trailing { mark(column, sorted: sorted) }
            }
            .padding(.vertical, NativeAgentSpacing.xs)
            .frame(maxWidth: .infinity, alignment: side(column).frame)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background { TranscriptHostedWords(selects: false) }
        .id(FindMarks.Source(.cell(column)))
        .disabled(!sortable)
        .focused($focusedHeader, equals: column)
        .onHover { inside in
            if inside { hoveredHeader = column } else if hoveredHeader == column { hoveredHeader = nil }
        }
        .help(!sortable ? "More than one reading is possible" : sorted ? choice?.descending == true ? "Back to the written order" : "Reverse the order" : "Sort by this column")
        .accessibilityLabel(contents.columnName(column))
        .accessibilityValue(sorted ? choice?.descending == true ? "Sorted, descending" : "Sorted, ascending" : "")
        .accessibilityHint(sortable ? "Sorts the table" : "More than one reading is possible")
        .accessibilityAddTraits(.isHeader)
    }

    private func mark(_ column: Int, sorted: Bool) -> some View {
        Image(systemName: "chevron.up")
            .font(ShellType.caption)
            .foregroundStyle(ShellInk.quiet)
            .rotationEffect(.degrees(sorted && look.choice?.descending == true ? 180 : 0))
            .opacity(sorted ? 1 : hoveredHeader == column || focusedHeader == column ? 0.4 : 0)
            .animation(Animation.respecting(NativeAgentMotion.quickCurve, reduceMotion: reduceMotion), value: hoveredHeader)
            .accessibilityHidden(true)
    }

    private func side(_ column: Int) -> (frame: Alignment, text: TextAlignment) {
        switch contents.aligns[column] {
        case .leading: (.topLeading, .leading)
        case .center: (.top, .center)
        case .trailing: (.topTrailing, .trailing)
        }
    }

    private func arrange(_ next: ChatTableOrder.Choice?) {
        withAnimation(NativeAgentMotion.glide) { look.choice = next }
    }

    private func turn() {
        let next = !charted
        turns(false)
        withAnimation(NativeAgentMotion.glide) {
            if next { passed = found?.currentPlace }
            look.charted = next
        }
    }

    private func copy() {
        let copied = contents.copied(in: kept.rows(contents.order, look.choice))
        tell(MacClipboard.copy(table: copied.text, html: copied.html) ? "Copied" : MacClipboard.copyFailure)
    }
}

@MainActor
private final class KeptSequence {
    private var last: (order: ChatTableOrder, choice: ChatTableOrder.Choice?, rows: [Int])?

    func rows(_ order: ChatTableOrder, _ choice: ChatTableOrder.Choice?) -> [Int] {
        if let last, last.choice == choice, last.order == order { return last.rows }
        let rows = order.rows(choice)
        last = (order, choice, rows)
        return rows
    }
}
