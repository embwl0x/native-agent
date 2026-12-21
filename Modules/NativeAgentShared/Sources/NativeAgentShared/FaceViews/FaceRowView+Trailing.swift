import CoreGraphics
import SwiftUI
import Foundation
// Blueprint: | `FaceRowView+Trailing.swift` | A `FaceRowView`'s trailing side (`FaceRowTrailing`): its action slot beside a row with nothing else trailing, its status giving way to its actions on hover, or else its status with, in the house look, a wait and its Cancel before it, one structure either way so a control in it keeps its state when the wait comes and goes, the status's width measured in every look into the page's drawing whenever it holds the row's control (a field drawn apart is measured where it is drawn), so a control coming to the row is measured even at the status's old width; the status itself (`FaceRowStatus`: the inline group, a control, a meter and value, a time or the open chevron; in the house look a value that is done in the quiet ink), the inline group's cells (`FaceRowGroup`, each a `FaceRowView` cell, a column the row lacks held unseen), a cell (`FaceRowCell`) and the control (`FaceRowControl`: a field, slider, stepper, date, switch or choice) |

struct FaceRowTrailing: View {
    let plan: FaceRowPlan
    let act: FaceRowAct
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if plan.actionsBeside {
            FaceRowLine(spacing: NativeAgentSpacing.sm) {
                FaceRowSlot(plan: plan, act: act, showing: true, alignment: .trailing)
                if plan.row.open != nil { FaceRowStatus(plan: plan, act: act) }
            }
        } else if plan.actionsOnHover {
            ZStack(alignment: .trailing) {
                FaceRowStatus(plan: plan, act: act).opacity(plan.showing || plan.pending ? 0 : 1).accessibilityHidden(plan.showing)
                FaceRowSlot(plan: plan, act: act, showing: plan.showing, alignment: .trailing)
                    .frame(width: plan.showing || plan.pending ? nil : 0, alignment: .trailing)
            }
            .animation(Animation.respecting(.faceHover, reduceMotion: reduceMotion), value: plan.showing)
        } else {
            HStack(spacing: NativeAgentSpacing.sm) {
                if plan.look, plan.row.group.isEmpty, !plan.slotsActions, plan.pending {
                    FaceRowPending(act: act, cancelling: plan.cancelling)
                }
                FaceRowStatus(plan: plan, act: act)
                    .onGeometryChange(for: CGFloat?.self) { [measures = plan.measuresControl && !plan.fieldApart] in
                        measures ? $0.size.width : nil
                    } action: { width in
                        if let width { act.measured(width) }
                    }
            }
        }
    }
}

struct FaceRowStatus: View {
    let plan: FaceRowPlan
    let act: FaceRowAct
    @Environment(\.faceStyle) private var style

