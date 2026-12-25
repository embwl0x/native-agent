import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `MakeSheetView.swift` | A Make table drawn as a native table that keeps its place while its versions change and shows a table only under the version it was read for; every row and column is there to see, find and change, whatever the size, arrows travel by cell, Return or a VoiceOver press does the same as a click, drawn by the cells in sight (`SheetGrid`); cells, rows and columns change through `MakeEdits` and stay editable while a save runs, an open cell follows its row and settles before anything else changes or is done with the table, and words left without a place stand above the table, never in a cell; a file that ends inside an open quotation mark says so and is not changed by hand; the page says once a version is read, or why it was not; the cell last pressed is what "Ask about this" points at |

typealias SheetArrival = MakeArrival<SheetTable>

struct PageMakeSheet: View {
    let reference: String
    let version: String
    var report: @MainActor (String?) -> Void = { _ in }
    @Environment(AppModel.self) private var appModel
    @Environment(\.quietCaptureSession) private var capture
    @State private var arrival: SheetArrival?
    @State private var tooLarge: String?
    @State private var failed: (version: String, words: String)?
    @State private var observed: String?
    @State private var tries = 0
    private var key: FaceKey { .makePreview(reference: reference, version: version) }
    private var preview: MakePreviewFace? { appModel.face.slot(key).value(as: MakePreviewFace.self) }
    private var issue: String? { failed?.version == version ? failed?.words : nil }
    private var told: MakeTold? {
        if shown?.version == version { return MakeTold(version: version, issue: nil) }
        if tooLarge == version { return MakeTold(version: version, issue: Self.tooLargeWords) }
        return issue.map { MakeTold(version: version, issue: $0) }
    }
    private static let tooLargeWords = "This table is over \(SheetTable.readLimit / 1_000_000) MB, too large to draw here. The whole file is in Make."
    private var shown: SheetArrival? {
        guard arrival?.version != version, let latest = MakePieces.sheet(reference).latest, latest.version == version else { return arrival }
        return latest
    }

    var body: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            if let issue {
                MakeUndrawn(words: issue) {
                    failed = nil
                    tries += 1
                }
            }
            if let observed { Text(observed).font(ShellType.label).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled) }
            if let capture {
                let held = preview.flatMap { capture.held($0) }
                if let table = held?.table { MakeSheetView(reference: reference, arrival: SheetArrival(document: table, version: version), still: true) }
                else if let image = held?.image { Image(nsImage: image).resizable().scaledToFit().padding(NativeAgentSpacing.md) }
                else { MakeReadStatus(state: preview?.state, reading: "Reading the table…") }
            } else if tooLarge == version {
                Text(Self.tooLargeWords)
                    .font(ShellType.label).foregroundStyle(ShellInk.quiet)
            } else {
                let current = shown?.version == version
                if !current {
                    if let state = preview?.state, state != .ready { MakeReadStatus(state: state) }
                    else if issue == nil, observed == nil { ShellLoadingState(text: "Reading the table…") }
                }
                if let shown { MakeSheetView(reference: reference, arrival: shown).makeHeld(!current) }
            }
        }
        .task(id: MakeReading(preview: preview, asked: MakePieces.sheet(reference).asked + tries)) {
            guard capture == nil, let preview, preview.state == .ready, preview.reference == reference, preview.version == version,
                  let grant = preview.resources.first else { return }
            do {
                let table = try await MakeSheetFile.read(grant)
                try Task.checkCancellation()
                tooLarge = table == nil ? version : nil
                if let table { arrival = SheetArrival(document: table, version: version) }
                failed = nil
            } catch is CancellationError {
            } catch { failed = (version, "I couldn't read this table: " + error.localizedDescription) }
        }
        .onChange(of: told, initial: true) { _, now in if let now { report(now.issue) } }
        .modifier(FaceObservation(demand: .key(key), reported: $observed))
        .modifier(FaceObservation(demand: .key(.makeShelf)))
        .onDisappear { MakePieceWords.shared.said[reference] = nil }
    }
}

