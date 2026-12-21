import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `MakeSheetView.swift` | A Make table version drawn as a native table; a changed cell is laid as the next version by the user's tap; each piece's words to the user and, per board and card, the wording a text edit could not lay because another writer changed that text first, kept until a save of it is confirmed or the user discards it |

struct MakeSheetView: View {
    let file: URL
    let delimiter: Unicode.Scalar
    let reference: String
    let version: String
    var read: SheetTable? = nil
    @Environment(AppModel.self) private var appModel
    @State private var table: SheetTable?
    @State private var tooLarge = false
    @State private var issue: String?
    @State private var editing: MakeSheetCell?
    @State private var saving = false
    @State private var saved = false
    @State private var finding = false
    @State private var query = ""

    static let shownRows = 100
    static let shownColumns = 20

    var body: some View {
        Group {
            if let issue { Text(issue).font(ShellType.label).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled) }
            else if tooLarge {
                Text("This table is over 2 MB, too large to draw here. The whole file is in Make.")
                    .font(ShellType.label).foregroundStyle(ShellInk.quiet)
            } else if let table = table ?? read { drawn(table) }
            else { ShellLoadingState(text: "Reading the table…") }
        }
        .task(id: file) {
            guard read == nil else { return }
            do {
                if let read = try await MakeSheetFile.table(file, delimiter: delimiter) { table = read } else { tooLarge = true }
            } catch { issue = "I couldn't read this table: " + error.localizedDescription }
        }
    }

    private func drawn(_ table: SheetTable) -> some View {
        let rowCount = table.rows.count
        let width = table.width
        let whole = rowCount <= Self.shownRows && width <= Self.shownColumns
        let shown = table.rows.prefix(Self.shownRows).map { $0.fields.map(\.value) }
        let columns = min(width, Self.shownColumns)
        let changeable = whole && !saving && !saved && read == nil
        let words = query.trimmingCharacters(in: .whitespaces)
        let found = Set(shown.indices.filter { row in !words.isEmpty && shown[row].contains { $0.localizedCaseInsensitiveContains(words) } })
        return VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            if let said = MakePieceWords.shared.said[reference] {
                Text(said).font(ShellType.label).foregroundStyle(ShellInk.quiet).textSelection(.enabled)
            }
            HStack {
                if finding {
                    NativeSearchField(text: $query, prompt: "Find in this table", identifier: "make.table.find",
                                      accessibilityLabel: "Find in this table").faceInput().frame(maxWidth: 240)
                    if !words.isEmpty { Text(Self.foundLine(found.count)).foregroundStyle(ShellInk.quiet) }
                }
                Spacer()
                Button("Find", systemImage: "magnifyingglass") {
                    finding.toggle()
                    if !finding { query = "" }
                }
                Button("Copy", systemImage: "doc.on.doc") {
                    MacClipboard.copyForUser(table.text)
                }
            }.buttonStyle(.shellPlain).font(ShellType.label)
            if rowCount > 0 {
                ScrollView(.horizontal) {
                    Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                        ForEach(shown.indices, id: \.self) { row in
                            GridRow {
                                ForEach(0..<columns, id: \.self) { column in
                                    cell(shown[row], row: row, column: column, editable: changeable, found: found.contains(row),
                                         last: row == shown.count - 1)
                                }
                                if row == 0, whole {
                                    Button("Add a column") { change { $0.addColumn() } }
                                        .buttonStyle(.shellPlain).font(ShellType.label).disabled(!changeable || width >= Self.shownColumns)
                                        .help(width >= Self.shownColumns ? "This window shows \(Self.shownColumns) columns at most" : "Add a column")
                                        .padding(.horizontal, NativeAgentSpacing.sm)
                                }
                            }
                        }
                    }
                }
                .houseInset(in: RoundedRectangle(cornerRadius: ShellRadius.card, style: .continuous), fill: NativeAgentShell.quietFill)
            }
            if rowCount == 0 { NativeEmptyState(title: "This table is empty", detail: "").fixedSize(horizontal: false, vertical: true) }
            if whole {
                Button("Add a row") { change { $0.addRow() } }.buttonStyle(.shellPlain).font(ShellType.label)
                    .disabled(!changeable || rowCount >= Self.shownRows)
                    .help(rowCount >= Self.shownRows ? "This window shows \(Self.shownRows) rows at most" : "Add a row")
            } else {
                Text(Self.leftOut(rows: rowCount - shown.count, columns: width - columns)).font(ShellType.label).foregroundStyle(ShellInk.quiet)
            }
            if saving { Text("Saving…").font(ShellType.label).foregroundStyle(ShellInk.quiet) }
        }
        .padding(NativeAgentSpacing.md)
    }

    @ViewBuilder private func cell(_ fields: [String], row: Int, column: Int, editable: Bool, found: Bool, last: Bool) -> some View {
        let text = fields.indices.contains(column) ? fields[column] : ""
        let at = MakeSheetCell(row: row, column: column)
        Group {
            if editing == at {
                MakeSheetCellEditor(text: text) { edited in
                    editing = nil
                    if let edited, edited != text { change { $0.set(row: row, column: column, to: edited) } }
                }
            } else {
                Text(text.isEmpty ? " " : text)
                    .font(row == 0 ? ShellType.labelSemibold : ShellType.label.monospacedDigit())
                    .lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: 320, alignment: Self.isNumber(text) ? .trailing : .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { if editable { editing = at } }
            }
        }
        .padding(.horizontal, NativeAgentSpacing.sm).padding(.vertical, NativeAgentSpacing.xs)
        .background(found ? NativeAgentShell.softFill : row == 0 ? NativeAgentShell.quietFill : Color.clear)
        .overlay(alignment: .bottom) { if !last { Divider() } }
    }

    private func change(_ edit: (inout SheetTable) -> Void) {
        guard let before = table else { return }
        var changed = before
        edit(&changed)
        table = changed
        saving = true
        MakePieceWords.shared.said[reference] = nil
        Task {
            let words: String?
            do {
                words = try await MakePieceSave.save(appModel, reference: reference, version: version, name: file.lastPathComponent,
                                                     content: changed.text).words
                saved = true
            } catch {
                table = before
                words = error.localizedDescription
            }
            saving = false
            MakePieceWords.shared.said[reference] = words
            WorkPaneState.shared.selectedMakeVersions[reference] = nil
        }
    }

    private static func foundLine(_ rows: Int) -> String {
        rows == 0 ? "No row holds these words." : rows == 1 ? "One row holds them." : "\(rows) rows hold them."
    }

    private static func leftOut(rows: Int, columns: Int) -> String {
        let parts = [rows > 0 ? "\(rows) more \(rows == 1 ? "row" : "rows")" : nil,
                     columns > 0 ? "\(columns) more \(columns == 1 ? "column" : "columns")" : nil].compactMap { $0 }
        return parts.joined(separator: " and ") + " aren't shown, so I don't change this table here. The whole file is in Make."
    }

    private static func isNumber(_ text: String) -> Bool {
        var plain = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "")
        if let first = plain.first, "$€£¥".contains(first) { plain.removeFirst() }
        if plain.hasSuffix("%") { plain.removeLast() }
        return !plain.isEmpty && Double(plain) != nil
    }
}

