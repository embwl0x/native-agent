import CoreGraphics
import Foundation
import NativeAgentShared
import Observation
import SwiftUI
// Blueprint: | `MobileDeskBoard.swift` | Table board drawing, note edits and settlement |

struct MobileDeskBoard: View {
    let document: BoardDocument
    let table: PartFace.Block
    var focus: [String]? = nil
    let push: (MobileFaceDestination) -> Void
    @ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 1
    @State private var camera: BoardCamera?
    @State private var chosen: String?
    @State private var connectFrom: String?
    @State private var tool: TableBoardTool = .select
    @State private var viewer = UUID()
    @State private var showingNote = false
    @FocusState private var focused: Bool

    private struct Note {
        let id: String
        let opening: String
        let newFields: [String: PartFace.Value]?
    }

    fileprivate struct NoteWords: FaceDraftWords {
        let opening: String
        var draft: String
        var draftWords: String? { draft == opening ? nil : draft }
    }

    private struct PendingEdit {
        let messageID: String
        var answered: Bool
        let edit: TableElementEdit
        let revision: Int
        let crossing: BoardDocument.Element?
        let earlierIssues: [String]
        let unsent: [String]
        let earlierEffects: FaceEffects

        func matches(_ table: PartFace.Block) throws -> Bool {
            guard let text = table.text, let version = table.revision.flatMap(Int.init), version >= revision else { return false }
            let element = try BoardDocument(text).element(edit.id)
            switch edit.verb {
            case .put:
                guard version > revision, let element else { return false }
                return edit.fields.allSatisfy { element.fields[$0.key] == $0.value }
            case .remove: return version > revision && element == nil
            case .cross:
                guard let crossing, let element else { return false }
                if case .object(let facts)? = table.cards?[edit.id], TableElementEdit.holdsTask(element, facts: facts) {
                    return facts["crossed"] == .bool(true)
                }
                if let meant = edit.fields["crossed"] { return (element.fields["crossed"] == .bool(true)) == (meant == .bool(true)) }
                return version > revision && (element.fields["crossed"] == .bool(true)) != (crossing.fields["crossed"] == .bool(true))
            }
        }
    }

    private static let noteKey = "[table-note]"
    fileprivate static let noteWordsKey = "[table-note-words]"
    private static let versionKey = "[table-version]"
    private let sync = iCloudSyncEngine.shared
    private var session: FacePageSession { sync.pageSessions.page("desk") }
    private var operations: [FacePageSession.Operation] {
        session.operations.values.filter { $0.item.section == "[table]" }.sorted { $0.item.row < $1.item.row }
    }
    private func pending(_ item: FaceItemID) -> PendingEdit? { session.drafts.value(item.row, seed: nil as PendingEdit?) }
    private var locked: Set<String> { Set(operations.compactMap { pending($0.item)?.edit.id }) }
    private var note: Note? {
        get { session.drafts.value(Self.noteKey, seed: nil as Note?) }
        nonmutating set {
            if let newValue {
                session.drafts.set(NoteWords(opening: newValue.opening, draft: newValue.opening), for: Self.noteWordsKey)
                session.drafts.set(newValue, for: Self.noteKey)
            } else { Self.putAway(in: session) }
        }
    }

    private static func putAway(in session: FacePageSession) {
        session.drafts.clear(noteKey)
        session.drafts.clear(noteWordsKey)
    }

    private var cards: [String: PartFace.Value] { table.cards ?? [:] }
    private var geometry: BoardGeometry { BoardGeometry(cards: cards, textScale: textScale) }
    private var version: Int? { table.revision.flatMap(Int.init) }
    private var awaiting: Int { session.drafts.value(Self.versionKey, seed: -1) }
    private var sending: Bool { operations.contains { $0.outcome == nil } }
    private var changeable: Bool {
        version != nil && !sending && awaiting <= (version ?? -1) && !operations.contains { pending($0.item)?.answered == false }
    }

    static var unavailable: String {
        iCloudSyncEngine.shared.faces["desk"]?.error?.message ?? "The table hasn't reached this \(PhoneDevice.name) yet."
    }

