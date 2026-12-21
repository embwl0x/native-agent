import Foundation
import Observation
// Blueprint: | `FacePageSession.swift` | Door-held edits, document demands and subject-owned operations above disposable rows; on a conversation pane (its host hands the session the presentation it draws: version, page revision, face), an act that hands the face's values onward (an ask, Send or Keep) first sets each edit still pending in the pane's own setters, found under the section identity the face draws them with (`FaceView.drawnID`) (text fields, folded or filtered or not, and pane forms, through the form's own validation), one at a time, each from the revision the last one published, checking before each step that the same presentation still holds that control, then acts at the newest revision; any other setter's draft waits for the user's own submission, protected entry is never touched, and an edit not taken keeps every draft and sends nothing; and a `pane.set` slider's moves sent while dragging at the Mac: one in flight, the next only after it was accepted and the page's revision moved, the release by the same rule, a failure settled as the release's; and the page's drawing (`FaceDrawing`: its drawn sections and each control's measured width, observed per control so only a row that reads its control's width is redrawn by it), which `FacePageSessions` hands to every session it makes for that page and keeps for the dozen pages shown last, so what the page drew outlives an idle session's release, with the width its pages last measured (`FaceColumn`) shared by all of them; the rows built now, and the row a keyboard move waits on to take the focus when it is built; and which rows' details are open (`Fold.detail`) |

public struct FaceItemID: Hashable, Sendable {
    public let section: String
    public let row: String
    let block: Bool
    public init(section: String, row: String, block: Bool = false) { self.section = section; self.row = row; self.block = block }
    var stateKey: String { block ? row : section + "\u{0}" + row }
}

enum FaceFocus: Hashable {
    case row(FaceItemID), control(FaceItemID), action(FaceItemID, String), actionMenu(FaceItemID), filter
    var item: FaceItemID? {
        switch self {
        case .row(let item), .control(let item), .action(let item, _), .actionMenu(let item): item
        case .filter: nil
        }
    }
}

@MainActor @Observable public final class FacePageSession {
    public let drafts = FaceEditDrafts()
    public let documents = FaceDocumentReads()
    public let collections = FaceCollectionReads()
    public let children = FacePageSessions()
    @ObservationIgnored public var scrollAnchor: FaceItemID?
    let drawing: FaceDrawing
    var width: CGFloat {
        get { drawing.column.width }
        set { drawing.column.width = newValue }
    }
    static let foldAfter = 8
    public var selection: FaceItemID?
    var filter = ""
    var showsFilter = false
    public struct Operation {
        public let submission: FaceActSubmission
        public let item: FaceItemID
        public var outcome: FaceActOutcome?
        public var cancelling = false
        public var checking = false
        fileprivate var editRevision: UUID?
        fileprivate var formEdits: [String: (key: String, revision: UUID?)] = [:]
        fileprivate var task: Task<Void, Never>?
    }

    @MainActor @Observable final class RowState {
        var operation: Operation?
        var refusal: WireFailure?
        var formErrors: [String: String] = [:]
    }

    enum Fold: Hashable, Sendable {
        case section(String), more(String), row(FaceItemID), detail(FaceItemID)
    }
    @ObservationIgnored private var openFolds: Set<Fold> = []

    subscript(open fold: Fold) -> Bool {
        get {
            access(keyPath: \.[open: fold])
            return openFolds.contains(fold)
        }
        set {
            withMutation(keyPath: \.[open: fold]) {
                if newValue { _ = openFolds.insert(fold) } else { _ = openFolds.remove(fold) }
            }
        }
    }

    @ObservationIgnored private var rows: [String: RowState] = [:]
    @ObservationIgnored private var mounted: [FaceItemID: Int] = [:]
    @ObservationIgnored var awaitedFocus: FaceItemID?

    func mounts(_ item: FaceItemID) -> Bool { mounted[item] != nil }

    func mount(_ item: FaceItemID) -> Bool {
        mounted[item, default: 0] += 1
        guard awaitedFocus == item else { return false }
        awaitedFocus = nil
        return true
    }

    func unmount(_ item: FaceItemID) {
        guard let count = mounted[item] else { return }
        mounted[item] = count > 1 ? count - 1 : nil
    }

