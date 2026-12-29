import AppKit
import Combine
import CoreGraphics
import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `MakeBoardView.swift` | Mac board host: wheel navigation, and element-scoped Table writes held over the saved table; a Make board's own changes, by drag, menu, key or VoiceOver, go through `MakeEdits`, and the card chosen on it is what "Ask about this" points at, and on both a card's words are laid only over the text the editor opened on, and a table write that fails leaves them on the card (`TableRefusals`) |

extension EnvironmentValues {
    @Entry var boardFillsWindow = false
    @Entry var boardPage: String? = nil
}

typealias BoardArrival = MakeArrival<BoardDocument>

extension BoardDocument: MakePiece {
    static var noun: String { "board" }
    static var spotChanged: String { "A card's text changed while you wrote, so yours was not saved." }

    private func words(_ id: String) -> String? { element(id).map { $0.string("text") ?? "" } }
    func place(_ spot: BoardSpot) -> BoardSpot? { words(spot.id) == spot.opening ? spot : nil }
    func holds(_ spot: BoardSpot, _ words: String) -> Bool { self.words(spot.id) == words }
    func nearest(_ spot: BoardSpot) -> (spot: BoardSpot, words: String, name: String?)? {
        words(spot.id).map { (BoardSpot(id: spot.id, opening: $0), $0, nil) }
    }
    static func opened(_ spot: BoardSpot) -> String? { spot.opening.isEmpty ? nil : "It read \u{201C}" + spot.opening + "\u{201D}." }
    mutating func write(_ spot: BoardSpot, _ words: String) -> Bool { setText(spot.id, words) }
}

struct BoardSpot: Equatable {
    let id: String
    let opening: String
}

struct MacTableSlice: View {
    let block: PartFace.Block
    @Environment(AppModel.self) private var appModel
    @Environment(\.quietCaptureSession) private var capture
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var textScale = BoardGeometry.macTextScale

    var body: some View {
        if capture == nil { liveSlice }
        else { Text(block.alt ?? PartFace.Block.updateNote).font(ShellType.label).foregroundStyle(ShellInk.quiet) }
    }

    private var liveSlice: some View {
        let desk = appModel.face.slot(.page("desk")).value(as: PartFaceSnapshot.self)
        return Group {
            if let table = desk?.drawnFace?.sections.compactMap(\.block).first(where: \.isStandingTable), let version = table.revision {
                PageMakeBoard(reference: BoardDocument.tableRef, version: version, cards: table.cards ?? [:], slice: (block, textScale))
            } else {
                Text(block.alt ?? PartFace.Block.updateNote).font(ShellType.label).foregroundStyle(ShellInk.quiet)
            }
        }
        .modifier(FaceObservation(demand: .key(.page("desk"))))
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.AccessibilityDisplayOptionsDidChangeMessage.name)) { _ in
            textScale = BoardGeometry.macTextScale
        }
        .onChange(of: dynamicTypeSize, initial: true) { _, _ in textScale = BoardGeometry.macTextScale }
    }
}

struct MakeReading: Equatable {
    let preview: MakePreviewFace?
    let asked: Int
}

struct MakeTold: Equatable {
    let version: String
    let issue: String?
}

