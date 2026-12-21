import CoreGraphics
import SwiftUI
import Foundation
#if os(iOS)
import UIKit
#endif
// Blueprint: | `FaceRowView+Act.swift` | `FaceRowAct`: what a `FaceRowView`'s parts do, read live when they do it: open, focus and activate the row, perform an action (a destructive one, or a control whose call asks to confirm, only through the user's confirmation), set and step a control, drag a slider live, submit, cancel and copy the row's words; record its trailing control's measured width in the page's drawing; and the action and Cancel buttons its parts draw |

@MainActor struct FaceRowAct {
    let row: PartFace.Row
    let item: FaceItemID
    let door: any FaceDoor
    let session: FacePageSession
    let focus: FocusState<FaceFocus?>.Binding
    let move: (FaceItemID, Int) -> Void
    let actions: [PartFace.Action]
    let primary: PartFace.Action?
    let source: UUID
    let text: String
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

    static func numberValue(_ number: PartFace.Control.Number, operation: FacePageSession.Operation?) -> Double? {
        guard let operation, operation.outcome == nil, operation.submission.action == "set" else { return number.value }
        guard case .double(let value)? = operation.submission.expectedCall.args["value"] else { return nil }
        return value
    }

    var key: String { session.draftKey(item) }
    var held: Bool { session.held(item) }
    var operation: FacePageSession.Operation? { session.operation(for: item.stateKey) }
    var sent: String? { operation?.outcome == nil ? operation?.submission.value : nil }
    var handlesRowKeys: Bool { focus.wrappedValue?.item == item && focus.wrappedValue != .control(item) }
    var disclosed: Bool { session[open: .row(item)] }
    var cancellationLabel: String { door.cancellationLabel }
    var pillDisabled: Bool { row.open == nil && (primary == nil || primary?.unavailable != nil || held) }

    func numberValue(_ number: PartFace.Control.Number) -> Double? { Self.numberValue(number, operation: operation) }
    func childItem(_ child: PartFace.Row) -> FaceItemID { FaceItemID(section: item.section, row: child.id) }
    func open(_ link: String) { door.open(link) }
    func cancel() { session.cancel(item) }
    func measured(_ width: CGFloat) { session[controlWidth: item.stateKey] = width }

    func tapped() {
        focus.wrappedValue = .row(item)
        if let link = row.open { door.open(link) }
    }

    @discardableResult func activate() -> Bool {
        if let link = row.open { door.open(link); return true }
        if let primary { perform(primary); return true }
        return false
    }

    func perform(_ action: PartFace.Action) {
        guard !held, action.unavailable == nil else { return }
        if action.role == .destructive {
            pendingConfirmation = .init(source: .row(source), title: action.label + " — " + row.title,
                                        label: action.label, role: .destructive) { run(action) }
        } else { run(action) }
    }

    private func run(_ action: PartFace.Action) {
        if let link = action.open { door.open(link) }
        else { submit(action.id, nil, action.call) }
    }

    func set(_ value: String, _ control: PartFace.Control) {
        guard !held else { return }
        let call = control.settingCall(value)
        if let question = control.confirm, !question.isEmpty {
            pendingConfirmation = .init(source: .control(source), title: question, label: "Change", role: nil) {
                submit("set", value, call)
            }
        } else { submit("set", value, call) }
    }

    func changeNumber(_ number: PartFace.Control.Number, direction: Double, control: PartFace.Control) {
        guard let current = numberValue(number) else { return }
        let value = current + direction * (number.step ?? 1)
        guard value.isFinite, number.min.map({ value >= $0 }) != false, number.max.map({ value <= $0 }) != false else { return }
        set(String(value), control)
    }

    func live(_ control: PartFace.Control) -> ((Double?) -> Bool)? {
        guard control.confirm?.isEmpty != false else { return nil }
        return { moved in
            session.drag(item, row: row.id, to: moved.map { String($0) }, call: moved.flatMap { control.settingCall(String($0)) },
                         door: door, revision: row.pageRevision)
        }
    }

    func dismiss(_ source: FaceConfirmations.Source) {
        if pendingConfirmation?.source == source { pendingConfirmation = nil }
    }

    func submit(_ action: String, _ value: String?, _ call: PartFace.Call?) {
        session.submit(item, row: row.id, action: action, value: value, call: call, door: door,
                       expectedPageRevision: row.pageRevision)
    }

    func copy() {
        #if os(macOS)
        MacClipboard.copyForUser(text)
        #elseif os(iOS)
        UIPasteboard.general.string = text
        #endif
    }

    func button(_ action: PartFace.Action) -> some View {
        Button(action.label + (action.unavailable.map { " (unavailable: " + $0 + ")" } ?? "")) { perform(action) }
            .disabled(held || action.unavailable != nil)
    }

    func cancelButton(cancelling: Bool) -> some View {
        Button(door.cancellationLabel) { session.cancel(item) }.disabled(cancelling).buttonStyle(.plain)
    }
}