@MainActor final class SheetReading {
    private var laid: (table: SheetTable, layout: SheetLayout)?
    private var placed: (id: UUID, table: SheetTable, cell: SheetCell?)?

    func layout(of table: SheetTable, rowHeight: CGFloat) -> SheetLayout {
        if let laid, laid.layout.rowHeight == rowHeight, laid.table == table { return laid.layout }
        let layout = SheetLayout(table, rowHeight: rowHeight)
        laid = (table, layout)
        return layout
    }

    func place(_ id: UUID, _ spot: SheetSpot, in table: SheetTable) -> SheetCell? {
        if let placed, placed.id == id, placed.table == table { return placed.cell }
        let cell = table.place(spot).map { SheetCell(row: $0.row, column: $0.column) }
        placed = (id, table, cell)
        return cell
    }
}

struct MakeSheetView: View {
    let reference: String
    let arrival: SheetArrival
    var still = false
    @Environment(AppModel.self) private var appModel
    @Environment(\.boardFillsWindow) private var fills
    @FocusState private var inGrid: Bool
    @State private var editing: Editing?
    @State private var pointing: Pointing?
    @State private var finding = false
    @State private var query = ""
    @State private var found = SheetFound()
    @State private var at = 0
    @State private var goal: SheetGoal?
    @State private var reading = SheetReading()
    @ScaledMetric(relativeTo: .body) private var rowHeight: CGFloat = 25

    private struct Editing {
        let id = UUID()
        let spot: SheetSpot
        let seen: Int
        var draft: String
    }

    private struct Pointing: Equatable {
        let cell: SheetCell
        let heading: String
        let row: [String]
    }

    static let height: CGFloat = 440

    var body: some View {
        let edits = MakePieces.sheet(reference)
        let older = !still && edits.read > MakePieces.number(arrival.version)
        let table = still || older ? arrival.document : edits.drawn(over: arrival)
        drawn(table, edits: edits, older: older)
            .onChange(of: arrival, initial: true) { _, now in
                if !still { edits.arrive(now, appModel: appModel) }
            }
            .onChange(of: table) { _, now in follow(now, edits) }
            .task(id: SheetLook(words: words, table: words.isEmpty ? nil : table)) { await look(in: table) }
            .onDisappear { if !still { edits.pointed = nil } }
    }

    private var words: String { query.trimmingCharacters(in: .whitespaces) }

    private var made: FaceMakeVersion? {
        appModel.face.slot(.makeShelf).value(as: MakeShelfFace.self)?.versions.first { $0.reference == reference && $0.version == arrival.version }
    }