    private struct Drag {
        var seen: String?
        var flight: (id: UUID, revision: String)?
        var replied = false
        var sent: String?
        var pending: (value: String, call: PartFace.Call, door: any FaceDoor)?
        var final = false
        var failed = false
    }
    @ObservationIgnored private var drags: [String: Drag] = [:]

    public struct Presented: Equatable {
        public let version: String?
        public let revision: String?
        public let face: PartFace
        public init(version: String?, revision: String?, face: PartFace) {
            self.version = version; self.revision = revision; self.face = face
        }
    }

    private enum Edit: Hashable { case field(FaceItemID), form(FaceItemID) }

    static let handsOnValues: Set<String> = [PartFace.Ask.action, "pane.send", "pane.keep"]
    @ObservationIgnored public var presented: Presented? {
        didSet {
            let waiting = arrivals
            arrivals = []
            waiting.forEach { $0.resume() }
        }
    }
    @ObservationIgnored private var arrivals: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var settling: Set<String> = []

    private static func owned(_ call: PartFace.Call?, _ field: String, _ id: String) -> Bool {
        call?.action == "pane.set" && call?.args[field] == .string(id)
    }

    private static func unsettled(_ why: String) -> WireFailure {
        WireFailure(code: "edits_unsettled", message: "Your edits were not all set (" + why + "), so nothing was sent; the fields keep what you wrote.",
                    cause: nil, effects: .none)
    }

    private func paneForm(_ block: PartFace.Block) -> PartFace.Action? {
        guard block.kind == "form", block.protected != true, block.fields?.contains(where: { $0.kind == "secret" }) != true else { return nil }
        let owned = (block.submit ?? []).filter { Self.owned($0.call, "pane_form", block.key) && $0.unavailable == nil && $0.runs(from: FaceView.door) }
        return owned.first { $0.role == .primary } ?? owned.first
    }

    private static func drawn(_ face: PartFace) -> [PartFace.Section] {
        face.sections.map { section in
            var scoped = section
            scoped.id = FaceView.drawnID(section, scope: "face")
            return scoped
        }
    }

    private func edits(_ face: PartFace) -> [Edit] {
        Self.drawn(face).flatMap { section -> [Edit] in
            let fields: [Edit] = section.allRows.compactMap { row in
                guard let control = row.control, let text = control.text, Self.owned(control.call, "pane_row", row.id) else { return nil }
                let item = FaceItemID(section: section.id, row: row.id)
                return drafts.revision(draftKey(item)) != nil && drafts.value(draftKey(item), seed: text) != text ? .field(item) : nil
            }
            guard let block = section.block, paneForm(block) != nil, formEdited(block, section: section.id) else { return fields }
            return fields + [.form(FaceItemID(section: section.id, row: block.key, block: true))]
        }
    }

    private func arrival() async {
        await withCheckedContinuation { arrivals.append($0) }
    }

    private func settleEdits(version: String?, door: any FaceDoor) async -> WireFailure? {
        var tried: Set<Edit> = []
        while true {
            guard let now = presented, now.version == version else { return Self.unsettled("the pane was shown again or closed meanwhile") }
            guard let edit = edits(now.face).first(where: { !tried.contains($0) }) else { return nil }
            tried.insert(edit)
            let item: FaceItemID
            switch edit {
            case .field(let field):
                item = field
                guard !held(field),
                      let row = Self.drawn(now.face).first(where: { $0.id == field.section })?.allRows.first(where: { $0.id == field.row }),
                      let control = row.control, let text = control.text else { return Self.unsettled("a field changed under you") }
                if control.confirm?.isEmpty == false { return Self.unsettled("\u{201C}\(row.title)\u{201D} asks you to confirm its edit first") }
                let value = drafts.value(draftKey(field), seed: text)
                guard let call = control.settingCall(value) else { return Self.unsettled("\u{201C}\(row.title)\u{201D} does not take that value") }
                submit(field, row: row.id, action: "set", value: value, call: call, door: door, expectedPageRevision: now.revision)
            case .form(let form):
                item = form
                guard let section = Self.drawn(now.face).first(where: { $0.id == form.section }), let block = section.block,
                      block.key == form.row, let action = paneForm(block) else { return Self.unsettled("a form changed under you") }
                guard submitForm(block, section: section.id, action: action, door: door) else { return Self.unsettled("a form's fields need fixing") }
            }
            await rows[item.stateKey]?.operation?.task?.value
            guard let outcome = rows[item.stateKey]?.operation?.outcome, outcome.accepted, outcome.failure == nil, !outcome.unresolved else {
                return Self.unsettled("one was not taken")
            }
            guard now.revision != nil else { continue }
            while let later = presented, later.version == version, later.revision == now.revision { await arrival() }
        }
    }