    static var standingTable: PartFace.Block? {
        iCloudSyncEngine.shared.faces["desk"]?.drawnFace?.sections.compactMap(\.block).first(where: \.isStandingTable)
    }

    static var takesMarkStates: Bool {
        guard let text = standingTable?.text, let document = try? BoardDocument(text) else { return false }
        return document.fields["marks"] == .int(1)
    }

    static func drawing<Content: View>(_ table: PartFace.Block?, unavailable: String,
                                       @ViewBuilder content: (BoardDocument, PartFace.Block) -> Content) -> AnyView {
        func note(_ words: String) -> AnyView {
            AnyView(Text(words).font(.callout).foregroundStyle(AlivePalette.secondary).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true))
        }
        guard let table, let text = table.text else { return note(unavailable) }
        do { return AnyView(content(try BoardDocument(text), table)) }
        catch { return note("I couldn't read the table that reached this \(PhoneDevice.name). Open NativeAgent on your Mac so it can send it again.") }
    }

    static func palette(textScale: CGFloat) -> BoardPainter.Palette {
        BoardPainter.Palette(fill: { Self.ink($0).opacity(0.16) }, words: { _, _ in .primary },
            line: Self.ink, cardFill: AlivePalette.room, cardStroke: AlivePalette.hairline, caption: .system(size: 11 * textScale))
    }

    var body: some View {
        let geometry = self.geometry
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { bounds in
                let size = bounds.size
                let target = geometry.slice(document, ids: focus)
                let camera = self.camera ?? geometry.fit(target, in: size, minimumScale: 0)
                ZStack(alignment: .topLeading) {
                    SharedBoardCanvasView(document: document, cards: cards, geometry: geometry,
                        palette: Self.palette(textScale: textScale), table: true, changeable: changeable && note == nil,
                        camera: camera, size: size, placementSize: size, cameraOverride: $camera,
                        tool: $tool, chosen: $chosen, connectFrom: $connectFrom, focus: $focused,
                        locked: locked, edit: commit, canOpen: canOpen, open: open, writeNote: { editNote($0, adding: true) })
                    tools(camera: camera, size: size, geometry: geometry).padding(8)
                    if let element = chosen.flatMap(document.element) {
                        elementActions(element)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                            .padding(8)
                    }
                }
            }
            .clipped()
            VStack(alignment: .leading, spacing: 8) {
                if note != nil { Button("Open note draft") { showingNote = true } }
                editStatus
            }
            .padding(.horizontal, AliveMetrics.pageInset)
        }
        .onAppear { session.attach(viewer) }
        .onDisappear { session.detach(viewer) }
        .onChange(of: focus) { _, _ in camera = nil }
        .onChange(of: version, initial: true) { _, version in
            if awaiting >= 0, let version, version >= awaiting { session.drafts.clear(Self.versionKey) }
            if let chosen, document.element(chosen) == nil, note == nil { self.chosen = nil }
            if let connectFrom, document.element(connectFrom) == nil { self.connectFrom = nil }
        }
        .onChange(of: note?.id) { _, id in
            if id == nil { showingNote = false }
        }
        .sheet(isPresented: $showingNote, onDismiss: { focused = true }) {
            if let note { noteEditor(note) }
        }
    }

    private func noteEditor(_ note: Note) -> some View {
        MobileTableNote(drafts: session.drafts, opening: note.opening, isNew: note.newFields != nil, holdsWords: sending || locked.contains(note.id),
                        canSave: changeable && !locked.contains(note.id), canCancel: !sending, cancel: { self.note = nil }, save: { save(note) }) {
            ForEach(operations.filter { $0.submission.value == note.id }, id: \.item) { editStatus($0) }
        }
    }

    @ViewBuilder private var editStatus: some View {
        ForEach(operations, id: \.item) { editStatus($0) }
        if awaiting > (version ?? -1) {
            Text("Waiting for the Mac’s table").font(.caption).foregroundStyle(AlivePalette.secondary)
        }
    }

    @ViewBuilder private func editStatus(_ operation: FacePageSession.Operation) -> some View {
        if operation.outcome == nil || operation.checking {
            Button(operation.cancelling ? "Cancelling wait…" : "Cancel waiting") { session.cancel(operation.item) }
                .disabled(operation.cancelling)
        } else if operation.outcome?.unresolved == true, let pending = pending(operation.item) {
            Button(pending.answered ? "Check table" : "Resume waiting") {
                let session = self.session
                session.check(operation.item, door: ClosureFaceDoor(open: { _ in }) {
                    await Self.checkReply(pending, key: operation.item.row, in: session, noteID: $0.value)
                })
            }
            if pending.answered, let draft = pending.edit.fields["text"]?.stringValue {
                Text(draft).textSelection(.enabled)
            }
        }
        if let issue = operation.outcome?.failure?.message {
            Text(issue).font(.callout).foregroundStyle(AlivePalette.trouble).textSelection(.enabled)
        }
    }

    private func tools(camera: BoardCamera, size: CGSize, geometry: BoardGeometry) -> some View {
        HStack(spacing: 0) {
            ForEach([TableBoardTool.select, .note, .pen, .connect], id: \.self) { option in
                Button { tool = tool == option ? .select : option; focused = true } label: {
                    toolLabel(option.rawValue, systemImage: option.symbol)
                        .background(tool == option ? AlivePalette.pressedFill : .clear, in: Circle())
                }.disabled(!changeable || note != nil)
            }
            if let choices = table.choices, !choices.isEmpty {
                Menu {
                    ForEach(choices.indices, id: \.self) { index in
                        let choice = choices[index]
                        if let label = choice["label"]?.stringValue {
                            Button(label) {
                                guard let edit = SharedBoardCanvasView.linkedCard(choice, camera: camera, size: size,
                                                                                   document: document, geometry: geometry) else { return }
                                self.camera = camera
                                tool = .select
                                commit([edit])
                            }
                        }
                    }
                } label: { toolLabel("Card", systemImage: TableBoardTool.card.symbol) }
                    .disabled(!changeable || note != nil)
            }
            Button { self.camera = nil } label: { toolLabel("Fit", systemImage: "arrow.up.left.and.arrow.down.right") }
        }
        .buttonStyle(.plain)
        .aliveGlass(in: Capsule())
    }

    private func elementActions(_ element: BoardDocument.Element) -> some View {
        HStack(spacing: 0) {
            if canOpen(element) {
                Button { open(element) } label: { toolLabel("Open", systemImage: "arrow.up.forward.square") }
            }
            if let crossing = TableElementEdit.crossing(element, facts: geometry.cardFacts(element)) {
                Button { commit([crossing.edit]) } label: {
                    toolLabel(crossing.title, systemImage: crossing.title == "Uncross" ? "arrow.uturn.backward" : "checkmark")
                }
            }
            Button(role: .destructive) {
                chosen = nil
                if connectFrom == element.id { connectFrom = nil }
                commit([.removal(element, facts: geometry.cardFacts(element))])
            } label: { toolLabel("Remove", systemImage: "trash") }
        }
        .buttonStyle(.plain)
        .aliveGlass(in: Capsule())
        .disabled(!changeable || note != nil || locked.contains(element.id))
    }

    private func toolLabel(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage).labelStyle(.iconOnly)
            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()).accessibilityLabel(Text(title))
    }

    private func canOpen(_ element: BoardDocument.Element) -> Bool {
        let facts = geometry.cardFacts(element)
        if facts["alias"]?.stringValue != nil { return true }
        return facts["title"] == nil && ["shape", "text", "container"].contains(element.type)
    }

    private func open(_ element: BoardDocument.Element) {
        if let item = geometry.cardFacts(element)["alias"]?.stringValue { push(.item(page: "desk", item: item)) }
        else { editNote(element, adding: false) }
    }

    private func editNote(_ element: BoardDocument.Element, adding: Bool) {
        guard note == nil, !locked.contains(element.id) else { return }
        let opening = element.string("text") ?? ""
        note = Note(id: element.id, opening: opening,
            newFields: adding ? element.fields.filter { $0.key != "id" } : nil)
        showingNote = true
    }

    private func save(_ note: Note) {
        guard let current = self.note, current.id == note.id else { return }
        var fields = note.newFields ?? [:]
        fields["text"] = .string(session.drafts.value(Self.noteWordsKey, seed: NoteWords(opening: note.opening, draft: note.opening)).draft)
        commit([.init(.put, note.id, fields)], note: current)
    }

    private func commit(_ edits: [TableElementEdit]) { commit(edits, note: nil) }

    private func commit(_ edits: [TableElementEdit], note: Note?) {
        let ids = edits.map(\.id)
        guard changeable, let version, let first = edits.first, locked.isDisjoint(with: ids) else { return }
        let session = self.session
        let item = FaceItemID(section: "[table]", row: "[table-edit]" + ids.joined(separator: ","))
        let crossing = first.verb == .cross ? document.element(first.id) : nil
        let door = ClosureFaceDoor(open: { _ in }) { _ in
            await Self.send(edits, note: note, key: item.row, revision: version, crossing: crossing, in: session)
        }
        let action = first.verb.rawValue
        session.submit(item, row: item.row, action: action, value: note?.id,
                       call: .init(action, first.arguments), door: door)
    }

    private static func send(_ edits: [TableElementEdit], note: Note?, key: String, revision: Int, crossing: BoardDocument.Element?,
                             in session: FacePageSession) async -> FaceActOutcome {
        let sync = iCloudSyncEngine.shared
        var issues: [String] = []
        var effects: FaceEffects = .none
        for (index, edit) in edits.enumerated() {
            if Task.isCancelled {
                issues += unsentWords(edits[index...].map(\.id))
                break
            }
            var messageID: String?
            var answered = false
            do {
                let opening = note.flatMap { $0.newFields == nil ? $0.opening : nil }
                let id = try await sync.sendTableEdit(edit, openingText: opening) { messageID = $0 }
                messageID = id
                let response = try await sync.awaitResponse(msgId: id, expectedAction: edit.verb.rawValue)
                answered = true
                retainVersion(try sync.tableEditVersion(response), in: session)
                effects = .known
            } catch {
                let words = error is CancellationError ? "Stopped waiting for the Mac’s reply."
                    : TurnSecretRedactor.redactDisplayText(error.localizedDescription)
                if let refusal = error as? WireFailure, refusal.effects == .none {
                    issues.append("\(edit.id): \(words)")
                    continue
                }
                let unsent = edits.dropFirst(index + 1).map(\.id)
                if let messageID, (error as? WireFailure)?.effects != .known {
                    session.drafts.set(PendingEdit(messageID: messageID, answered: answered, edit: edit, revision: revision, crossing: crossing,
                        earlierIssues: issues, unsent: unsent, earlierEffects: effects), for: key)
                    if answered, note != nil { putAway(in: session) }
                    return outcome(issues + ["\(edit.id): \(words)"] + unsentWords(unsent), effects: .unknown)
                }
                issues += ["\(edit.id): \(words)"] + unsentWords(unsent)
                if (error as? WireFailure)?.effects == .known { effects = .known }
                break
            }
        }
        if issues.isEmpty, note != nil { putAway(in: session) }
        if effects == .known, !Task.isCancelled { await sync.refreshPages() }
        return outcome(issues, effects: effects)
    }

    private static func checkReply(_ original: PendingEdit, key: String, in session: FacePageSession, noteID: String?) async -> FaceActOutcome {
        var pending = original
        let sync = iCloudSyncEngine.shared
        var issues = pending.earlierIssues
        var effects = pending.earlierEffects
        do {
            if !pending.answered {
                let response = try await sync.awaitResponse(msgId: pending.messageID, expectedAction: pending.edit.verb.rawValue)
                pending.answered = true
                session.drafts.set(pending, for: key)
                retainVersion(try sync.tableEditVersion(response), in: session)
            } else {
                guard await sync.refreshPages(), let table = standingTable, try pending.matches(table) else {
                    return outcome(issues + ["\(pending.edit.id): The committed table has not confirmed the requested change."]
                        + unsentWords(pending.unsent), effects: .unknown)
                }
                try await sync.retirePendingCloudKitAction(msgId: pending.messageID)
            }
            if let noteID, session.drafts.value(noteKey, seed: nil as Note?)?.id == noteID { putAway(in: session) }
            effects = .known
        } catch let refusal as WireFailure where refusal.effects != .unknown {
            issues.append("\(pending.edit.id): \(TurnSecretRedactor.redactDisplayText(refusal.message))")
            if refusal.effects == .known { effects = .known }
        } catch {
            let words = error is CancellationError ? "Stopped waiting for the Mac’s reply."
                : TurnSecretRedactor.redactDisplayText(error.localizedDescription)
            if pending.answered, let noteID,
               session.drafts.value(noteKey, seed: nil as Note?)?.id == noteID { putAway(in: session) }
            return outcome(issues + ["\(pending.edit.id): \(words)"] + unsentWords(pending.unsent), effects: .unknown)
        }
        if !original.answered, effects == .known, !Task.isCancelled { await sync.refreshPages() }
        session.drafts.clear(key)
        let settled = outcome(issues + unsentWords(pending.unsent), effects: effects)
        return .init(failure: settled.failure, effects: effects, accepted: true)
    }

    private static func retainVersion(_ version: Int?, in session: FacePageSession) {
        guard let version, version > (standingTable?.revision.flatMap(Int.init) ?? -1),
              version > session.drafts.value(versionKey, seed: -1) else { return }
        session.drafts.set(version, for: versionKey)
    }

    private static func unsentWords(_ ids: [String]) -> [String] {
        ids.isEmpty ? [] : ["Not submitted: \(ids.joined(separator: ", "))."]
    }

    private static func outcome(_ issues: [String], effects: FaceEffects) -> FaceActOutcome {
        let failure = issues.isEmpty ? nil : WireFailure(code: "table_edit", message: issues.joined(separator: "\n"), cause: nil, effects: effects)
        return .init(failure: failure, effects: effects, accepted: failure == nil)
    }

    nonisolated private static func ink(_ color: String?) -> Color {
        switch BoardDocument.PaintColor(name: color) {
        case .green: .green
        case .yellow: .yellow
        case .purple: .purple
        case .blue: .blue
        case .peach: .orange
        case .white: .gray
        case .ink, nil: .primary
        }
    }
}