struct PageMakeBoard: View {
    let reference: String
    let version: String
    var cards: [String: PartFace.Value] = [:]
    var choices: [[String: PartFace.Value]] = []
    let slice: (block: PartFace.Block, textScale: CGFloat)?
    let report: @MainActor (String?) -> Void
    @Environment(AppModel.self) private var appModel
    @Environment(\.quietCaptureSession) private var capture
    @Environment(\.boardFillsWindow) private var fillsWindow
    @State private var arrival: BoardArrival?
    @State private var failed: (version: String, words: String)?
    @State private var observed: String?
    @State private var tries = 0
    init(reference: String, version: String, cards: [String: PartFace.Value] = [:], choices: [[String: PartFace.Value]] = [],
         slice: (block: PartFace.Block, textScale: CGFloat)? = nil, report: @escaping @MainActor (String?) -> Void = { _ in }) {
        self.reference = reference; self.version = version; self.cards = cards; self.choices = choices
        self.slice = slice
        self.report = report
        let empty = reference == BoardDocument.tableRef && version == "0"
        _arrival = State(initialValue: empty ? BoardArrival(document: BoardDocument(), version: "0") : nil)
    }
    private var key: FaceKey { .makePreview(reference: reference, version: version) }
    private var preview: MakePreviewFace? { appModel.face.slot(key).value(as: MakePreviewFace.self) }
    private var issue: String? { failed?.version == version ? failed?.words : nil }
    private var told: MakeTold? {
        if shown?.version == version { return MakeTold(version: version, issue: nil) }
        return issue.map { MakeTold(version: version, issue: $0) }
    }
    private var shown: BoardArrival? {
        guard reference != BoardDocument.tableRef, arrival?.version != version, let latest = MakePieces.board(reference).latest,
              latest.version == version else { return arrival }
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
            if let slice {
                if let arrival, arrival.version == version {
                    BoardSliceView(document: arrival.document, cards: cards, ids: slice.block.ids, textScale: slice.textScale,
                                   palette: BoardPalette.paint(textScale: slice.textScale)) {
                        ShellFaceCalls.showTable(appModel, elements: slice.block.ids, version: arrival.version)
                    }
                } else if issue == nil {
                    Text(slice.block.alt ?? PartFace.Block.updateNote).font(ShellType.label).foregroundStyle(ShellInk.quiet)
                }
            } else if let capture {
                if let preview, let board = capture.held(preview)?.board {
                    MakeBoardView(reference: reference, arrival: BoardArrival(document: board, version: version), cards: cards, choices: choices, still: true)
                } else { MakeReadStatus(state: preview?.state, reading: "Reading the board…") }
            } else {
                let current = shown.map { reference == BoardDocument.tableRef || $0.version == version } == true
                if !current {
                    if let state = preview?.state, state != .ready { MakeReadStatus(state: state) }
                    else if issue == nil, observed == nil { ShellLoadingState(text: "Reading the board…") }
                }
                if let shown { MakeBoardView(reference: reference, arrival: shown, cards: cards, choices: choices).makeHeld(!current) }
            }
        }
        .frame(minHeight: slice == nil && capture == nil && shown == nil && !fillsWindow ? MakeBoardView.height : nil, alignment: .top)
        .task(id: MakeReading(preview: preview, asked: MakePieces.board(reference).asked + tries)) {
            guard capture == nil, let preview, preview.state == .ready, preview.reference == reference, preview.version == version,
                  let grant = preview.resources.first else { return }
            do {
                var read = try await BoardFile.read(grant)
                if reference != BoardDocument.tableRef { for index in read.elements.indices { read.elements[index].fields["item"] = nil } }
                try Task.checkCancellation()
                arrival = BoardArrival(document: read, version: version)
                failed = nil
            } catch is CancellationError {
            } catch { failed = (version, "I couldn't read this board: " + error.localizedDescription) }
        }
        .onChange(of: told, initial: true) { _, now in if let now { report(now.issue) } }
        .modifier(FaceObservation(demand: reference == BoardDocument.tableRef && version == "0" ? nil : .key(key), reported: $observed))
        .onDisappear { if slice == nil { MakePieceWords.shared.said[reference] = nil } }
    }
}

enum BoardFile {
    static func read(_ grant: ResourceGrant) async throws -> BoardDocument {
        let opened = try await FaceResourceAccess.resolve(grant)
        defer { if opened.scoped { opened.url.stopAccessingSecurityScopedResource() } }
        return try await read(opened.url)
    }

    @concurrent static func read(_ file: URL) async throws -> BoardDocument {
        guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize else { throw CocoaError(.fileReadUnknown) }
        guard size <= MakePreviewFace.wordsLimit else {
            throw BoardDocument.Unreadable(message: "It is over 2 MB, too large to draw here. The whole file is in Make.")
        }
        guard let text = String(data: try Data(contentsOf: file), encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        return try BoardDocument(text)
    }
}

struct MakeBoardView: View {
    @State private var activityTarget: WorkDetailTarget?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let reference: String
    let arrival: BoardArrival
    var cards: [String: PartFace.Value] = [:]
    var choices: [[String: PartFace.Value]] = []
    var still = false
    @Environment(AppModel.self) private var appModel
    @Environment(\.boardFillsWindow) private var fillsWindow
    @Environment(\.boardPage) private var boardPage
    @State private var tool: TableBoardTool = .select
    @State private var picking = false
    @State private var connectFrom: String?
    @State private var barSize = CGSize(width: 360, height: 36)
    @State private var toolsHeight: CGFloat = 50
    @State private var chosen: String?
    @State private var writing: String?
    @State private var newNote: BoardDocument.Element?
    @State private var camera: BoardCamera?
    @State private var textScale = BoardGeometry.macTextScale
    @State private var failed: Set<String> = []
    @State private var held: [String: Hold] = [:]
    @State private var chains: [String: Task<Void, Never>] = [:]
    @FocusState private var focused: Bool