    subscript(controlWidth subject: String) -> CGFloat {
        get {
            access(keyPath: \.[controlWidth: subject])
            return drawing.controlWidths[subject] ?? 0
        }
        set {
            guard drawing.controlWidths[subject] != newValue else { return }
            withMutation(keyPath: \.[controlWidth: subject]) { drawing.controlWidths[subject] = newValue }
        }
    }

    subscript(row subject: String) -> RowState? {
        access(keyPath: \.[row: subject])
        return rows[subject]
    }

    func editRow(_ subject: String) -> RowState {
        if let state = rows[subject] { return state }
        let state = RowState()
        withMutation(keyPath: \.[row: subject]) { rows[subject] = state }
        return state
    }

    public func operation(for subject: String) -> Operation? { self[row: subject]?.operation }

    public var operations: [String: Operation] {
        access(keyPath: \.operations)
        return rows.compactMapValues(\.operation)
    }

    private var viewers: Set<UUID> = []
    var released: (() -> Void)?
    var inlineFocused = false
    var focusedTextView: UUID?
    var textSelections: Set<UUID> = []
    var copyMenus: Set<UUID> = []
    public var interactsWithText: Bool { !textSelections.isEmpty || !copyMenus.isEmpty }
    public var isHovering = false
    public var isPinned = false

    public init() { drawing = FaceDrawing() }

    init(drawing: FaceDrawing) { self.drawing = drawing }

    public func matchesFilter(_ row: PartFace.Row) -> Bool {
        filter.isEmpty || row.descendants.contains { child in
            [child.title, child.detail ?? "", child.value ?? ""].joined(separator: " ")
                .localizedCaseInsensitiveContains(filter)
        }
    }

    func visibleRows(_ section: PartFace.Section) -> [(row: PartFace.Row, depth: Int)] {
        func flatten(_ rows: [PartFace.Row], depth: Int) -> [(row: PartFace.Row, depth: Int)] {
            rows.flatMap { row in
                let open = row.holdsBeneath && self[open: .row(.init(section: section.id, row: row.id))]
                return [(row, depth)] + (open ? flatten(row.beneath, depth: depth + 1) : [])
            }
        }
        guard section.folded != true || self[open: .section(section.id)] else { return [] }
        return flatten(Array(section.rows.prefix(section.rows.count - hiddenRows(section))), depth: 0)
    }

    func hiddenRows(_ section: PartFace.Section) -> Int {
        guard filter.isEmpty, !self[open: .more(section.id)], section.folded != true, section.style != .flow, section.style != .waiting,
              section.rows.count > Self.foldAfter + 2 else { return 0 }
        if wouldHide(selection, in: section) || wouldHide(scrollAnchor, in: section) { return 0 }
        return section.rows.count - Self.foldAfter
    }

    func collapseRows(_ section: PartFace.Section) {
        if wouldHide(scrollAnchor, in: section) { scrollAnchor = nil }
        if wouldHide(selection, in: section) { selection = nil }
        self[open: .more(section.id)] = false
    }

    private func wouldHide(_ item: FaceItemID?, in section: PartFace.Section) -> Bool {
        guard let item, item.section == section.id else { return false }
        return section.rows.dropFirst(Self.foldAfter).contains { row in
            row.descendants.contains { $0.id == item.row }
        }
    }