    private func drawn(_ table: SheetTable, edits: MakeEdits<SheetTable>, older: Bool) -> some View {
        let layout = reading.layout(of: table, rowHeight: rowHeight)
        let changeable = !still && !older && edits.latest != nil && !table.isCutShort
        let open = editing.flatMap { reading.place($0.id, $0.spot, in: table) }
        return VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            if !still {
                MakeEditsNotice(edits: edits, shown: table) { held, now in
                    settle(edits)
                    edits.write(now, held.words, for: held.id, seen: edits.newer, appModel: appModel)
                }
            }
            if older {
                Text("This is version \(arrival.version). Changes by hand go on the newest, version \(edits.read).")
                    .font(ShellType.label).foregroundStyle(ShellInk.quiet)
            }
            if table.isCutShort {
                Text("This table's file ends inside an open quotation mark, so its last cell holds all that came after it. "
                    + "It stays as it is, and can't be changed here until I've made a whole one from it: ask me to mend it.")
                    .font(ShellType.label).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled)
            }
            tools(table)
            if layout.rows > 0 {
                grid(table, layout, open: open, edits: edits, editable: changeable)
                .frame(maxWidth: .infinity, minHeight: fills ? min(layout.height, layout.rowHeight * 4) : min(layout.height, Self.height),
                       maxHeight: fills ? layout.height : min(layout.height, Self.height), alignment: .topLeading)
                .houseInset(in: RoundedRectangle(cornerRadius: ShellRadius.card, style: .continuous), fill: NativeAgentShell.quietFill)
            } else {
                NativeEmptyState(title: "This table is empty", detail: "").fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: NativeAgentSpacing.md) {
                Button("Add a row") {
                    change(edits, "Adding a row") { $0.addRow() }
                    bring(SheetCell(row: layout.rows, column: 0))
                }
                .disabled(!changeable)
                Button("Add a column") {
                    change(edits, "Adding a column") { $0.addColumn() }
                    bring(SheetCell(row: 0, column: layout.columns))
                }
                .disabled(!changeable)
                if edits.isSaving, !still { Text("Saving…").foregroundStyle(ShellInk.quiet) }
                Spacer(minLength: 0)
                if fills, let pointed = edits.pointed {
                    Text("Asking about this takes " + pointed.place + " along.").foregroundStyle(ShellInk.quiet).lineLimit(1)
                    Button("Let go") { point(at: nil, in: table, edits) }
                }
            }
            .buttonStyle(.shellPlain).font(ShellType.label)
        }
        .padding(NativeAgentSpacing.md)
    }

    private func grid(_ table: SheetTable, _ layout: SheetLayout, open: SheetCell?, edits: MakeEdits<SheetTable>, editable: Bool) -> some View {
        let cursor = goal?.cell ?? SheetCell(row: 0, column: 0)
        let here = SheetCell(row: min(cursor.row, layout.rows - 1), column: min(cursor.column, max(0, layout.columns - 1)))
        return SheetGrid(layout: layout, goal: goal) { cell in
            self.cell(table, cell, open: open == cell, edits: edits, editable: editable, last: cell.row == layout.rows - 1)
                .overlay { if inGrid && here == cell && open == nil {
                    Rectangle().strokeBorder(NativeAgentShell.text, lineWidth: 2).allowsHitTesting(false)
                } }
        }
        .focusable(!still && layout.columns > 0)
        .focused($inGrid)
        .onChange(of: inGrid) { _, focused in if focused { bring(here) } }
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .return]) { key in
            guard inGrid, editing == nil, layout.columns > 0, !key.modifiers.contains(.command) else { return .ignored }
            if key.key == .return { press(here, in: table, edits, editable: editable) }
            else {
                let dx = key.key == .leftArrow ? -1 : key.key == .rightArrow ? 1 : 0
                let dy = key.key == .upArrow ? -1 : key.key == .downArrow ? 1 : 0
                bring(SheetCell(row: min(layout.rows - 1, max(0, here.row + dy)), column: min(layout.columns - 1, max(0, here.column + dx))))
            }
            return .handled
        }
    }

    private func tools(_ table: SheetTable) -> some View {
        HStack {
            if finding {
                NativeSearchField(text: $query, prompt: "Find in this table", identifier: "make.table.find",
                                  accessibilityLabel: "Find in this table", submits: { turn(1) }).faceInput().frame(maxWidth: 240)
                if !words.isEmpty {
                    if found.cells.count > 1 {
                        Button("Previous", systemImage: "chevron.up") { turn(-1) }.labelStyle(.iconOnly)
                        Button("Next", systemImage: "chevron.down") { turn(1) }.labelStyle(.iconOnly)
                    }
                    Text(foundLine(table)).foregroundStyle(ShellInk.quiet).lineLimit(1)
                }
            }
            Spacer()
            Button("Find", systemImage: "magnifyingglass") {
                finding.toggle()
                if !finding { query = "" }
            }
            Button("Copy", systemImage: "doc.on.doc") {
                if let made { Task { await MadeHand.copy(made, appModel) } }
            }
            .disabled(made == nil)
        }
        .buttonStyle(.shellPlain).font(ShellType.label)
    }

    private func cell(_ table: SheetTable, _ cell: SheetCell, open: Bool, edits: MakeEdits<SheetTable>, editable: Bool, last: Bool) -> some View {
        let fields = table.rows.indices.contains(cell.row) ? table.rows[cell.row].fields : []
        let text = fields.indices.contains(cell.column) ? fields[cell.column].value : ""
        let here = found.cells.indices.contains(at) && found.cells[at] == cell
        let place = table.place(row: cell.row, column: cell.column)
        return Group {
            if open, let id = editing?.id {
                MakeSheetCellEditor(place: place, draft: Binding(get: { editing?.id == id ? editing?.draft ?? "" : "" },
                                                   set: { if editing?.id == id { editing?.draft = $0 } })) { keep, returnToGrid in
                    guard editing?.id == id else { return }
                    settle(edits, keep: keep)
                    if returnToGrid { bring(cell); inGrid = true }
                }
                .id(id)
            } else {
                let activate = { if !still { press(cell, in: table, edits, editable: editable) } }
                Text(text)
                    .font(cell.row == 0 ? ShellType.labelSemibold : ShellType.label.monospacedDigit())
                    .foregroundStyle(NativeAgentShell.text)
                    .lineLimit(1).truncationMode(.tail)
                    .padding(.horizontal, NativeAgentSpacing.sm)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: cell.row > 0 && Self.isNumber(text) ? .trailing : .leading)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: activate)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(place)
                    .accessibilityValue(text.isEmpty ? "Blank" : text)
                    .accessibilityAddTraits(cell.row == 0 ? [.isButton, .isHeader] : .isButton)
                    .accessibilityAction { activate() }
            }
        }
        .padding(.horizontal, open ? NativeAgentSpacing.sm : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(found.marked.contains(cell) ? NativeAgentShell.softFill : cell.row == 0 ? NativeAgentShell.quietFill : Color.clear)
        .overlay { if here || pointing?.cell == cell { Rectangle().strokeBorder(NativeAgentShell.text, lineWidth: here ? 1.5 : 1) } }
        .overlay(alignment: .bottom) { if !last { Divider() } }
    }

    private func press(_ cell: SheetCell, in table: SheetTable, _ edits: MakeEdits<SheetTable>, editable: Bool) {
        settle(edits)
        let now = editable ? edits.drawn(over: arrival) : table
        point(at: cell, in: now, edits)
        guard editable, let spot = SheetSpot(now, row: cell.row, column: cell.column) else { return }
        editing = Editing(spot: spot, seen: edits.newer, draft: spot.words)
        edits.finishOpen = { settle(edits) }
    }

    private func settle(_ edits: MakeEdits<SheetTable>, keep: Bool = true) {
        guard let done = editing else { return }
        editing = nil
        edits.finishOpen = nil
        guard keep, done.draft != done.spot.words else { return }
        edits.write(done.spot, done.draft, seen: done.seen, appModel: appModel)
        follow(edits.drawn(over: arrival), edits)
    }

    private func change(_ edits: MakeEdits<SheetTable>, _ words: String, _ edit: @escaping (inout SheetTable) -> Void) {
        settle(edits)
        edits.change(.init(words: words, apply: { table in
            edit(&table)
            return true
        }), seen: edits.newer, appModel: appModel)
    }

    private func point(at cell: SheetCell?, in table: SheetTable, _ edits: MakeEdits<SheetTable>) {
        guard let cell, table.rows.indices.contains(cell.row) else { return (pointing, edits.pointed) = (nil, nil) }
        let row = table.rows[cell.row].fields.map(\.value), place = table.place(row: cell.row, column: cell.column)
        pointing = Pointing(cell: cell, heading: table.heading(cell.column), row: row)
        let line = row.enumerated().lazy.filter { !$0.element.isEmpty }.prefix(20).map { index, value in
            cell.row == 0 ? value : table.heading(index) + ": " + PartFace.oneLine(value, limit: 120)
        }.joined(separator: " · ")
        let reads = row.indices.contains(cell.column) ? row[cell.column] : ""
        edits.pointed = MakePointed(place: place, words: "Cell \(SheetTable.letters(cell.column))\(cell.row + 1) (\(place)), which "
            + (reads.isEmpty ? "is empty." : "reads: " + PartFace.oneLine(reads, limit: 400)) + "\nIts row: " + line)
    }

    private func follow(_ table: SheetTable, _ edits: MakeEdits<SheetTable>) {
        guard let pointing else { return }
        let cell = pointing.cell, now = table.rows.indices.contains(cell.row) ? table.rows[cell.row].fields.map(\.value) : []
        let same = cell.row == 0 || table.heading(cell.column) == pointing.heading
        let others = { (row: [String]) in row.enumerated().filter { $0.offset != cell.column && !$0.element.isEmpty }.map(\.element) }
        point(at: same && others(now) == others(pointing.row) ? cell : nil, in: table, edits)
    }

    private func look(in table: SheetTable) async {
        let words = self.words
        guard !words.isEmpty else { return (found, at) = (SheetFound(), 0) }
        guard let now = await SheetFound.cells(in: table, holding: words), !Task.isCancelled else { return }
        let fresh = found.words != words
        found = now
        at = fresh ? 0 : min(at, max(0, now.cells.count - 1))
        if fresh, let first = now.cells.first { bring(first) }
    }

    private func turn(_ by: Int) {
        guard !found.cells.isEmpty else { return }
        at = (at + by + found.cells.count) % found.cells.count
        bring(found.cells[at])
    }

    private func bring(_ cell: SheetCell) { goal = SheetGoal(cell: cell, turn: (goal?.turn ?? 0) + 1) }

    private func foundLine(_ table: SheetTable) -> String {
        guard found.words == words else { return "Looking…" }
        guard found.cells.indices.contains(at) else { return "No cell holds these words." }
        return "\(at + 1) of \(found.cells.count) · " + table.place(row: found.cells[at].row, column: found.cells[at].column)
    }

    private static func isNumber(_ text: String) -> Bool {
        var plain = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "")
        if let first = plain.first, "$€£¥".contains(first) { plain.removeFirst() }
        if plain.hasSuffix("%") { plain.removeLast() }
        return !plain.isEmpty && Double(plain) != nil
    }
}