    private struct Hold {
        var fields: [String: PartFace.Value]?
        var pendingText: [(id: UUID, value: PartFace.Value)] = []
        var calls = 0
        var until: Int?
        var added: Int?
        let generation = UUID()
    }

    static let height: CGFloat = 560
    static let pristineIdleInlineHeight: CGFloat = 220
    static let tableToolsInset = NativeAgentShellLayout.plateGap
    private var geometry: BoardGeometry {
        BoardGeometry(cards: reference == BoardDocument.tableRef ? cards : nil, textScale: textScale)
    }

    private func isPristineIdleInline(_ document: BoardDocument) -> Bool {
        !fillsWindow && reference == BoardDocument.tableRef && boardPage == "desk"
            && document.elements.isEmpty && newNote == nil && writing == nil
    }

    var body: some View {
        let state = MakePieces.board(reference)
        let still = self.still || (reference == BoardDocument.tableRef && boardPage != "desk")
        let older = !still && state.read > MakePieces.number(arrival.version)
        let changeable = !still && !older && state.latest != nil
        let table = reference == BoardDocument.tableRef
        let base = table ? picture : changeable ? state.drawn(over: arrival) : arrival.document
        let pristine = isPristineIdleInline(base)
        let tableFocus = fillsWindow && !still && reference == BoardDocument.tableRef ? appModel.tableFocus : nil
        let focusID = tableFocus.flatMap { focus in
            MakePieces.number(arrival.version) >= MakePieces.number(focus.version) ? focus.id : nil
        }
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            if !still {
                MakeEditsNotice(edits: state, shown: base) { held, now in
                    if table { commit([.init(.put, now.id, ["text": .string(held.words)])], openingText: now.opening, for: held.id) }
                    else { state.write(now, held.words, for: held.id, seen: state.newer, appModel: appModel) }
                }
                if table { TableRefusalsNotice { commit([$0]) } }
            }
            if older {
                Text("This is version \(arrival.version). Changes by hand go on the newest, version \(state.read).")
                    .font(ShellType.label).foregroundStyle(ShellInk.quiet)
            }
            GeometryReader { geometry in
                let camera = self.camera ?? self.geometry.fit(base, in: geometry.size)
                let placementSize = pristine ? CGSize(width: geometry.size.width, height: Self.height) : geometry.size
                ZStack(alignment: .topLeading) {
                    if fillsWindow {
                        BoardScrollPan { delta in
                            self.camera = BoardCamera(offset: CGPoint(x: camera.offset.x + delta.width, y: camera.offset.y + delta.height),
                                                      scale: camera.scale)
                        }
                    }
                    SharedBoardCanvasView(document: base, cards: cards, geometry: self.geometry,
                        palette: BoardPalette.paint(textScale: textScale), table: table, changeable: changeable, behind: older, seen: state.newer,
                        camera: camera, size: geometry.size, placementSize: placementSize, cameraOverride: $camera,
                        tool: $tool, chosen: $chosen, connectFrom: $connectFrom, writing: writing, focus: $focused,
                        failed: $failed, hidden: Set(held.keys.filter { held[$0]?.fields == nil }), edit: { act($0, state) },
                        save: { change, seen in state.change(Self.change(change), seen: seen, appModel: appModel) }, canOpen: canOpen, open: open,
                        writeNote: { writeNote($0, state) }, pointAt: { dot, inside in
                            guard inside else { NSCursor.arrow.set(); return }
                            (dot || tool == .connect || tool == .pen ? NSCursor.crosshair : tool == .note ? .iBeam : .arrow).set()
                        })
                    .overlayPreferenceValue(BoardCanvasDrawing.self) { drawing in
                        if let drawing {
                            BoardContextMenu { point in
                                guard let element = self.geometry.hit(drawing, at: camera.board(point), scale: camera.scale) else { return nil }
                                return NSHostingMenu(rootView: menuItems(element, state))
                            }
                        }
                    }
                    if let writing, let element = base.element(writing), let frame = self.geometry.frame(element) {
                        let shown = table ? camera.view(frame) : camera.view(frame).insetBy(dx: element.type == "shape" ? 6 * camera.scale : 0, dy: 0)
                        BoardWordsEditor(text: element.string("text") ?? "",
                                         font: element.boardEditorFont(table: table && element.type == "shape", textScale: textScale, zoom: camera.scale),
                                         table: table,
                                         scale: camera.scale, keepOnEscape: newNote?.id == writing,
                                         opens: { if !table { state.finishOpen = $0 } }) { words, opening in
                            self.writing = nil
                            focused = true
                            let fields: [String: PartFace.Value] = words.map { ["text": .string($0)] } ?? [:]
                            if var note = newNote, note.id == writing {
                                newNote = nil
                                guard let words, !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { chosen = nil; return }
                                note.fields.merge(fields) { _, new in new }
                                commit([.init(.put, writing, note.fields)])
                                return
                            }
                            guard let words else { return }
                            if table { commit([.init(.put, writing, fields)], openingText: opening) }
                            else { state.write(BoardSpot(id: writing, opening: opening), words, seen: state.newer, appModel: appModel) }
                        }
                        .foregroundStyle(reference == BoardDocument.tableRef ? BoardPalette.words(element.string("color"), table: true) : NativeAgentShell.text)
                        .id(reference == BoardDocument.tableRef ? writing : "")
                        .frame(width: table ? shown.width : max(shown.width, 160), height: table ? shown.height : nil, alignment: .topLeading)
                        .position(x: (table ? shown.width : max(shown.width, 160)) / 2 + shown.minX, y: shown.midY)
                    }
                    if changeable, !table { controls(state, camera: camera, size: geometry.size) }
                }
                .overlayPreferenceValue(BoardCanvasDrawing.self, alignment: .topLeading) { drawing in
                    if let drawing {
                        HouseGlassContainer(spacing: 0) {
                            ZStack(alignment: .topLeading) {
                                tableControls(camera: camera, size: geometry.size, placementSize: placementSize, document: drawing)
                            }
                        }
                    }
                }
                .onChange(of: focusID, initial: true) { _, id in
                    guard let id, let focus = appModel.tableFocus, focus.id == id else { return }
                    let slice = self.geometry.slice(base, ids: focus.elements)
                    if !slice.elements.isEmpty { self.camera = self.geometry.fit(slice, in: geometry.size, minimumScale: 0) }
                    appModel.tableFocus = nil
                }
            }
            .frame(height: fillsWindow ? nil : pristine ? Self.pristineIdleInlineHeight : Self.height)
            .houseInset(in: RoundedRectangle(cornerRadius: ShellRadius.card, style: .continuous),
                        fill: reference == BoardDocument.tableRef ? NativeAgentShell.list : NativeAgentShell.quietFill)
            .help(reference == BoardDocument.tableRef ? "" : changeable
                  ? "Drag a card to move it, its corner to size it, or its edge onto another card to join them. Double-click to write." : "")
            if state.isSaving, !still { Text("Saving…").font(ShellType.label).foregroundStyle(ShellInk.quiet) }
        }
        .onChange(of: arrival, initial: true) { _, now in
            readHolds(now.version)
            guard !still else { return }
            if table { TableRefusals.shared.arrive(now.document) }
            state.arrive(now, appModel: appModel)
        }
        .onChange(of: table ? nil : pointed(chosen, in: base)) { _, now in if !still { state.pointed = now } }
        .onChange(of: held.mapValues { $0.calls == 0 ? $0.until ?? 0 : -1 }) { _, _ in
            readHolds(arrival.version)
        }
        .onChange(of: tool) { _, now in
            if now != .card { picking = false }
            if now != .select, writing != nil { focused = true }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.AccessibilityDisplayOptionsDidChangeMessage.name)) { _ in
            textScale = BoardGeometry.macTextScale
        }
        .onChange(of: dynamicTypeSize, initial: true) { _, _ in textScale = BoardGeometry.macTextScale }
        .workDetail($activityTarget)
        .onDisappear { if reference == BoardDocument.tableRef { NSCursor.arrow.set() } else { state.pointed = nil } }
    }

    private func readHolds(_ version: String) {
        held = held.filter { $0.value.calls > 0 || ($0.value.until.map { $0 > MakePieces.number(version) } ?? false) }
    }

    @ViewBuilder private func menuItems(_ element: BoardDocument.Element, _ state: MakeEdits<BoardDocument>) -> some View {
        if canOpen(element) { Button("Open") { open(element) } }
        if let crossing = TableElementEdit.crossing(element, facts: geometry.cardFacts(element)) {
            Button(crossing.title) { act([crossing.edit], state) }
        }
        Button("Remove", role: .destructive) {
            if chosen == element.id { chosen = nil }
            if connectFrom == element.id { connectFrom = nil }
            act([.init(.remove, element.id)], state)
        }
    }

    private static func change(_ edit: BoardEdit) -> MakeEdits<BoardDocument>.Change {
        .init(words: edit.words, stands: { document in edit.needs.allSatisfy { document.element($0) != nil } }, apply: edit.apply)
    }

    private func act(_ edits: [TableElementEdit], _ state: MakeEdits<BoardDocument>) {
        guard reference != BoardDocument.tableRef else { return commit(edits) }
        for edit in edits {
            let id = edit.id, called = BoardEdit.called(id, in: state.latest?.document ?? arrival.document)
            let change = if edit.verb == .remove { BoardEdit("Removing " + called) { $0.remove(id) } } else if edit.fields["type"] != nil {
                BoardEdit("Adding to the board") { document in
                    guard document.element(id) == nil else { return false }
                    document.add(edit.arguments)
                    return true
                }
            } else {
                BoardEdit("Changing " + called, needs: [id]) { document in
                    guard let index = document.elements.firstIndex(where: { $0.id == id }) else { return false }
                    let before = document.elements[index]
                    document.elements[index].fields.merge(edit.fields) { _, new in new }
                    return document.elements[index] != before
                }
            }
            state.change(Self.change(change), seen: state.newer, appModel: appModel)
        }
    }

    private func pointed(_ id: String?, in document: BoardDocument) -> MakePointed? {
        guard let id, let element = document.element(id) else { return nil }
        let words = PartFace.oneLine(element.string("text") ?? "", limit: 400), called = BoardEdit.called(id, in: document)
        return MakePointed(place: called, words: words.isEmpty ? "\(called) (\(id)) on the board" : "The card \(id) on the board, which reads: \(words)")
    }

    private var picture: BoardDocument {
        var document = arrival.document
        for (id, hold) in held {
            guard var end = hold.fields else { _ = document.remove(id); continue }
            if let text = hold.pendingText.last?.value { end["text"] = text }
            if let index = document.elements.firstIndex(where: { $0.id == id }) {
                document.elements[index].fields.merge(end) { _, new in new }
            } else if end["type"] != nil, hold.added.map({ MakePieces.number(arrival.version) < $0 }) ?? true {
                document.elements.append(BoardDocument.Element(end.merging(["id": .string(id)]) { _, new in new }))
            }
        }
        if !still, boardPage == "desk" { TableRefusals.shared.lay(on: &document, except: Set(held.keys.filter { held[$0]?.fields == nil })) }
        if let newNote { document.elements.append(newNote) }
        return document
    }

    private func commit(_ edits: [TableElementEdit], openingText: String? = nil, for conflict: UUID? = nil) {
        let state = MakePieces.board(reference), refusals = TableRefusals.shared
        state.lays(conflict, true)
        for asked in edits {
            let id = asked.id, refused = refusals.refused(id), words = asked.verb == .put ? asked.fields["text"]?.stringValue : nil
            let saved = arrival.document.element(id)
            if asked.verb == .put, words == nil, let refused, refused.adds, !refused.trying, saved == nil {
                refusals.join(asked)
                continue
            }
            let edit = if let refused, asked.verb != .put {
                refused.checked(asked, holdsTask: saved.map { TableElementEdit.holdsTask($0, facts: geometry.cardFacts($0)) } ?? false)
            } else if let refused, words != nil { refused.with(asked) } else { asked }
            let opening = if let refused, words != nil, conflict == nil, !refused.trying { refused.opening } else { openingText }
            let keepsWords = conflict == nil && words != nil
            if keepsWords { refusals.sends(edit) }
            var fields = edit.verb == .remove ? nil : edit.fields
            let pendingText = opening == nil ? nil : fields?.removeValue(forKey: "text")
            let textID = pendingText.map { _ in UUID() }
            let addsElement = fields?["type"] != nil
            var hold = held[id] ?? Hold(fields: fields)
            if hold.fields != nil { hold.fields = fields.map { hold.fields!.merging($0) { _, new in new } } }
            if let textID, let pendingText { hold.pendingText.append((id: textID, value: pendingText)) }
            hold.calls += 1
            held[id] = hold
            let previous = chains[id], generation = hold.generation
            let previousIssue = MakePieceWords.shared.said[reference]
            chains[id] = Task {
                defer { state.lays(conflict, false) }
                await previous?.value
                guard held[id]?.generation == generation else {
                    if keepsWords { refusals.keep(edit, opening: opening, why: "The change to it before this one didn't go through.") }
                    else if asked.verb == .put, words == nil, refusals.refused(id) != nil { commit([asked]) }
                    return
                }
                var sent: (edit: TableElementEdit, opening: String?)? = (edit, opening)
                do {
                    if let refused, asked.verb == .remove || words != nil { sent = refused.next(edit, opening: opening, over: try await savedWords(id)) }
                    if let sent {
                        var arguments = sent.edit.arguments
                        if let opening = sent.opening { arguments["if_text"] = .string(opening) }
                        if let version = try await tableCall(sent.edit.verb.rawValue, arguments) {
                            held[id]?.until = max(held[id]?.until ?? version, version)
                            if addsElement { held[id]?.added = version }
                            if let pendingText { held[id]?.fields?["text"] = pendingText }
                        }
                    }
                    if asked.verb == .remove { refusals.letGo(id) } else if let words { refusals.laid(words, on: id) }
                    state.letGo(conflict)
                    if MakePieceWords.shared.said[reference] == previousIssue { MakePieceWords.shared.said[reference] = nil }
                } catch let changed as WireFailure where words != nil && changed.code == "table_text_changed" && changed.effects == .none {
                    state.stands(BoardSpot(id: id, opening: sent?.opening ?? ""), words ?? "", for: conflict)
                    if keepsWords, refusals.refused(id)?.words == words { refusals.letGo(id) }
                } catch {
                    held[id] = nil
                    chains[id] = nil
                    failed.insert(id)
                    if writing == id { writing = nil }
                    if chosen == id { chosen = nil }
                    if connectFrom == id { connectFrom = nil }
                    if keepsWords { refusals.keep(edit, opening: opening, why: error.localizedDescription) }
                    else { MakePieceWords.shared.said[reference] = error.localizedDescription }
                    return
                }
                if let textID { held[id]?.pendingText.removeAll { $0.id == textID } }
                held[id]?.calls -= 1
                if held[id]?.calls == 0 { chains[id] = nil }
            }
        }
    }

    private func savedWords(_ id: String) async throws -> String? {
        try await appModel.client.act(.deskCommand(.init(command: "table.words", handle: id, arguments: [:]))).checkedValue().stringValue
    }

    @discardableResult private func tableCall(_ action: String, _ arguments: [String: PartFace.Value]) async throws -> Int? {
        let value = try await appModel.client.act(.deskCommand(.init(
            command: action, handle: action == "open_piece" ? arguments["ref"]?.stringValue : reference,
            arguments: action == "open_piece" ? [:] : arguments))).checkedCommit().value
        let outcome = try FaceActOutcome.reply(.result(value))
        if let failure = outcome.failure { throw failure }
        guard !outcome.unresolved else {
            throw PartCallError(code: "table_change_unconfirmed", message: "I can't confirm the table changed. Look at the table before changing it again.")
        }
        if case .int(let version)? = outcome.committed?.first?.value { return Int(version) }
        return nil
    }

    private func controls(_ state: MakeEdits<BoardDocument>, camera: BoardCamera, size: CGSize) -> some View {
        let middle = CGPoint(x: size.width / 2, y: size.height / 2)
        return HouseGlassContainer(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: NativeAgentSpacing.xs) {
                    addCard(state, camera: camera, middle: middle)
                    cameraButtons(camera, middle: middle)
                }.fixedSize()
                VStack(alignment: .trailing, spacing: NativeAgentSpacing.sm) {
                    HStack(spacing: NativeAgentSpacing.xs) { addCard(state, camera: camera, middle: middle) }.fixedSize()
                    HStack(spacing: NativeAgentSpacing.xs) { cameraButtons(camera, middle: middle) }.fixedSize()
                }
                VStack(alignment: .trailing, spacing: NativeAgentSpacing.sm) {
                    HStack(spacing: NativeAgentSpacing.xs) { addCard(state, camera: camera, middle: middle) }.fixedSize()
                    HStack(spacing: NativeAgentSpacing.xs) { cameraButtons(camera, middle: middle) }.labelStyle(.iconOnly).fixedSize()
                }
            }
            .buttonStyle(.shellPlain)
            .font(ShellType.label)
            .padding(NativeAgentSpacing.sm)
            .houseSurface(in: RoundedRectangle(cornerRadius: ShellRadius.card, style: .continuous))
        }
        .padding(Self.tableToolsInset)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func addCard(_ state: MakeEdits<BoardDocument>, camera: BoardCamera, middle: CGPoint) -> some View {
        Menu {
            ForEach(BoardPalette.names, id: \.self) { name in
                Button(name.prefix(1).uppercased() + name.dropFirst()) {
                    let note = SharedBoardCanvasView.note(color: name, at: camera.board(middle),
                                                          in: arrival.document, geometry: geometry)
                    writeNote(note, state)
                }
            }
        } label: { Label("Add a card", systemImage: "plus") }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
    }

    @ViewBuilder private func cameraButtons(_ camera: BoardCamera, middle: CGPoint) -> some View {
        Button { self.camera = camera.zoomed(by: BoardCamera.zoomOutFactor, at: middle) } label: {
            Label("Zoom out", systemImage: "minus.magnifyingglass")
        }.help("Make the board smaller.")
        Text("\(Int((camera.scale * 100).rounded()))%").monospacedDigit().foregroundStyle(ShellInk.quiet).fixedSize()
            .padding(.horizontal, NativeAgentSpacing.xs)
        Button { self.camera = camera.zoomed(by: BoardCamera.zoomInFactor, at: middle) } label: {
            Label("Zoom in", systemImage: "plus.magnifyingglass")
        }.help("Make the board larger.")
        Button { self.camera = nil } label: {
            Label("Fit", systemImage: "arrow.up.left.and.arrow.down.right")
        }.help("Reset the board view.")
    }

    @ViewBuilder private func tableControls(
        camera: BoardCamera, size: CGSize, placementSize: CGSize, document: BoardDocument
    ) -> some View {
        let middle = CGPoint(x: size.width / 2, y: size.height / 2)
        TableBoardTools(tool: $tool, picking: $picking, choices: choices, percent: Int((camera.scale * 100).rounded()), choose: { choice in
            guard let edit = SharedBoardCanvasView.linkedCard(choice, camera: camera, size: placementSize,
                                                               document: document, geometry: geometry) else { return }
            self.camera = camera
            commit([edit])
            chosen = edit.id; picking = false; tool = .select
        }, zoom: { self.camera = camera.zoomed(by: $0, at: middle) }, fit: { self.camera = nil },
           popOut: fillsWindow ? nil : { ShellFaceCalls.showTable(appModel) }).padding(Self.tableToolsInset)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { toolsHeight = $0 }
        if let chosen, let element = document.element(chosen), writing == nil,
           let frame = geometry.elementFrame(element, in: document) {
            let shown = camera.view(frame)
            let room = CGRect(x: 8, y: toolsHeight + 8, width: max(0, size.width - 16), height: max(0, size.height - toolsHeight - 16))
            let x = shown.midX - barSize.width / 2
            let above = CGRect(x: x, y: shown.minY - barSize.height - 8, width: barSize.width, height: barSize.height)
            let below = CGRect(x: x, y: shown.maxY + 8, width: barSize.width, height: barSize.height)
            let others = document.elements.filter { $0.id != chosen }.compactMap(geometry.frame).map { camera.view($0) }
            let candidates = [above, below].map { WindowFrame.fit($0, in: room) }
            let place = candidates.first { candidate in
                !candidate.intersects(shown) && !others.contains { $0.intersects(candidate) }
            } ?? candidates[shown.midY > room.midY ? 0 : 1]
            elementTools(element).fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { barSize = $0 }
                .padding(.horizontal, 8)
                .position(x: place.midX, y: place.midY)
        }
    }

    private func elementTools(_ element: BoardDocument.Element) -> some View {
        let id = element.id
        let pointer = element.string("item") != nil || element.string("piece") != nil
        let crossing = TableElementEdit.crossing(element, facts: geometry.cardFacts(element))
        return TableElementTools(starting: connectFrom == id, connectable: element.type == "shape", colours: element.type == "shape" && !pointer,
                                 color: element.string("color"), recolor: { color in
            commit([.init(.put, id, ["color": .string(color)])])
        }, cross: crossing.map { crossing in (title: crossing.title, act: { commit([crossing.edit]) }) }, connect: { tool = .connect; connectFrom = id }, remove: {
            chosen = nil
            if connectFrom == id { connectFrom = nil }
            commit([.init(.remove, id)])
        }, open: pointer && canOpen(element) ? { open(element) } : nil)
    }

    private func canOpen(_ element: BoardDocument.Element) -> Bool {
        guard ["shape", "text", "container"].contains(element.type) else { return false }
        if reference == BoardDocument.tableRef, let piece = element.string("piece") {
            return piece.hasPrefix("make:") && piece.count > "make:".count
        }
        return true
    }

    private func open(_ element: BoardDocument.Element) {
        if reference == BoardDocument.tableRef, let item = element.string("item") {
            Task {
                do { _ = try await MacFaceLinks.follow("page:desk/" + item, appModel: appModel) { activityTarget = WorkDetailTarget(reference: $0) } }
                catch { MakePieceWords.shared.said[reference] = error.localizedDescription }
            }
        } else if reference == BoardDocument.tableRef, let piece = element.string("piece"), piece.hasPrefix("make:") {
            let ref = String(piece.dropFirst("make:".count))
            Task {
                do {
                    try await tableCall("open_piece", ["ref": .string(ref)])
                    MakePieceWords.shared.said[reference] = nil
                }
                catch { MakePieceWords.shared.said[reference] = error.localizedDescription }
            }
        } else { writing = element.id }
    }

    private func writeNote(_ note: BoardDocument.Element, _ state: MakeEdits<BoardDocument>) {
        if reference == BoardDocument.tableRef { newNote = note }
        else {
            state.change(.init(words: "Adding a card", apply: { document in
                document.add(note.fields)
                return true
            }), seen: state.newer, appModel: appModel)
        }
        chosen = note.id
        writing = note.id
    }
}