    var body: some View {
        VStack(alignment: plan.compact ? .leading : .trailing, spacing: 2) {
            if !plan.row.group.isEmpty { FaceRowGroup(plan: plan, act: act) }
            if let control = plan.row.control, !plan.fieldApart { FaceRowControl(plan: plan, act: act, control: control) }
            if plan.row.meter != nil || plan.row.value?.isEmpty == false {
                FaceRowLine(spacing: 8, fillsLast: true) {
                    if let meter = plan.row.meter { FaceMeterBar(meter: meter, ink: FaceTone.ink(plan.row.tone, inks: style.inks)) }
                    if let value = plan.row.value, !value.isEmpty {
                        Text(value).font(style.value).foregroundStyle(statusInk).lineLimit(1)
                    }
                }
            }
            if let at = plan.row.at {
                Text(FaceTime.short(at) ?? at).font(plan.look ? style.value : .caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
            } else if plan.row.open != nil && plan.row.control == nil && plan.row.value == nil {
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
    }

    private var statusInk: AnyShapeStyle {
        guard plan.look, plan.row.tone == .done else { return FaceTone.ink(plan.row.tone, inks: style.inks) }
        return AnyShapeStyle(.secondary)
    }
}

struct FaceRowGroup: View {
    let plan: FaceRowPlan
    let act: FaceRowAct
    @Environment(\.faceStyle) private var style

    var body: some View {
        FaceGroupCells(spacing: style.insets.trailing, lineSpacing: 4) {
            ForEach(plan.columns.isEmpty ? plan.row.group : plan.columns) { column in
                let child = plan.row.group.first(where: { $0.title == column.title })
                Group {
                    if let child {
                        cell(child).id(child.id)
                    } else {
                        cell(column, item: FaceItemID(section: act.item.section, row: "unseen:" + plan.row.id + "/" + column.id))
                            .disabled(true).hidden().accessibilityHidden(true).id("unseen:" + column.id)
                    }
                }
                .layoutValue(key: FaceUnseenCell.self, value: child == nil)
            }
        }
    }

    private func cell(_ child: PartFace.Row, item: FaceItemID? = nil) -> FaceRowView {
        FaceRowView(row: child, item: item ?? act.childItem(child), door: act.door, session: act.session, focus: act.focus, move: act.move,
                    sectionStyle: plan.sectionStyle, waiting: false, connectsTimeline: false, cellOf: plan.row.title)
    }
}

struct FaceRowCell: View {
    let plan: FaceRowPlan
    let act: FaceRowAct
    @Environment(\.faceStyle) private var style

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(plan.row.title).font(style.detail).foregroundStyle(.secondary).lineLimit(1).fixedSize().accessibilityHidden(true)
            if let control = plan.row.control {
                FaceRowControl(plan: plan, act: act, control: control).controlSize(.small)
                    .opacity(plan.pending ? 0 : 1)
                    .overlay { if plan.pending { ProgressView().controlSize(.mini) } }
            }
        }
        .faceHelp(plan.row.detail)
    }
}

struct FaceRowControl: View {
    let plan: FaceRowPlan
    let act: FaceRowAct
    let control: PartFace.Control
    @Environment(\.faceStyle) private var style

    var body: some View {
        if let text = control.text {
            FaceFieldInput.line(plan.label, placeholder: control.placeholder ?? "", text: Binding(
                get: { act.session.drafts.value(act.key, seed: text) }, set: { act.session.drafts.set($0, for: act.key, baseline: text) }))
                .frame(maxWidth: .infinity).focused(act.focus, equals: .control(act.item))
                .onSubmit {
                    let value = act.session.drafts.value(act.key, seed: text)
                    act.submit("set", value, control.settingCall(value))
                    act.focus.wrappedValue = nil
                }
        } else if let number = control.number {
            if let value = act.numberValue(number), let scale = number.sliderScale {
                FaceSlider(label: plan.label, value: value, scale: scale, settle: { act.set(String($0), control) }, live: act.live(control))
                .onChange(of: plan.row.pageRevision) { _, now in act.session.revised(act.item, row: plan.row.id, to: now) }
                .focused(act.focus, equals: .control(act.item)).disabled(act.held)
            } else if let value = act.numberValue(number) {
                FaceFieldInput.number(plan.label, words: PartFace.amount(value),
                                      increment: { act.changeNumber(number, direction: 1, control: control) },
                                      decrement: { act.changeNumber(number, direction: -1, control: control) })
                .focused(act.focus, equals: .control(act.item)).disabled(act.held)
            }
        } else if let iso = control.date {
            switch parsedDate(act.sent ?? iso) {
            case .success(let date):
                FaceFieldInput.date(plan.label, value: Binding(get: { date }, set: { act.set($0.ISO8601Format(), control) }))
                    .focused(act.focus, equals: .control(act.item)).disabled(act.held)
            case .failure(let failure): Text("The date is unreadable: " + failure.localizedDescription).foregroundStyle(style.inks.bad)
            }
        } else if let on = control.on {
            FaceFieldInput.toggle(plan.label, value: Binding(get: { act.sent.map { $0 == "on" } ?? on }, set: { act.set($0 ? "on" : "off", control) }))
                .focused(act.focus, equals: .control(act.item))
                .disabled(act.held)
        } else if let options = control.options {
            FaceFieldInput.choice(plan.label, options: options,
                                  value: Binding(get: { act.sent ?? control.selected ?? "" }, set: { act.set($0, control) }), allowsEmpty: false,
                                  narrows: control.call.map { !FaceFence.carries($0) } ?? false)
            .focused(act.focus, equals: .control(act.item))
            .disabled(act.held)
        }
    }

    private func parsedDate(_ iso: String) -> Result<Date, any Error> {
        Result { try Date.ISO8601FormatStyle().parse(iso) }
    }
}