    public func attach(_ viewer: UUID) { viewers.insert(viewer) }
    public func detach(_ viewer: UUID) { viewers.remove(viewer); releaseIfIdle() }
    public var hasUnfinishedWork: Bool {
        drafts.hasEdits || operations.values.contains {
            $0.checking || $0.outcome == nil || $0.outcome?.unresolved == true
        }
    }
    public var holdsDissolution: Bool {
        inlineFocused || focusedTextView != nil || isHovering || isPinned || interactsWithText || hasUnfinishedWork
    }
    var retained: Bool { !viewers.isEmpty || !openFolds.isEmpty || holdsDissolution }
    private func releaseIfIdle() { if !retained { released?() } }

    func held(_ item: FaceItemID) -> Bool {
        guard let operation = operation(for: item.stateKey) else { return false }
        return operation.checking || operation.outcome == nil || operation.outcome?.unresolved == true
    }

    public func submit(_ item: FaceItemID, row: String, action: String, value: String?, call: PartFace.Call?, door: any FaceDoor,
                undoOf: UUID? = nil, values: [String: PartFace.Value]? = nil, formRevision: String? = nil,
                formEdits: [String: String] = [:], expectedPageRevision: String? = nil, settled: Bool = false) {
        guard !held(item), !settling.contains(item.stateKey) else { return }
        if !settled, let acting = call?.action, Self.handsOnValues.contains(acting), let now = presented, !edits(now.face).isEmpty {
            let version = now.version
            settling.insert(item.stateKey)
            editRow(item.stateKey).refusal = nil
            Task {
                let failure = await settleEdits(version: version, door: door)
                settling.remove(item.stateKey)
                guard failure == nil, let latest = presented, latest.version == version else {
                    editRow(item.stateKey).refusal = failure ?? Self.unsettled("the pane was shown again or closed meanwhile")
                    return
                }
                submit(item, row: row, action: action, value: value, call: call, door: door, undoOf: undoOf, values: values,
                       formRevision: formRevision, formEdits: formEdits, expectedPageRevision: latest.revision, settled: true)
            }
            return
        }
        let state = editRow(item.stateKey)
        guard let call else {
            let failure = WireFailure(code: "drawn_call_missing", message: "Read the page again; this action has no drawn call.",
                                      cause: nil, effects: .none)
            state.refusal = failure
            return
        }
        state.refusal = nil
        let submission = FaceActSubmission(id: UUID(), row: row, action: action, value: value, expectedCall: call, undoOf: undoOf,
                                           values: values, formRevision: formRevision, expectedPageRevision: expectedPageRevision)
        let key = draftKey(item)
        let revision = drafts.revision(key)
        let audience = viewers
        var operation = Operation(submission: submission, item: item, editRevision: revision)
        operation.formEdits = formEdits.mapValues { (key: $0, revision: drafts.revision($0)) }
        withMutation(keyPath: \.operations) { state.operation = operation }
        let task = Task {
            let outcome = await door.act(submission)
            complete(state, id: submission.id, outcome: outcome, checking: false)
            if state.operation?.submission.id == submission.id, outcome.accepted, outcome.failure == nil, !outcome.unresolved,
               let words = outcome.words, !words.isEmpty, !audience.isDisjoint(with: viewers) { notice?(words) }
        }
        state.operation?.task = task
    }

    func drag(_ item: FaceItemID, row: String, to value: String?, call: PartFace.Call?, door: any FaceDoor, revision: String?) -> Bool {
        let key = item.stateKey
        guard let value else {
            guard var drag = drags[key], !drag.failed, drag.flight != nil else {
                drags[key] = nil
                return false
            }
            drag.final = true
            drags[key] = drag
            return true
        }
        guard FaceView.door == "mac", let call, call.action == "pane.set", let revision, !held(item) else { return false }
        var drag = drags[key] ?? Drag()
        guard !drag.failed else { return false }
        drag.seen = revision
        if value == drag.sent { drag.pending = nil } else { drag.pending = (value, call, door) }
        drags[key] = drag
        advance(item, row: row)
        return true
    }

    func revised(_ item: FaceItemID, row: String, to revision: String?) {
        guard var drag = drags[item.stateKey] else { return }
        drag.seen = revision
        drags[item.stateKey] = drag
        advance(item, row: row)
    }