private struct BoardContextMenu: NSViewRepresentable {
    let menuAt: (CGPoint) -> NSMenu?
    func makeNSView(context: Context) -> MenuView { MenuView() }
    func updateNSView(_ view: MenuView, context: Context) { view.menuAt = menuAt }

    final class MenuView: NSView {
        var menuAt: ((CGPoint) -> NSMenu?)?
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent, event.type == .rightMouseDown
                    || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) else { return nil }
            return super.hitTest(point)
        }
        override func menu(for event: NSEvent) -> NSMenu? { menuAt?(convert(event.locationInWindow, from: nil)) }
    }
}

private struct BoardScrollPan: NSViewRepresentable {
    let pan: (CGSize) -> Void
    func makeNSView(context: Context) -> WheelView { WheelView() }
    func updateNSView(_ view: WheelView, context: Context) { view.pan = pan }
    static func dismantleNSView(_ view: WheelView, coordinator: ()) { view.removeMonitor() }

    final class WheelView: NSView {
        var pan: ((CGSize) -> Void)?
        private var monitor: Any?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let window = self.window, let content = window.contentView, event.window === window,
                      !self.isHiddenOrHasHiddenAncestor,
                      self.visibleRect.contains(self.convert(event.locationInWindow, from: nil)) else { return event }
                var target = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow)
                while let view = target {
                    if view is NSTextView || view is NSTextField { return event }
                    target = view.superview
                }
                self.scrollWheel(with: event)
                return nil
            }
        }
        override func scrollWheel(with event: NSEvent) {
            let factor: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
            pan?(CGSize(width: event.scrollingDeltaX * factor, height: event.scrollingDeltaY * factor))
        }
        func removeMonitor() {
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        }
    }
}