private struct MobileTableNote<Status: View>: View {
    private static var most: Int { 2_000 }

    let drafts: FaceEditDrafts
    let opening: String
    let isNew: Bool
    let holdsWords: Bool
    let canSave: Bool
    let canCancel: Bool
    let cancel: () -> Void
    let save: () -> Void
    @ViewBuilder let status: Status

    var body: some View {
        let words = drafts.value(MobileDeskBoard.noteWordsKey, seed: MobileDeskBoard.NoteWords(opening: opening, draft: opening)).draft
        NavigationStack {
            TextEditor(text: Binding(get: { words }, set: { write($0) }))
                .disabled(holdsWords)
                .accessibilityLabel("Note text")
                .padding()
                .safeAreaInset(edge: .bottom) {
                    VStack(alignment: .leading) {
                        if words.count > Self.most {
                            Text("Table notes can have up to 2,000 characters.").font(.callout)
                        }
                        status
                    }
                    .padding(.horizontal)
                }
                .navigationTitle("Table note")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel).disabled(!canCancel) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save", action: save)
                            .disabled(!canSave || words == opening || words.count > Self.most
                                || (isNew && words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                    }
                }
        }
    }

    private func write(_ words: String) {
        guard drafts.value(MobileDeskBoard.noteWordsKey, seed: nil as MobileDeskBoard.NoteWords?) != nil else { return }
        drafts.set(MobileDeskBoard.NoteWords(opening: opening, draft: words), for: MobileDeskBoard.noteWordsKey)
    }
}
