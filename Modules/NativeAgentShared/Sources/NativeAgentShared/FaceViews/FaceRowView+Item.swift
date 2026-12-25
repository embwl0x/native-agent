import CoreGraphics
import SwiftUI
import Foundation
// Blueprint: | `FaceRowView+Item.swift` | A `FaceRowView` line as one focusable item (`FaceRowItem`: its context menu, unless its words are selectable text, its spoken actions and its keys: a click, Return and VoiceOver's press all do its one deed (`FaceRowAct.deed`), a click anywhere on it on a Mac page and on its words elsewhere (`FaceRowPress`), a drag or its menu takes it out of the page where a window can hold it (`FaceRowLift`), arrows move and disclose, Space flips a switch, Command-C copies; a swipe on the phone), its surface over its settled act and the window's own line about it (`FaceRowContent`), the surface itself (`FaceRowSurface`: a flow's pill, or the framed fields with the hover band and, on the Mac, the hover actions floating in an overlay that is always there, so the fields keep their identity), the floating wait only for a row with an inline group or no words; the floating chip (`FaceRowFloat`), the fields or selectable words (`FaceRowBody`) and a flow's plain pill (`FaceRowPill`) |

struct FaceRowItem: View {
    let plan: FaceRowPlan
    let act: FaceRowAct
    @Binding var hovering: Bool
    @Environment(FaceAttention.self) private var attention: FaceAttention?
    @Environment(\.faceTakesOut) private var takesOut
    @Environment(\.faceRowsPage) private var page

    var body: some View {
        Group {
            #if os(macOS)
            if plan.selectsInlineText { FaceRowContent(plan: plan, act: act) }
            else { FaceRowContent(plan: plan, act: act).contextMenu { menu(accessible: false) } }
            #else
            FaceRowContent(plan: plan, act: act).contextMenu { menu(accessible: false) }
            #endif
        }
            .modifier(FaceRowPress(act: act, whole: true, on: !plan.selectsInlineText))
            #if os(macOS)
            .modifier(FaceRowLift(act: act, on: !plan.selectsInlineText))
            #endif
            .onHover {
                hovering = $0
                if let about = act.row.about { attention?.point($0 ? about : nil, by: act.item) }
            }
            .onChange(of: plan.focused) { _, now in
                if let about = act.row.about { attention?.point(now ? about : nil, by: act.item) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(act.text))
            .accessibilityAction { act.deed() }
            .accessibilityActions { menu(accessible: true) }
            #if os(macOS)
            .focusable().focused(act.focus, equals: .row(act.item))
            .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                guard act.handlesRowKeys else { return .ignored }
                act.move(press.key == .downArrow ? 1 : -1)
                return .handled
            }
            .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                guard act.handlesRowKeys, plan.discloses else { return .ignored }
                let expand = press.key == .rightArrow
                guard act.disclosed != expand else { return .ignored }
                NativeAgentMotion.show(.moved) {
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
                if act.deed() { return .handled }
                guard let about = act.row.about else { return .ignored }
                attention?.hold(about)
                return .handled
            }
            .onKeyPress(.space) {
                guard act.focus.wrappedValue == .row(act.item), let control = act.row.control, let on = control.on else { return .ignored }
                act.set((act.drawn(control).map { $0 == "on" } ?? on) ? "off" : "on", control)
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

    @ViewBuilder private func menu(accessible: Bool) -> some View {
        if let link = act.row.open { Button(act.row.title) { act.open(link) } }
        ForEach(act.actions) { action in act.button(action) }
        if plan.pending { Button(act.cancellationLabel) { act.cancel() } }
        ForEach(act.row.group.filter { act.session.held(act.childItem($0)) }) { child in
            Button(act.cancellationLabel + " — " + child.title) { act.session.cancel(act.childItem(child)) }
        }
        if accessible, let about = act.row.about { Button("Point at " + about) { attention?.hold(about, byPerson: false) } }
        if let takesOut, let address = act.address(on: page) { Button("Take out") { takesOut.stand(address, act.row.title) } }
        if !accessible { Divider() }
        Button("Copy") { act.copy() }
    }
}

struct FaceRowPress: ViewModifier {
    let act: FaceRowAct
    let whole: Bool
    var on = true
    @Environment(\.faceScroll) private var scroll
    @Environment(FaceAttention.self) private var attention: FaceAttention?

    func body(content: Content) -> some View {
        let deeds = (scroll != nil) == whole
        content.contentShape(Rectangle())
            .gesture(TapGesture().onEnded {
                guard act.focus.wrappedValue != .control(act.item) else { return }
                act.focus.wrappedValue = .row(act.item)
                if deeds, act.deed() { return }
                if let about = act.row.about { attention?.hold(about) } else { attention?.letGo() }
            }, isEnabled: on && (deeds || whole && act.row.about != nil))
    }
}

struct FaceRowContent: View {
    let plan: FaceRowPlan
    let act: FaceRowAct

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            FaceRowSurface(plan: plan, act: act)
            FaceRowOutcome(plan: plan, act: act)
            if !plan.pill {
                FaceRowNote(rows: [act.row], insets: EdgeInsets(top: 0, leading: plan.rowInsets.leading, bottom: plan.rowInsets.bottom,
                                                                trailing: plan.rowInsets.trailing))
            }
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
                        .animation(Animation.respecting(NativeAgentMotion.quickCurve, reduceMotion: reduceMotion), value: plan.showing)
                    if let about = plan.row.about { FaceNamedGround(name: about) }
                }
                .modifier(FaceLit(item: act.item, session: act.session))
                #if os(macOS)
                .overlay(alignment: plan.compact && plan.measuresControl ? .topTrailing : .trailing) {
                    if plan.floats {
                        let inset = !plan.compact && plan.measuresControl ? plan.trailingWidth + 12 : 0
                        FaceRowFloat(plan: plan, act: act)
                            .padding(.leading, plan.rowInsets.leading)
                            .padding(.trailing, plan.rowInsets.trailing + inset)
                            .padding(.top, plan.compact && plan.measuresControl ? plan.rowInsets.top : 0)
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
        if plan.works, !plan.row.group.isEmpty || !plan.speaks {
            FaceRowPending(act: act, plan: plan)
                .padding(NativeAgentSpacing.xs).background(style.actionSurface, in: chip)
        } else if !plan.works, !plan.keepsActions, !act.actions.isEmpty, plan.showing,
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
            Button { act.press() } label: {
                Text(plan.row.title).font(.callout).lineLimit(1)
                    .foregroundStyle(plan.row.tone == .failed ? AnyShapeStyle(FaceTone.color(.failed, inks: style.inks)) : AnyShapeStyle(.primary))
                    .padding(.horizontal, 12).padding(.vertical, 6).background(Capsule().fill(.foreground.opacity(0.14)))
            }
            .buttonStyle(.plain)
            .focused(act.focus, equals: act.buttonFocus)
            .disabled(act.pillDisabled)
            .accessibilityHint(Text(plan.row.detail ?? ""))
            .faceHelp(plan.row.detail)
            if FaceView.door == "mac", plan.works { FaceRowPending(act: act, plan: plan) }
        }
    }
}