@MainActor @Observable final class MakePieceWords {
    static let shared = MakePieceWords()
    var said: [String: String] = [:]
    private(set) var conflicts: [String: [String: String]] = [:]

    func conflict(_ board: String, _ element: String, mine: String?) {
        conflicts[board, default: [:]][element] = mine
        if conflicts[board]?.isEmpty == true { conflicts[board] = nil }
    }
}

enum MakePieceSave {
    @MainActor static func save(_ appModel: AppModel, reference: String, version: String, name: String, content: String) async throws
        -> (words: String?, version: String) {
        let reply = try await appModel.client.act(.deskCommand(.init(command: "save_piece", handle: reference, arguments: [
            "version": .string(version), "name": .string(name), "content": .string(content)])))
        guard case .object(let fields) = try FaceWindowReply.value(reply), case .string(let laid)? = fields["version"] else {
            throw WireFailure(code: "piece_save_unconfirmed", message: "I can't confirm the change was saved. Look at its versions in Make.",
                              cause: nil, effects: .unknown)
        }
        return (fields["words"]?.stringValue, laid)
    }
}

struct MakeSheetCell: Hashable {
    let row: Int
    let column: Int
}

private struct MakeSheetCellEditor: View {
    let text: String
    let end: (String?) -> Void
    @State private var draft = ""
    @State private var ended = false
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $draft)
            .textFieldStyle(.plain)
            .faceInput()
            .font(ShellType.label)
            .frame(minWidth: 80, maxWidth: 320)
            .focused($focused)
            .onSubmit { settle(draft) }
            .onKeyPress(.escape) {
                settle(nil)
                return .handled
            }
            .onExitCommand { settle(nil) }
            .onChange(of: focused) { _, now in if !now { settle(nil) } }
            .onAppear {
                draft = text
                DispatchQueue.main.async { focused = true }
            }
    }

    private func settle(_ words: String?) {
        guard !ended else { return }
        ended = true
        end(words)
    }
}

enum MakeSheetFile {
    @concurrent static func table(_ file: URL, delimiter: Unicode.Scalar) async throws -> SheetTable? {
        guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize else { throw CocoaError(.fileReadUnknown) }
        guard size <= MakePreviewFace.wordsLimit else { return nil }
        guard let text = String(data: try Data(contentsOf: file), encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        return SheetTable(text, delimiter: delimiter)
    }
}
