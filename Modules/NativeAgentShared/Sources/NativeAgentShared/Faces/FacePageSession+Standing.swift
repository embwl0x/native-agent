import Foundation
// Blueprint: | `FacePageSession+Standing.swift` | Which value a control draws, one rule for every control on every page, and whether the user is dragging one now (`dragging`): a plain one keeps the value the user gave it from the click until the page draws a reading as new as the one its act was answered from (`FaceActOutcome.revision`), and a refused one stays as a draft until the user puts the saved value back; one whose call `grants` (what the agent may do, see or keep) always draws the saved reading, with what was asked said beside it (`asking`) until that reading is drawn, and a text one that holds a draft names the saved text beside the draft (`unsaved`); a refusal belongs to the draft it refused, so putting the saved value back never takes a newer one; a field's and a form's accepted drafts give way at that same reading; and a `pane.set` slider's moves sent while dragging at the Mac: one in flight, the next only after it was accepted, and a refused step ends the steps but never the release, which sends the value the user let go of once the step is known, and nothing when that is the value that already stands, which only clears a refused draft; a drawing's mark goes the same way everywhere, its value kept until the release where a slider sends nothing live, and the value a write was answered with (`Answer`) kept for the hand that waits for it |

extension PartFace.Control {
    public var saved: String? {
        if let on { return on ? "on" : "off" }
        if options != nil { return selected }
        return text ?? number.map { String($0.value) } ?? date
    }

    public func reads(_ value: String) -> Bool {
        if let number { return Double(value) == number.value }
        if let date, text == nil, options == nil, on == nil {
            let style = Date.ISO8601FormatStyle()
            guard let saved = try? style.parse(date), let asked = try? style.parse(value) else { return date == value }
            return saved == asked
        }
        return saved == value
    }

    public func words(_ value: String) -> String {
        if let options { return options.first { $0.id == value }?.label ?? value }
        if number != nil { return Double(value).map(PartFace.amount) ?? value }
        return date == nil ? value : FaceTime.short(value) ?? value
    }
}

extension FacePageSession {
    struct Given: Equatable {
        enum State { case asked, unsure, refused }
        let value: String
        let state: State
    }

    func given(_ item: FaceItemID, on control: PartFace.Control) -> Given? {
        guard let state = self[row: item.stateKey] else { return nil }
        if let moving = state.moving { return Given(value: moving, state: .asked) }
        guard let operation = state.operation, operation.submission.action == "set", let value = operation.submission.value else { return nil }
        guard let outcome = operation.outcome, !operation.checking else { return Given(value: value, state: .asked) }
        if outcome.unresolved { return Given(value: value, state: .unsure) }
        guard let failure = outcome.failure else { return awaited(outcome) ? Given(value: value, state: .asked) : nil }
        guard failure.effects == .none, value != control.saved, operation.submission.expectedCall.matches(control.settingCall(value)) else { return nil }
        return Given(value: value, state: .refused)
    }

    func drawn(_ item: FaceItemID, _ control: PartFace.Control) -> String? {
        control.call?.grants == true ? control.saved : given(item, on: control)?.value ?? control.saved
    }

    func asking(_ item: FaceItemID, _ row: PartFace.Row) -> String? {
        if let words = deciding(item, row) { return words }
        guard let control = row.control, control.call?.grants == true, let given = given(item, on: control), given.state == .asked,
              given.value != control.saved else { return nil }
        let name = "\u{201C}" + row.title + "\u{201D}"
        if control.on != nil { return "Turning " + given.value + " " + name + "\u{2026}" }
        return control.text == nil ? "Changing " + name + " to " + control.words(given.value) + "\u{2026}" : "Saving " + name + "\u{2026}"
    }

    func unsaved(_ item: FaceItemID, _ row: PartFace.Row) -> String? {
        guard let control = row.control, control.call?.grants == true, let saved = control.text,
              drafts.value(draftKey(item), seed: saved) != saved else { return nil }
        return "Saved now: " + (saved.isEmpty ? "nothing" : "\u{201C}" + saved + "\u{201D}") + ". What you wrote is not in place."
    }

    func refusedDraftStands(_ item: FaceItemID) -> Bool { drafts.revision(draftKey(item)) == self[row: item.stateKey]?.operation?.editRevision }

    func putBack(_ item: FaceItemID) {
        if refusedDraftStands(item) { drafts.clear(draftKey(item)) }
        guard let state = rows[item.stateKey] else { return }
        withMutation(keyPath: \.operations) { state.operation = nil }
        releaseIfIdle()
    }

    private func awaited(_ outcome: FaceActOutcome) -> Bool {
        guard let revision = outcome.revision, let reading else { return false }
        return reading < revision
    }

