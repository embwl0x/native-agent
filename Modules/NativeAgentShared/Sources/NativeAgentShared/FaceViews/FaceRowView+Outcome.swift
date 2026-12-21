import SwiftUI
// Blueprint: | `FaceRowView+Outcome.swift` | `FaceRowOutcome`, a `FaceRowView`'s settled act beneath a row and each of its group cells: where the row is not in the house look (`look` false: the phone, and every row `FaceFence.keepsMain` keeps) a refusal or failure in the door's bad ink with its field errors and an unresolved act said plainly with a Check button; in the house look each thing said once (`FaceActOutcome.said`): the failure's own reason unless a field error already gives it, else for an unresolved act "Not sure that went through. Check before trying again." or "Not finished yet. Check before trying again.", in the trouble ink for a refusal or an unresolved act and the `bad` ink for a failure after known effects, its words only when they say something else (a second "Not sure that went through." never), every field error, and Check while unresolved; an Undo while the act can be undone, a pill's reason it is unavailable, and on the phone the wait for an act in flight |

struct FaceRowOutcome: View {
    let plan: FaceRowPlan
    let act: FaceRowAct
    @Environment(\.faceStyle) private var style

    var body: some View {
        if plan.pill, let reason = act.primary?.unavailable { Text(reason).font(style.detail).foregroundStyle(.secondary) }
        outcome(plan.row, act.item, word: nil)
        ForEach(plan.row.group) { child in outcome(child, act.childItem(child), word: child.title) }
    }

    @ViewBuilder private func outcome(_ row: PartFace.Row, _ item: FaceItemID, word: String?) -> some View {
        let session = act.session, door = act.door, look = plan.look
        let named = word.map { $0 + ": " } ?? ""
        let name = word.map { plan.row.title + " · " + $0 } ?? row.title
        if let refusal = session[row: item.stateKey]?.refusal {
            Text(named + refusal.localizedDescription).foregroundStyle(look ? style.inks.outcome(refusal.effects) : style.inks.bad).textSelection(.enabled)
        }
        if let operation = session.operation(for: item.stateKey) {
            if let outcome = operation.outcome, !operation.checking {
                if look { said(outcome, item, named: named) } else {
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
                        Button("Check") { session.check(item, door: door) }.buttonStyle(FaceActionButtonStyle(fill: nil))
                    }
                }
                if let undo = outcome.undo, !session.held(item) {
                    Button(word.map { "Undo " + $0 } ?? "Undo") {
                        session.submit(item, row: row.id, action: "undo", value: nil, call: undo, door: door,
                                       undoOf: operation.submission.id, expectedPageRevision: row.pageRevision)
                    }.buttonStyle(FaceActionButtonStyle(fill: nil))
                }
            } else {
                #if !os(macOS)
                FaceWaitingLine(words: operation.cancelling ? "Waiting on cancellation — " + name
                                    : "Waiting on " + (operation.checking ? "current state — " : "") + name,
                                cancel: { session.cancel(item) }, cancelLabel: door.cancellationLabel, cancelling: operation.cancelling,
                                rowTaps: false)
                #endif
            }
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

extension FaceActOutcome {
    static let unsure = "Not sure that went through."

    func said(besides fields: [String]) -> String? {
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