    private func advance(_ item: FaceItemID, row: String) {
        let key = item.stateKey
        guard var drag = drags[key] else { return }
        if let flight = drag.flight, drag.replied, drag.seen != flight.revision { drag.flight = nil }
        guard drag.flight == nil, let revision = drag.seen, let pending = drag.pending else {
            drags[key] = drag.flight == nil && drag.final ? nil : drag
            return
        }
        if drag.final {
            drags[key] = nil
            submit(item, row: row, action: "set", value: pending.value, call: pending.call, door: pending.door, expectedPageRevision: revision)
            return
        }
        let submission = FaceActSubmission(id: UUID(), row: row, action: "set", value: pending.value, expectedCall: pending.call,
                                           expectedPageRevision: revision)
        drag.flight = (submission.id, revision)
        drag.replied = false
        drag.sent = pending.value
        drag.pending = nil
        drags[key] = drag
        Task {
            let outcome = await pending.door.act(submission)
            landed(item, row: row, submission: submission, outcome: outcome)
        }
    }

    private func landed(_ item: FaceItemID, row: String, submission: FaceActSubmission, outcome: FaceActOutcome) {
        let key = item.stateKey
        guard var drag = drags[key], drag.flight?.id == submission.id else { return }
        guard outcome.accepted, outcome.failure == nil, !outcome.unresolved else {
            var failed = Drag()
            failed.failed = true
            drags[key] = drag.final ? nil : failed
            let state = editRow(key)
            withMutation(keyPath: \.operations) { state.operation = Operation(submission: submission, item: item, outcome: outcome) }
            releaseIfIdle()
            return
        }
        drag.replied = true
        drags[key] = drag
        advance(item, row: row)
    }

    public func check(_ item: FaceItemID, door: any FaceDoor) {
        guard let state = rows[item.stateKey], let operation = state.operation, operation.outcome?.unresolved == true, !operation.checking else { return }
        let original = operation.submission
        let read = FaceActSubmission(id: original.id, row: original.row, action: original.action, value: original.value,
                                     expectedCall: original.expectedCall, checking: true, values: original.values,
                                     formRevision: original.formRevision)
        state.operation?.checking = true
        state.operation?.cancelling = false
        let task = Task {
            let outcome = await door.act(read)
            complete(state, id: original.id, outcome: outcome, checking: true)
        }
        state.operation?.task = task
    }

    public var notice: ((String) -> Void)?

    public func settle(operation id: UUID, outcome: FaceActOutcome) {
        guard let state = rows.values.first(where: { $0.operation?.submission.id == id }) else { return }
        complete(state, id: id, outcome: outcome, checking: false)
    }

    func discardCheckResult(_ row: String) {
        guard let state = rows[row], let operation = state.operation, operation.submission.action == "test", operation.outcome != nil,
              operation.outcome?.effects == .none, operation.outcome?.unresolved == false else { return }
        state.operation = nil
    }

    private func complete(_ state: RowState, id: UUID, outcome: FaceActOutcome, checking: Bool) {
        guard var operation = state.operation, operation.submission.id == id, !checking || operation.checking else { return }
        if operation.outcome?.unresolved == false, outcome.unresolved { return }
        var outcome = outcome
        if checking, !outcome.accepted || outcome.unresolved {
            outcome.effects = .unknown
            outcome.committed = nil
        }
        operation.outcome = outcome
        operation.checking = false
        operation.cancelling = false
        operation.task = nil
        state.operation = operation
        if !outcome.unresolved, operation.submission.action == "set",
           let saved = outcome.committed?.first(where: { $0.id == "value" }), case .string(let text)? = saved.value {
            drafts.accept(draftKey(operation.item), revision: operation.editRevision, saved: text)
        }
        settleForm(state, outcome: outcome)
        releaseIfIdle()
    }