    func once(_ outcome: FaceActOutcome, _ settle: @escaping () -> Void) {
        guard awaited(outcome), let revision = outcome.revision else { return settle() }
        owed.append((revision, settle))
    }

    func read(_ revision: String?) {
        if let revision, let reading, revision <= reading { return }
        guard revision != reading else { return }
        reading = revision
        let due = owed.filter { owes in revision.map { owes.revision <= $0 } ?? true }
        owed.removeAll { owes in revision.map { owes.revision <= $0 } ?? true }
        guard !due.isEmpty else { return }
        due.forEach { $0.settle() }
        releaseIfIdle()
    }

    func writes(_ item: FaceItemID) -> Bool {
        guard let state = self[row: item.stateKey] else { return false }
        return state.moving != nil || state.operation.map { $0.outcome == nil && $0.submission.action == "set" } == true
    }

    func answer(_ item: FaceItemID) -> Answer? { rows[item.stateKey]?.answer }

    static func answer(_ outcome: FaceActOutcome) -> Answer? {
        guard outcome.accepted, outcome.failure == nil, !outcome.unresolved else { return nil }
        return Answer(value: outcome.committed?.first { $0.id == "value" }?.value?.doubleValue)
    }

    private func noteDrag(_ key: String) {
        defer { wake() }
        let held = drags.values.contains { !$0.final }
        if dragging != held { dragging = held }
        let moving = drags[key].flatMap { $0.flight != nil || $0.pending != nil ? $0.pending?.value ?? $0.sent : nil }
        guard moving != nil || rows[key] != nil else { return }
        let state = editRow(key)
        if state.moving != moving { state.moving = moving }
    }

    func drop(_ item: FaceItemID) {
        let key = item.stateKey
        guard drags[key] != nil else { return }
        drags[key]?.pending = nil
        drags[key]?.final = true
        settleRelease(item, row: item.row)
    }

    func drag(_ item: FaceItemID, row: String, from standing: String? = nil, to value: String?, call: PartFace.Call?, door: any FaceDoor,
              waits: Bool = false) -> Bool {
        let key = item.stateKey
        defer { noteDrag(key) }
        guard let value else {
            guard drags[key] != nil else { return false }
            drags[key]?.final = true
            settleRelease(item, row: row)
            return true
        }
        guard let call, drags[key] != nil || !held(item) else { return false }
        let live = FaceView.door == "mac" && call.action == "pane.set"
        guard live || waits else { return false }
        var drag = drags[key] ?? Drag(saved: standing, sent: standing)
        drag.final = false
        if value == drag.sent { drag.pending = nil } else { drag.pending = (value, call, door) }
        drags[key] = drag
        if live { advance(item, row: row) }
        return true
    }

    func settleRelease(_ item: FaceItemID, row: String) {
        let key = item.stateKey
        defer { noteDrag(key) }
        guard let drag = drags[key], drag.final, drag.flight == nil else { return }
        guard drag.pending == nil || !held(item) else { return }
        drags[key] = nil
        if !drag.moved, (drag.pending?.value ?? drag.sent) == drag.saved, let last = operation(for: key), last.submission.action == "set",
           last.outcome?.unresolved == false, last.outcome?.failure?.effects == FaceEffects.none { return putBack(item) }
        guard let pending = drag.pending else { return }
        submit(item, row: row, action: "set", value: pending.value, call: pending.call, door: pending.door)
    }

    private func advance(_ item: FaceItemID, row: String) {
        let key = item.stateKey
        guard var drag = drags[key], drag.flight == nil, !drag.failed, let pending = drag.pending else { return }
        let submission = FaceActSubmission(id: UUID(), row: row, action: "set", value: pending.value, expectedCall: pending.call)
        drag.flight = submission.id
        drag.sent = pending.value
        drag.pending = nil
        drags[key] = drag
        editRow(key).answer = nil
        Task {
            let outcome = await pending.door.act(submission)
            landed(item, row: row, submission: submission, outcome: outcome)
        }
    }

    private func landed(_ item: FaceItemID, row: String, submission: FaceActSubmission, outcome: FaceActOutcome) {
        let key = item.stateKey
        defer { noteDrag(key) }
        guard var drag = drags[key], drag.flight == submission.id else { return }
        let state = editRow(key)
        withMutation(keyPath: \.operations) { state.operation = Operation(submission: submission, item: item, outcome: outcome) }
        drag.flight = nil
        if !outcome.accepted || outcome.failure != nil || outcome.unresolved { drag.failed = true } else { drag.moved = true }
        state.answer = Self.answer(outcome)
        drags[key] = drag
        if drag.final { settleRelease(item, row: row) } else { advance(item, row: row) }
        releaseIfIdle()
    }
}