private struct MakeSheetCellEditor: View {
    let place: String
    @Binding var draft: String
    let end: (Bool, Bool) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $draft)
            .accessibilityLabel(place)
            .textFieldStyle(.plain)
            .faceInput()
            .font(ShellType.label)
            .frame(maxWidth: .infinity)
            .focused($focused)
            .onSubmit { end(true, true) }
            .onKeyPress(.escape) {
                end(false, true)
                return .handled
            }
            .onExitCommand { end(false, true) }
            .onChange(of: focused) { _, now in if !now { end(true, false) } }
            .onDisappear { end(true, false) }
            .onAppear { DispatchQueue.main.async { focused = true } }
    }
}

enum MakeSheetFile {
    static func read(_ grant: ResourceGrant) async throws -> SheetTable? {
        let opened = try await FaceResourceAccess.resolve(grant)
        defer { if opened.scoped { opened.url.stopAccessingSecurityScopedResource() } }
        guard let delimiter = SheetTable.delimiter(type: opened.url.pathExtension) else { throw CocoaError(.fileReadUnknown) }
        return try await table(opened.url, delimiter: delimiter)
    }

    @concurrent static func table(_ file: URL, delimiter: Unicode.Scalar) async throws -> SheetTable? {
        guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize else { throw CocoaError(.fileReadUnknown) }
        guard size <= SheetTable.readLimit else { return nil }
        guard let text = String(data: try Data(contentsOf: file), encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        return SheetTable(text, delimiter: delimiter)
    }
}
