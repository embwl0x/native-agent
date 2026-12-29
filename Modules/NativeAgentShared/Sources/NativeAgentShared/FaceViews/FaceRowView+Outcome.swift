import SwiftUI
// Blueprint: | `FaceRowView+Outcome.swift` | `FaceRowOutcome`, a `FaceRowView`'s settled act beneath a row and each of its group cells: where the row is not in the house look (`look` false: the phone, and every row `FaceFence.keepsMain` keeps) a refusal or failure in the door's bad ink with its field errors and an unresolved act said plainly with a Check button; in the house look each thing said once (`FaceActOutcome.said`): the failure's own reason unless a field error already gives it, else for an unresolved act "Not sure that went through. Check before trying again." or "Not finished yet. Check before trying again.", in the trouble ink for a refusal or an unresolved act and the `bad` ink for a failure after known effects, its words only when they say something else (a second "Not sure that went through." never), every field error, and Check while unresolved; an Undo while the act can be undone, a pill's reason it is unavailable, on the phone the wait for an act in flight, and once it is done the check that pops (`FaceKept`) before what stands, on the Mac before a decision's words and otherwise where the wait stood; a failure is said while the row still offers what was sent, or while the act is unresolved, every line sits inside the row's own insets; what was asked of a permission stands here until its reading arrives (`FacePageSession.asking`), and a control's refused value is named with its reason and one button that puts the saved value back |

struct FaceRowOutcome: View {
    let plan: FaceRowPlan
    let act: FaceRowAct
    @Environment(\.faceStyle) private var style

    var body: some View {
        if plan.pill { lines }
        else if acted {
            Group(subviews: lines) { lines in
                if !lines.isEmpty {
                    VStack(alignment: .leading, spacing: 4) { lines }
                        .padding(EdgeInsets(top: 0, leading: plan.rowInsets.leading, bottom: plan.rowInsets.bottom, trailing: plan.rowInsets.trailing))
                }
            }
        }
    }

    private var acted: Bool {
        FaceDecisions.shared[plan.row] != nil || act.session.unsaved(act.item, plan.row) != nil
            || hasOutcome(plan.row, act.item) || plan.row.group.contains { hasOutcome($0, act.childItem($0)) }
    }

    private func hasOutcome(_ row: PartFace.Row, _ item: FaceItemID) -> Bool {
        act.session[row: item.stateKey] != nil || act.staleDraft(item, row.control)
    }

    @ViewBuilder private var lines: some View {
        if plan.pill, let reason = act.primary?.unavailable { Text(reason).font(style.detail).foregroundStyle(.secondary) }
        outcome(plan.row, act.item, word: nil)
        ForEach(plan.row.group) { child in outcome(child, act.childItem(child), word: child.title) }
    }

    private func stands(_ sent: FaceActSubmission, _ outcome: FaceActOutcome, on row: PartFace.Row) -> Bool {
        if outcome.unresolved || sent.undoOf != nil || (outcome.failure != nil && sent.expectedCall.decides != nil) { return true }
        if sent.action == "set" {
            return sent.value != row.control?.saved && sent.expectedCall.matches(sent.value.flatMap { row.control?.settingCall($0) })
        }
        return row.offers(sent)
    }

    @ViewBuilder private func outcome(_ row: PartFace.Row, _ item: FaceItemID, word: String?) -> some View {
        let session = act.session, door = act.door, look = plan.look
        let named = word.map { $0 + ": " } ?? ""
        let name = word.map { plan.row.title + " · " + $0 } ?? row.title
        if let refusal = session[row: item.stateKey]?.refusal {
            Text(named + refusal.localizedDescription).foregroundStyle(look ? style.inks.outcome(refusal.effects) : style.inks.bad).textSelection(.enabled)
        }
        if act.staleDraft(item, row.control) {
            Button("Discard draft") {
                session.drafts.clear(session.draftKey(item))
                session[row: item.stateKey]?.refusal = nil
            }
        }
        let asking = session.asking(item, row)
        if let unsaved = session.unsaved(item, row) { Text(named + unsaved).foregroundStyle(.secondary).textSelection(.enabled) }
        if let operation = session.operation(for: item.stateKey) {
            if let outcome = operation.outcome, !operation.checking {
                if let words = asking ?? (FaceView.door != "mac" && session.landed(item) ? outcome.words ?? "Done." : nil) {
                    HStack(alignment: .firstTextBaseline, spacing: NativeAgentSpacing.xs) {
                        if session.landed(item) { FaceKept() }
                        Text(words).foregroundStyle(.secondary)
                    }
                }
                if stands(operation.submission, outcome, on: row) {
                    untaken(row, item, named: named)
                    if look { said(outcome, item, named: named) } else { settled(outcome, item, named: named) }
                    back(row, item)
                }
                if let undo = outcome.undo, !session.held(item) {
                    Button(word.map { "Undo " + $0 } ?? "Undo") {
                        session.submit(item, row: row.id, action: "undo", value: nil, call: undo, door: door,
                                       undoOf: operation.submission.id)
                    }.buttonStyle(FaceActionButtonStyle(fill: nil))
                }
            } else {
                #if os(macOS)
                if let asking { Text(asking).foregroundStyle(.secondary) }
                #else
                FaceWaitingLine(words: operation.cancelling ? "Waiting on cancellation — " + name
                                    : asking ?? "Waiting on " + (operation.checking ? "current state — " : "") + name,
                                cancel: { session.cancel(item) }, cancelLabel: door.cancellationLabel, cancelling: operation.cancelling,
                                rowTaps: false)
                #endif
            }
        } else if let asking { Text(asking).foregroundStyle(.secondary) }
        if session.unsureElsewhere(item, row) {
            Button("Check") { session.checkDecision(item, row, door: door) }.buttonStyle(FaceActionButtonStyle(fill: nil))
        }
    }

