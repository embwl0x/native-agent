import CoreGraphics
import SwiftUI
import Foundation
// Blueprint: | `FaceRowView+Item.swift` | A `FaceRowView` line as one focusable item (`FaceRowItem`: its context menu, unless its words are selectable text, its spoken actions and its keys: arrows move and disclose, Return acts, Space flips a switch, Command-C copies; a swipe on the phone), its surface over its settled act (`FaceRowContent`), the surface itself (`FaceRowSurface`: a flow's pill, or the framed fields with the hover band and, on the Mac, the floating wait or hover actions in one overlay that is always there, so the fields keep their identity whichever shows), the floating chip (`FaceRowFloat`), the fields or selectable words (`FaceRowBody`) and a flow's plain pill (`FaceRowPill`) |

struct FaceRowItem: View {
    let plan: FaceRowPlan
    let act: FaceRowAct
    @Binding var hovering: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            #if os(macOS)
            if plan.selectsInlineText { FaceRowContent(plan: plan, act: act) }
            else { FaceRowContent(plan: plan, act: act).contextMenu { menu } }
            #else
            FaceRowContent(plan: plan, act: act).contextMenu { menu }
            #endif
        }
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(act.text))
            .accessibilityActions { accessibleActions }
            #if os(macOS)
            .focusable().focused(act.focus, equals: .row(act.item))
            .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                guard act.handlesRowKeys else { return .ignored }
                act.move(act.item, press.key == .downArrow ? 1 : -1)
                return .handled
            }
            .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                guard act.handlesRowKeys, plan.discloses else { return .ignored }
                let expand = press.key == .rightArrow
                guard act.disclosed != expand else { return .ignored }
                withAnimation(Animation.respecting(.snappy, reduceMotion: reduceMotion)) {
                    act.session[open: .row(act.item)] = expand
                }
                return .handled
            }
            .onKeyPress(.return) {
                if case .action(let focusedItem, let id)? = act.focus.wrappedValue, focusedItem == act.item,
                   let action = act.actions.first(where: { $0.id == id }) {
                    act.perform(action); return .handled
                }
                guard act.focus.wrappedValue == .row(act.item) else { return .ignored }
                return act.activate() ? .handled : .ignored
            }
            .onKeyPress(.space) {
                guard act.focus.wrappedValue == .row(act.item), let control = act.row.control, let on = control.on else { return .ignored }
                act.set((act.sent.map { $0 == "on" } ?? on) ? "off" : "on", control)
                return .handled
            }
            .onKeyPress(characters: CharacterSet(charactersIn: "c")) { press in
                guard press.modifiers == .command, act.handlesRowKeys else { return .ignored }
                act.copy(); return .handled
            }
            #else
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                ForEach(act.actions) { action in
                    Button(action.label) { act.perform(action) }
                        .foregroundStyle(.primary)
                        .buttonStyle(.automatic)
                        .disabled(act.held || action.unavailable != nil)
                }
            }
            #endif
    }

    @ViewBuilder private var menu: some View {
        if let link = act.row.open { Button(act.row.title) { act.open(link) } }
        ForEach(act.actions) { action in act.button(action) }
        if plan.pending { Button(act.cancellationLabel) { act.cancel() } }
        groupCancels
        Divider()
        Button("Copy") { act.copy() }
    }

    @ViewBuilder private var accessibleActions: some View {
        if let link = act.row.open { Button(act.row.title) { act.open(link) } }
        ForEach(act.actions) { action in act.button(action) }
        if plan.pending { Button(act.cancellationLabel) { act.cancel() } }
        groupCancels
        Button("Copy") { act.copy() }
    }

    @ViewBuilder private var groupCancels: some View {
        ForEach(act.row.group.filter { act.session.held(act.childItem($0)) }) { child in
            Button(act.cancellationLabel + " — " + child.title) { act.session.cancel(act.childItem(child)) }
        }
    }
}

