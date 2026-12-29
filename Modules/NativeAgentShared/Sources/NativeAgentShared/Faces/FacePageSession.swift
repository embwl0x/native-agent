import Foundation
import Observation
// Blueprint: | `FacePageSession.swift` | One page's operations, edit settlement before handing on pane values, focus and retention while descendants have work |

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
    public let children: FacePageSessions
    public let attention = FaceAttention()
    let record: FaceRecord
    let drawing: FaceDrawing
    let cutsRows: Bool
    var width: CGFloat {
        get { drawing.column.width }
        set { drawing.column.width = newValue }
    }
    public var scrollAnchor: FaceItemID? {
        get { record.scrollAnchor }
        set { record.scrollAnchor = newValue }
    }
    public var selection: FaceItemID? {
        get { record.selection }
        set { record.selection = newValue }
    }
    public var open: String? {
        get { record.open }
        set { record.open = newValue }
    }
    var filter: String {
        get { record.filter }
        set { record.filter = newValue }
    }
    public var asked: String {
        get { record.asked }
        set { record.asked = newValue }
    }
    var showsFilter: Bool {
        get { record.showsFilter }
        set { record.showsFilter = newValue }
    }
    subscript(open fold: FaceFold) -> Bool {
        get { record[open: fold] }
        set { record[open: fold] = newValue }
    }
    public struct Operation {
        public let submission: FaceActSubmission
        public internal(set) var item: FaceItemID
        public var outcome: FaceActOutcome?
        public var cancelling = false
        public var checking = false
        var editRevision: UUID?
        var formEdits: [String: (key: String, revision: UUID?)] = [:]
        var task: Task<Void, Never>?
        var take: HandTake?
    }

    @MainActor @Observable final class RowState {
        var operation: Operation?
        var refusal: WireFailure?
        var formErrors: [String: String] = [:]
        @ObservationIgnored var answer: Answer?
        private(set) var refusals = 0
        var moving: String?
        var landed: FaceItemID?

        func refuse(_ errors: [String: String]) {
            formErrors = errors
            if !errors.isEmpty { refusals += 1 }
        }
    }

    @ObservationIgnored var rows: [String: RowState] = [:]
    private(set) var staying: Set<FaceItemID> = []
    @ObservationIgnored private(set) var hand = 0
    @ObservationIgnored private var mounted: [FaceItemID: Int] = [:]
    @ObservationIgnored var awaitedFocus: FaceFocus?
    @ObservationIgnored private var focusedItem: FaceItemID?

    subscript(focused item: FaceItemID) -> Bool {
        access(keyPath: \.[focused: item])
        return focusedItem == item
    }

    func focus(moved old: FaceItemID?, to next: FaceItemID?) {
        let before = focusedItem
        guard before != next, next != nil || before == old else { return }
        if let before { withMutation(keyPath: \.[focused: before]) { focusedItem = nil } }
        if let next { withMutation(keyPath: \.[focused: next]) { focusedItem = next } }
    }

    @ObservationIgnored private var touched: FaceItemID?

    public func touch(_ item: FaceItemID) {
        touched = item
        if let state = rows[item.stateKey], state.refusal != nil { state.refusal = nil }
    }

    private(set) var recalls = 0
    public func recall() { recalls += 1 }

    private(set) var sought: FaceSought?
    @ObservationIgnored private(set) var seeksQuietly = false
    @ObservationIgnored private var litItem: FaceItemID?

    public func seek(row: String) { seek(.row(row)) }

    public func seek(setting: String) { seek(.setting(setting)) }

    public func stand(on row: String) {
        guard filter.isEmpty, asked.isEmpty else { return }
        seeksQuietly = true
        sought = .row(row)
    }

    private func seek(_ next: FaceSought) {
        seeksQuietly = false
        filter = ""
        asked = ""
        sought = next
    }

    public func strays(from snapshot: PartFaceSnapshot?) -> Bool {
        guard let sought, let snapshot else { return false }
        return snapshot.lacks(sought)
    }

    public func endSeek() { sought = nil }

    subscript(lit item: FaceItemID) -> Bool {
        access(keyPath: \.[lit: item])
        return litItem == item
    }

    func light(_ item: FaceItemID?) {
        if item != nil { sought = nil }
        if let was = litItem { withMutation(keyPath: \.[lit: was]) { litItem = nil } }
        if let item { withMutation(keyPath: \.[lit: item]) { litItem = item } }
    }

    public func takeTouched() -> FaceItemID? {
        defer { touched = nil }
        return touched
    }

    public func refuse(_ item: FaceItemID?, _ error: any Error) {
        guard let item else { notice?(error.localizedDescription); return }
        editRow(item.stateKey).refusal = error as? WireFailure
            ?? WireFailure(code: "link_unopened", message: error.localizedDescription, cause: nil, effects: .none)
    }

    func mounts(_ item: FaceItemID) -> Bool { mounted[item] != nil }

    func mount(_ item: FaceItemID) -> FaceFocus? {
        mounted[item, default: 0] += 1
        guard let awaited = awaitedFocus, awaited.item == item else { return nil }
        awaitedFocus = nil
        return awaited
    }

    func unmount(_ item: FaceItemID) {
        guard let count = mounted[item] else { return }
        mounted[item] = count > 1 ? count - 1 : nil
    }

    struct Answer { let value: Double? }

    struct Drag {
        let saved: String?
        var moved = false
        var flight: UUID?
        var sent: String?
        var pending: (value: String, call: PartFace.Call, door: any FaceDoor)?
        var final = false
        var failed = false
    }
    @ObservationIgnored var drags: [String: Drag] = [:]
    public internal(set) var dragging = false
    var reading: String?
    @ObservationIgnored var owed: [(revision: String, settle: () -> Void)] = []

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
    static let speaks: Set<String> = [PartFace.Ask.action, "pane.send"]
    @ObservationIgnored public var presented: Presented? {
        didSet {
            attention.showing = presented?.version
            read(presented?.revision)
            if let version = presented?.version, let told, told != version { attention.retell() }
            wake()
        }
    }
    @ObservationIgnored private var told: String?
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

    func wake() {
        let waiting = arrivals
        arrivals = []
        waiting.forEach { $0.resume() }
    }

    private static let moved = unsettled("the pane was shown again or closed meanwhile")

    private var writing: Set<String> {
        let dragged = drags.filter { $0.value.flight != nil || $0.value.pending != nil }.keys
        let setting = rows.filter { row in
            row.value.operation.map { $0.outcome == nil && $0.submission.action == "set" && $0.submission.expectedCall.sets(row: $0.item.row) } == true
        }.keys
        return Set(dragged).union(setting)
    }

    private var unanswered: Set<String> {
        Set(drags.keys.filter { drags[$0]?.flight == nil && rows[$0]?.operation?.outcome?.unresolved == true })
    }

    private func settleWrites(version: String?) async -> WireFailure? {
        let owed = writing
        while !owed.isDisjoint(with: writing.subtracting(unanswered)) {
            guard presented?.version == version else { return Self.moved }
            await arrival()
        }
        return owed.allSatisfy { rows[$0]?.answer != nil } ? nil : Self.unsettled("a control you moved was not set")
    }

    private func settleEdits(version: String?, door: any FaceDoor) async -> WireFailure? {
        if let failure = await settleWrites(version: version) { return failure }
        guard version != nil || presented != nil else { return nil }
        var tried: Set<Edit> = []
        while true {
            guard let now = presented, now.version == version else { return Self.moved }
            guard let edit = edits(now.face).first(where: { !tried.contains($0) }) else { return nil }
            tried.insert(edit)
            let item: FaceItemID
            switch edit {
            case .field(let field):
                item = field
                guard !held(field),
                      let row = Self.drawn(now.face).first(where: { $0.id == field.section })?.allRows.first(where: { $0.id == field.row }),
                      let control = row.control, let text = control.text else { return Self.unsettled("a field changed under you") }
                guard drafts.origin(draftKey(field))?.showing == control.call?.paneShowing else { return Self.moved }
                if control.confirm?.isEmpty == false { return Self.unsettled("\u{201C}\(row.title)\u{201D} asks you to confirm its edit first") }
                let value = drafts.value(draftKey(field), seed: text)
                guard let call = control.settingCall(value) else { return Self.unsettled("\u{201C}\(row.title)\u{201D} does not take that value") }
                submit(field, row: row.id, action: "set", value: value, call: call, door: door)
            case .form(let form):
                item = form
                guard let section = Self.drawn(now.face).first(where: { $0.id == form.section }), let block = section.block,
                      block.key == form.row, let action = paneForm(block) else { return Self.unsettled("a form changed under you") }
                guard !action.needsConfirmation else { return Self.unsettled("a form asks you to confirm its edit first") }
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

    public func busy(_ item: FaceItemID) -> Bool { held(item) }

    public func trouble(_ item: FaceItemID) -> WireFailure? {
        guard let state = self[row: item.stateKey] else { return nil }
        return state.refusal ?? state.operation?.outcome?.failure
    }

    public func unsure(_ item: FaceItemID) -> FaceActOutcome? {
        guard let operation = operation(for: item.stateKey), !operation.checking, let outcome = operation.outcome, outcome.unresolved else { return nil }
        return outcome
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

    public convenience init() { self.init(drawing: FaceDrawing(), record: FaceRecord(), cutsRows: true) }

    init(drawing: FaceDrawing, record: FaceRecord, cutsRows: Bool) {
        self.drawing = drawing
        self.record = record
        self.cutsRows = cutsRows
        children = FacePageSessions(records: record.children, cutsRows: cutsRows)
        children.parent = self
        drafts.emptied = { [weak self] in self?.releaseIfIdle() }
    }

    public var finds: Bool { !filter.isEmpty }

    public func find(_ words: String) {
        filter = words
        showsFilter = true
    }

    public func matchesFilter(_ row: PartFace.Row) -> Bool {
        filter.isEmpty || row.containsRow { FaceFound.matches($0, filter) }
    }

    public func attach(_ viewer: UUID) { viewers.insert(viewer) }
    public func detach(_ viewer: UUID) { viewers.remove(viewer); releaseIfIdle() }
    public var hasUnfinishedWork: Bool {
        drafts.hasEdits || children.hasUnfinishedWork || drags.values.contains { $0.flight != nil } || operations.values.contains {
            $0.checking || $0.outcome == nil || $0.outcome?.unresolved == true
        }
    }
    public var holdsDissolution: Bool {
        inlineFocused || focusedTextView != nil || isHovering || isPinned || interactsWithText || hasUnfinishedWork
    }
    var retained: Bool { !viewers.isEmpty || holdsDissolution }
    func releaseIfIdle() { if !retained { released?() } }

    public func tells(_ door: any FaceDoor) {
        attention.tell = { [weak self] name in
            let shown = self?.presented?.version
            self?.told = shown ?? ""
            let submission = FaceActSubmission(id: UUID(), row: "", action: PartFace.About.action, value: nil,
                                               expectedCall: PartFace.About.call(name, shown: shown))
            return { _ = await door.act(submission) }
        }
    }

    func held(_ item: FaceItemID) -> Bool {
        guard let operation = operation(for: item.stateKey) else { return false }
        return operation.checking || operation.outcome == nil || operation.outcome?.unresolved == true || landed(item)
    }

    public func submit(_ item: FaceItemID, row: String, action: String, value: String?, call: PartFace.Call?, door: any FaceDoor,
                undoOf: UUID? = nil, values: [String: PartFace.Value]? = nil, formRevision: String? = nil,
                formEdits: [String: String] = [:]) {
        guard !held(item), !settling.contains(item.stateKey), FaceDecisions.shared[call] == nil else { return }
        let handsOn = call.map { Self.handsOnValues.contains($0.action) } == true
        let take = call.map { Self.speaks.contains($0.action) } == true ? attention.reserve(through: door) : nil
        if handsOn, !writing.isEmpty || presented.map({ !edits($0.face).isEmpty }) == true {
            let version = presented?.version
            settling.insert(item.stateKey)
            editRow(item.stateKey).refusal = nil
            Task {
                let failure = await settleEdits(version: version, door: door)
                settling.remove(item.stateKey)
                guard failure == nil, presented?.version == version else {
                    editRow(item.stateKey).refusal = failure ?? Self.moved
                    take?.refused()
                    return
                }
                start(item, row: row, action: action, value: value, call: call, door: door, undoOf: undoOf, values: values,
                      formRevision: formRevision, formEdits: formEdits, take: take)
            }
            return
        }
        start(item, row: row, action: action, value: value, call: call, door: door, undoOf: undoOf, values: values,
              formRevision: formRevision, formEdits: formEdits, take: take)
    }

    private func start(_ item: FaceItemID, row: String, action: String, value: String?, call: PartFace.Call?, door: any FaceDoor,
                       undoOf: UUID?, values: [String: PartFace.Value]?, formRevision: String?, formEdits: [String: String], take: HandTake?) {
        guard !held(item) else { take?.refused(); return }
        let state = editRow(item.stateKey)
        guard let call else {
            let failure = WireFailure(code: "drawn_call_missing", message: "That button came without anything to do, so nothing was sent.",
                                      cause: nil, effects: .none)
            show(.refused) { state.refusal = failure }
            return
        }
        state.answer = nil
        let submission = FaceActSubmission(id: UUID(), row: row, action: action, value: value, expectedCall: call, undoOf: undoOf,
                                           values: values, formRevision: formRevision, inHand: take?.thing)
        let key = draftKey(item)
        let revision = drafts.revision(key)
        let audience = viewers
        var operation = Operation(submission: submission, item: item, editRevision: revision)
        operation.formEdits = formEdits.mapValues { (key: $0, revision: drafts.revision($0)) }
        operation.take = take
        show(action == "set" ? .changed : .asked) {
            state.refusal = nil
            if action != "set", !item.block { staying.insert(item) }
            withMutation(keyPath: \.operations) { state.operation = operation }
            FaceDecisions.shared.send(call)
        }
        let task = Task {
            let outcome = await door.act(submission)
            answered(state, id: submission.id, outcome: outcome, checking: false, audience: audience)
        }
        state.operation?.task = task
    }

    public func check(_ item: FaceItemID, door: any FaceDoor) {
        guard let state = rows[item.stateKey], let operation = state.operation, operation.outcome?.unresolved == true, !operation.checking else { return }
        let original = operation.submission
        let read = FaceActSubmission(id: original.id, row: original.row, action: original.action, value: original.value,
                                     expectedCall: original.expectedCall, checking: true, values: original.values,
                                     formRevision: original.formRevision)
        state.operation?.checking = true
        state.operation?.cancelling = false
        let audience = viewers
        let task = Task { answered(state, id: original.id, outcome: await door.act(read), checking: true, audience: audience) }
        state.operation?.task = task
    }

    private func answered(_ state: RowState, id: UUID, outcome: FaceActOutcome, checking: Bool, audience: Set<UUID>) {
        complete(state, id: id, outcome: outcome, checking: checking)
        if state.operation?.submission.id == id, outcome.accepted, outcome.failure == nil, !outcome.unresolved,
           let words = outcome.words, !words.isEmpty, !audience.isDisjoint(with: viewers) { notice?(words) }
    }

    public var notice: ((String) -> Void)?

    public func settle(operation id: UUID, outcome: FaceActOutcome) {
        guard let state = rows.values.first(where: { $0.operation?.submission.id == id }) else { return }
        complete(state, id: id, outcome: outcome, checking: false)
    }

    func discardCheckResult(_ row: String) {
        guard let state = rows[row], let operation = state.operation, operation.submission.action == "test", operation.outcome != nil,
              operation.outcome?.effects == FaceEffects.none, operation.outcome?.unresolved == false else { return }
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
        if operation.submission.action == "set" { state.answer = Self.answer(outcome) }
        defer { wake() }
        operation.outcome = outcome
        operation.checking = false
        operation.cancelling = false
        operation.task = nil
        if !outcome.unresolved {
            if outcome.failure != nil, outcome.effects == .none { operation.take?.refused() } else { operation.take?.went() }
            operation.take = nil
        }
        settle(state, operation, outcome)
        if !outcome.unresolved, operation.submission.action == "set",
           let saved = outcome.committed?.first(where: { $0.id == "value" }), case .string(let text)? = saved.value {
            once(outcome) { [drafts, key = draftKey(operation.item)] in drafts.accept(key, revision: operation.editRevision, saved: text) }
        }
        settleForm(state, outcome: outcome)
        if !outcome.unresolved { settleRelease(operation.item, row: operation.submission.row) }
        releaseIfIdle()
    }

    private func show(_ change: NativeAgentMotion.Change, _ act: () -> Void, settled: (@MainActor () -> Void)? = nil) {
        hand += 1
        guard !viewers.isEmpty else {
            act()
            settled?()
            return
        }
        NativeAgentMotion.show(change, act, settled: settled)
    }

    private func settle(_ state: RowState, _ operation: Operation, _ outcome: FaceActOutcome) {
        let item = operation.item
        let kept = !outcome.unresolved && outcome.failure == nil && outcome.decision ?? .recorded == .recorded && operation.submission.action != "set"
        if drawing.left.contains(item) || drawing.departed.contains(item) && !outcome.unresolved, let words = outcome.said() { notice?(words) }
        show(kept ? .kept : outcome.failure == nil || outcome.unresolved ? .changed : .refused) {
            state.operation = operation
            state.landed = kept && !item.block ? item : nil
            FaceDecisions.shared.settle(operation.submission, outcome)
            if !outcome.unresolved, state.landed == nil { staying.remove(item) }
        } settled: { [weak self, weak state] in
            guard let self, let state, let item = state.landed else { return }
            show(.left) {
                state.landed = nil
                staying.remove(item)
            }
        }
    }

    func landed(_ item: FaceItemID) -> Bool { self[row: item.stateKey]?.landed != nil }

    func carry(_ moves: [FaceItemID: FaceMove]) {
        for (old, home) in moves {
            let new = home.to
            if let state = rows[old.stateKey], let operation = state.operation, operation.submission.action != "set", rows[new.stateKey] == nil,
               operation.outcome?.unresolved == false || operation.submission.expectedCall.decides != nil || home.row.offers(operation.submission) {
                withMutation(keyPath: \.[row: old.stateKey]) { rows[old.stateKey] = nil }
                withMutation(keyPath: \.[row: new.stateKey]) { rows[new.stateKey] = state }
                state.operation?.item = new
                if state.landed != nil { state.landed = new }
                if staying.remove(old) != nil { staying.insert(new) }
            }
            if self[open: .row(old)] {
                self[open: .row(old)] = false
                self[open: .row(new)] = true
            }
            if selection == old { selection = new }
            if record.focus == .row(old) { record.focus = .row(new) }
        }
    }

    private func settleForm(_ state: RowState, outcome: FaceActOutcome) {
        guard let operation = state.operation, operation.submission.values != nil else { return }
        var errors: [String: String] = [:]
        for (path, words) in outcome.failure?.fields ?? [:] {
            let field = [path, path.hasPrefix("args.") ? String(path.dropFirst(5)) : path,
                         path.hasPrefix("$.") ? String(path.dropFirst(2)) : path].first { operation.formEdits[$0] != nil }
            errors[field ?? path] = words
        }
        state.refuse(errors)
        guard !outcome.unresolved else { return }
        once(outcome) { [drafts] in
            for field in outcome.committed ?? [] {
                guard let edit = operation.formEdits[field.id], let value = field.value else { continue }
                drafts.accept(edit.key, revision: edit.revision, saved: value)
            }
        }
    }

    public func cancel(_ item: FaceItemID) {
        guard let state = rows[item.stateKey], let operation = state.operation, operation.outcome == nil || operation.checking else { return }
        state.operation?.cancelling = true
        state.operation?.task?.cancel()
    }

    func draftKey(_ item: FaceItemID) -> String { String(item.section.utf8.count) + ":" + item.section + item.row }
}