    @ViewBuilder private func untaken(_ row: PartFace.Row, _ item: FaceItemID, named: String) -> some View {
        if let control = row.control, control.text == nil, let given = act.session.given(item, on: control), given.state == .refused {
            Text(named + refused(control, control.words(given.value))).textSelection(.enabled)
        }
    }

    private func refused(_ control: PartFace.Control, _ tried: String) -> String {
        guard control.call?.grants == true else { return "\u{201C}\(tried)\u{201D} was not saved." }
        return "Still \(control.saved.map(control.words) ?? "as it was"); the change to \u{201C}\(tried)\u{201D} was not made."
    }

    @ViewBuilder private func back(_ row: PartFace.Row, _ item: FaceItemID) -> some View {
        if let control = row.control, act.session.given(item, on: control)?.state == .refused, act.session.refusedDraftStands(item) {
            Button(control.on.map { "Keep it " + ($0 ? "on" : "off") }
                   ?? (control.text == nil ? control.saved.map { "Keep " + control.words($0) } : nil) ?? "Put back what was saved") {
                act.session.putBack(item)
            }.buttonStyle(FaceActionButtonStyle(fill: nil))
        }
    }

    @ViewBuilder private func settled(_ outcome: FaceActOutcome, _ item: FaceItemID, named: String) -> some View {
        if let failure = outcome.failure {
            Text(named + failure.localizedDescription).foregroundStyle(style.inks.bad).textSelection(.enabled)
            if let words = outcome.words { Text(words).foregroundStyle(.secondary).textSelection(.enabled) }
            ForEach((failure.fields ?? [:]).keys.sorted(), id: \.self) { field in
                if let words = failure.fields?[field] { Text(field + ": " + words).foregroundStyle(style.inks.bad) }
            }
        }
        if outcome.unresolved {
            Text(named + (outcome.effects == .unknown ? "Not sure that went through. Check before trying again."
                : "Not finished yet. Check before trying again."))
                .foregroundStyle(.secondary)
            if let words = outcome.words { Text(words).foregroundStyle(.secondary).textSelection(.enabled) }
            Button("Check") { act.session.check(item, door: act.door) }.buttonStyle(FaceActionButtonStyle(fill: nil))
        }
    }

    @ViewBuilder private func said(_ outcome: FaceActOutcome, _ item: FaceItemID, named: String) -> some View {
        let fields = outcome.failure?.fields ?? [:]
        let line = outcome.said(besides: Array(fields.values))
        let ink = outcome.unresolved ? style.inks.trouble : outcome.failure.map { style.inks.outcome($0.effects) } ?? style.inks.trouble
        if let line { Text(named + line).foregroundStyle(ink).textSelection(.enabled) }
        if let words = outcome.words, outcome.failure != nil || outcome.unresolved, outcome.adds(words, to: line) {
            Text(words).foregroundStyle(.secondary).textSelection(.enabled)
        }
        ForEach(fields.keys.sorted(), id: \.self) { field in
            if let words = fields[field] { Text(field + ": " + words).foregroundStyle(ink) }
        }
        if outcome.unresolved { Button("Check") { act.session.check(item, door: act.door) }.buttonStyle(FaceActionButtonStyle(fill: nil)) }
    }
}

struct FaceKept: View {
    @Environment(\.faceStyle) private var style

    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .foregroundStyle(style.inks.calm)
            .transition(NativeAgentMotion.pop(from: NativeAgentMotion.markScale))
            .accessibilityLabel(Text("Done"))
    }
}

extension FaceActOutcome {
    static let unsure = "Not sure that went through."

    public func said(besides fields: [String] = []) -> String? {
        let reason = failure.map(\.message).flatMap { message in
            fields.contains(message) || (unresolved && message == Self.unsure) ? nil : message
        }
        guard unresolved else { return reason }
        return reason ?? (effects == .unknown || failure?.effects == .unknown ? Self.unsure + " Check before trying again."
            : "Not finished yet. Check before trying again.")
    }

    func adds(_ words: String, to line: String?) -> Bool {
        words != line && words != failure?.message && !(words.hasPrefix(Self.unsure) && line?.hasPrefix(Self.unsure) == true)
    }
}