struct FaceRowContent: View {
    let plan: FaceRowPlan
    let act: FaceRowAct

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            FaceRowSurface(plan: plan, act: act)
            FaceRowOutcome(plan: plan, act: act)
        }
        .contentShape(Rectangle())
    }
}

struct FaceRowSurface: View {
    let plan: FaceRowPlan
    let act: FaceRowAct
    @Environment(\.faceStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if plan.pill, let leads = plan.leadsStrip {
            FaceRowKitPill(plan: plan, act: act, leads: leads)
        } else if plan.pill {
            FaceRowPill(plan: plan, act: act)
        } else {
            FaceRowBody(plan: plan, act: act)
                .frame(maxWidth: .infinity, minHeight: max(0, style.minimumHeight - style.insets.top - style.insets.bottom), alignment: .leading)
                .padding(plan.rowInsets)
                .background {
                    (plan.showing ? style.elevation : Color.clear)
                        .animation(Animation.respecting(.faceHover, reduceMotion: reduceMotion), value: plan.showing)
                }
                #if os(macOS)
                .overlay(alignment: plan.compact && plan.measuresControl ? .topTrailing : .trailing) {
                    if plan.floats {
                        let inset = !plan.compact && plan.measuresControl && !plan.pending ? plan.trailingWidth + 12 : 0
                        FaceRowFloat(plan: plan, act: act)
                            .padding(.leading, plan.rowInsets.leading)
                            .padding(.trailing, plan.rowInsets.trailing + inset)
                            .padding(.top, plan.compact && plan.measuresControl && !plan.pending ? plan.rowInsets.top : 0)
                    }
                }
                #endif
        }
    }
}

#if os(macOS)
struct FaceRowFloat: View {
    let plan: FaceRowPlan
    let act: FaceRowAct
    @Environment(\.faceStyle) private var style

    var body: some View {
        if plan.pending {
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini)
                act.cancelButton(cancelling: plan.cancelling)
            }
            .font(style.detail).padding(NativeAgentSpacing.xs).background(style.actionSurface, in: chip)
        } else if !plan.keepsActions, !act.actions.isEmpty, plan.showing,
                  !plan.row.group.isEmpty || !plan.measuresControl || plan.trailingWidth > 0 {
            FaceRowStrip(plan: plan, act: act).padding(NativeAgentSpacing.xs).background(style.actionSurface, in: chip)
        }
    }

    private var chip: RoundedRectangle {
        RoundedRectangle(cornerRadius: NativeAgentRadius.control, style: .continuous)
    }
}
#endif

struct FaceRowBody: View {
    let plan: FaceRowPlan
    let act: FaceRowAct

    var body: some View {
        #if os(macOS)
        if plan.selectsInlineText {
            SelectableFaceRowText(row: plan.row, copyText: act.text, session: act.session)
        } else { FaceRowFields(plan: plan, act: act) }
        #else
        FaceRowFields(plan: plan, act: act)
        #endif
    }
}

struct FaceRowPill: View {
    let plan: FaceRowPlan
    let act: FaceRowAct
    @Environment(\.faceStyle) private var style

    var body: some View {
        HStack(spacing: 8) {
            Button { _ = act.activate() } label: {
                Text(plan.row.title).font(.callout).lineLimit(1)
                    .foregroundStyle(plan.row.tone == .failed ? AnyShapeStyle(FaceTone.color(.failed, inks: style.inks)) : AnyShapeStyle(.primary))
                    .opacity(plan.pending ? 0 : 1)
                    .overlay { if plan.pending { ProgressView().controlSize(.mini) } }
                    .padding(.horizontal, 12).padding(.vertical, 6).background(Capsule().fill(.foreground.opacity(0.14)))
            }
            .buttonStyle(.plain)
            .disabled(act.pillDisabled)
            .accessibilityHint(Text(plan.row.detail ?? ""))
            .faceHelp(plan.row.detail)
            if plan.pending { act.cancelButton(cancelling: plan.cancelling).font(style.detail) }
        }
    }
}
