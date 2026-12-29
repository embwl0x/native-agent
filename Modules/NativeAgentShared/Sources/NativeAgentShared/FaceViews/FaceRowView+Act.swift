import CoreGraphics
import SwiftUI
import Foundation
#if os(iOS)
import UIKit
#endif
// Blueprint: | `FaceRowView+Act.swift` | `FaceRowAct`: what a `FaceRowView`'s parts do, read live when they do it: open the row's link (the row noted in the session as the one touched, so a refusal is said on it), do the row's one deed (`deed`: open, else unfold, else its lead action where `FaceFence.follows` it, so a press on a row never writes, sends, decides or removes), press a pill's own button, perform an action (a destructive one, one that carries its own question, or a control whose call asks to confirm, only through the user's confirmation), set and step a control, drag a slider live, submit, cancel and copy the row's words; record its trailing control's measured width in the page's drawing; and the action and Cancel buttons its parts draw, a menu's entry with the reason it is unavailable under its name |

@MainActor struct FaceRowAct {
    let row: PartFace.Row
    let item: FaceItemID
    let host: FaceHost
    let scope: String?
    let session: FacePageSession
    let focus: FocusState<FaceFocus?>.Binding
    let actions: [PartFace.Action]
    let primary: PartFace.Action?
    let source: UUID
    let text: String
    let pieceExposure: FaceAction<(PartFace.Row, Bool)>?
    #if os(macOS)
    let confirmations: FaceConfirmations

    private var pendingConfirmation: FaceConfirmations.Request? {
        get { confirmations.pending }
        nonmutating set { confirmations.pending = newValue }
    }
    #else
    let confirmation: Binding<FaceConfirmations.Request?>

    private var pendingConfirmation: FaceConfirmations.Request? {
        get { confirmation.wrappedValue }
        nonmutating set { confirmation.wrappedValue = newValue }
    }
    #endif

    var door: any FaceDoor { host.door(scope) }
    var key: String { session.draftKey(item) }
    var held: Bool { session.held(item) || FaceDecisions.shared[row] != nil }
    var handlesRowKeys: Bool { focus.wrappedValue?.item == item && focus.wrappedValue != .control(item) }
    var disclosed: Bool { session[open: .row(item)] }
    var cancellationLabel: String { door.cancellationLabel }
    var buttonFocus: FaceFocus { .action(item, row.open == nil ? primary?.id ?? "open" : "open") }
    var pillDisabled: Bool { row.open == nil && (primary == nil || primary?.unavailable != nil || held) }

    func drawn(_ control: PartFace.Control) -> String? { session.drawn(item, control) }
    func childItem(_ child: PartFace.Row) -> FaceItemID { FaceItemID(section: item.section, row: child.id) }
    func move(_ direction: Int) { host.move(item, direction) }
    func cancel() { session.cancel(item) }
    func measured(_ width: CGFloat) { session[controlWidth: item.stateKey] = width }

    func open(_ link: String) {
        session.touch(item)
        if row.id.hasPrefix(KnownWord.piecePrefix) { pieceExposure?((row, true)) }
        door.open(link)
    }

    @discardableResult func deed() -> Bool {
        if let link = row.open { open(link); return true }
        if row.unfolds {
            NativeAgentMotion.show(.moved) { session[open: .row(item)].toggle() }
            return true
        }
        guard let primary, primary.unavailable == nil, FaceFence.follows(primary) else { return false }
        perform(primary)
        return true
    }

    func press() {
        if let link = row.open { open(link) } else if let primary { perform(primary) }
    }

    func perform(_ action: PartFace.Action) {
        guard !held, action.unavailable == nil else { return }
        if action.needsConfirmation {
            pendingConfirmation = .init(source: .row(source),
                title: action.confirm ?? (action.label == row.title ? row.title : action.label + " — " + row.title),
                label: action.label, role: action.role == .destructive ? .destructive : nil) { run(action) }
        } else { run(action) }
    }

    private func run(_ action: PartFace.Action) {
        if let link = action.open { open(link) }
        else { submit(action.id, nil, action.call) }
    }

    func staleDraft(_ item: FaceItemID, _ control: PartFace.Control?) -> Bool {
        guard let origin = session.drafts.origin(session.draftKey(item)) else { return false }
        return origin.showing != control?.call?.paneShowing
    }

    func set(_ value: String, _ control: PartFace.Control) {
        guard !held else { return }
        if control.text != nil, staleDraft(item, control) {
            session.editRow(item.stateKey).refusal = .init(code: "stale_row", message: "This pane was shown again. Discard the old edit before setting it.", cause: nil, effects: .none)
            return
        }
        if value == control.saved, session.given(item, on: control)?.state == .refused { return session.putBack(item) }
        let call = control.settingCall(value)
        if let question = control.question(value) {
            pendingConfirmation = .init(source: .control(source), title: question, label: "Change", role: nil) {
                submit("set", value, call)
            }
        } else { submit("set", value, call) }
    }

    func changeNumber(_ number: PartFace.Control.Number, direction: Double, control: PartFace.Control) {
        guard let current = drawn(control).flatMap(Double.init) else { return }
        let value = current + direction * (number.step ?? 1)
        guard value.isFinite, number.min.map({ value >= $0 }) != false, number.max.map({ value <= $0 }) != false else { return }
        set(String(value), control)
    }

    func live(_ control: PartFace.Control) -> ((Double?) -> Bool)? {
        guard control.confirm?.isEmpty != false else { return nil }
        return { moved in
            session.drag(item, row: row.id, from: control.saved, to: moved.map { String($0) }, call: moved.flatMap { control.settingCall(String($0)) },
                         door: door)
        }
    }

    func dismiss(_ source: FaceConfirmations.Source) {
        if pendingConfirmation?.source == source { pendingConfirmation = nil }
    }

    private func submit(_ action: String, _ value: String?, _ call: PartFace.Call?) {
        session.submit(item, row: row.id, action: action, value: value, call: call, door: door)
    }

    func copy() {
        #if os(macOS)
        MacClipboard.copyForUser(text)
        #elseif os(iOS)
        UIPasteboard.general.string = text
        #endif
    }

    func button(_ action: PartFace.Action) -> some View {
        Button(action.label) { perform(action) }.disabled(held || action.unavailable != nil)
    }

    func entry(_ action: PartFace.Action) -> some View {
        Button { perform(action) } label: {
            Text(action.label)
            if let reason = action.unavailable { Text(reason) }
        }
        .disabled(held || action.unavailable != nil)
    }

    func cancelButton(cancelling: Bool) -> some View {
        Button(door.cancellationLabel) { session.cancel(item) }.disabled(cancelling).buttonStyle(.plain)
    }
}