    private func settleForm(_ state: RowState, outcome: FaceActOutcome) {
        guard let operation = state.operation, operation.submission.values != nil else { return }
        var errors: [String: String] = [:]
        for (path, words) in outcome.failure?.fields ?? [:] {
            let field = [path, path.hasPrefix("args.") ? String(path.dropFirst(5)) : path,
                         path.hasPrefix("$.") ? String(path.dropFirst(2)) : path].first { operation.formEdits[$0] != nil }
            errors[field ?? path] = words
        }
        state.formErrors = errors
        guard !outcome.unresolved else { return }
        for field in outcome.committed ?? [] {
            guard let edit = operation.formEdits[field.id], let value = field.value else { continue }
            drafts.accept(edit.key, revision: edit.revision, saved: value)
        }
    }

    public func cancel(_ item: FaceItemID) {
        guard let state = rows[item.stateKey], let operation = state.operation, operation.outcome == nil || operation.checking else { return }
        state.operation?.cancelling = true
        state.operation?.task?.cancel()
    }

    func draftKey(_ item: FaceItemID) -> String { String(item.section.utf8.count) + ":" + item.section + item.row }
}

@MainActor public final class FacePageSessions {
    private static let keptDrawings = 12
    private var sessions: [String: FacePageSession] = [:]
    private var drawings: [String: FaceDrawing] = [:]
    private var shown: [String] = []
    private let column = FaceColumn()
    public var defaultNotice: ((String) -> Void)? {
        didSet {
            for session in sessions.values {
                session.notice = defaultNotice
                session.children.defaultNotice = defaultNotice
            }
        }
    }
    public init() {}
    public func page(_ key: String) -> FacePageSession {
        let session = sessions[key] ?? made(key)
        if shown.last != key {
            shown.removeAll { $0 == key }
            shown.append(key)
            drawings[key] = session.drawing
            if shown.count > Self.keptDrawings { drawings[shown.removeFirst()] = nil }
        }
        return session
    }

    private func made(_ key: String) -> FacePageSession {
        let session = FacePageSession(drawing: drawings[key] ?? FaceDrawing(column: column))
        session.notice = defaultNotice
        session.children.defaultNotice = defaultNotice
        sessions[key] = session
        session.released = { [weak self, weak session] in
            guard let self, let session, self.sessions[key] === session else { return }
            self.sessions.removeValue(forKey: key)
        }
        return session
    }
}

@MainActor @Observable public final class FaceEditDrafts {
    @MainActor @Observable fileprivate final class DraftCell {
        var edit: (value: Any, baseline: Any, revision: UUID)

        init(value: Any, baseline: Any) { edit = (value, baseline, UUID()) }
    }

    @ObservationIgnored private var cells: [String: DraftCell] = [:]

    private subscript(_ subject: String) -> DraftCell? {
        get {
            access(keyPath: \.[subject])
            return cells[subject]
        }
        set {
            withMutation(keyPath: \.hasEdits) {
                withMutation(keyPath: \.[subject]) { cells[subject] = newValue }
            }
        }
    }

    var hasEdits: Bool {
        access(keyPath: \.hasEdits)
        return !cells.isEmpty
    }
    func revision(_ subject: String) -> UUID? { self[subject]?.edit.revision }
    public init() {}

    public func value<Value>(_ subject: String, seed: @autoclosure () -> Value) -> Value {
        (self[subject]?.edit.value as? Value) ?? seed()
    }

    public func baseline<Value>(_ subject: String, seed: Value) -> Value {
        (self[subject]?.edit.baseline as? Value) ?? seed
    }

    public func set<Value>(_ value: Value, for subject: String, baseline: Value? = nil) {
        if let cell = cells[subject] {
            cell.edit = (value, cell.edit.baseline, UUID())
        } else {
            self[subject] = DraftCell(value: value, baseline: baseline ?? value)
        }
    }

    public func accept<Value: Equatable>(_ subject: String, submitted: Value, saved: Value) {
        guard let cell = cells[subject] else { return }
        let draft = cell.edit
        if (draft.value as? Value) == submitted { clear(subject) }
        else { cell.edit = (draft.value, saved, draft.revision) }
    }

    func accept<Value>(_ subject: String, revision: UUID?, saved: Value) {
        guard let cell = cells[subject] else { return }
        let draft = cell.edit
        if draft.revision == revision { clear(subject) }
        else { cell.edit = (draft.value, saved, draft.revision) }
    }

    public func clear(_ subject: String) { if cells[subject] != nil { self[subject] = nil } }
}
