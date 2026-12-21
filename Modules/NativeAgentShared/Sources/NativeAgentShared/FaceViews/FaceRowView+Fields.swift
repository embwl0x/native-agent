import CoreGraphics
import SwiftUI
// Blueprint: | `FaceRowView+Fields.swift` | A `FaceRowView`'s fields outside a pill (`FaceRowFields`): a title beside or above its inline group, or the row's words (`FaceRowSpoken`), the action strip or slot beneath when the row keeps it there, and a timeline's connecting rule; the row's words in either look in one structure, so the status and a control in it keep their identity when the section's look changes: the title (`FaceRowKitTitle` in the house look, else `FaceRowHeading`) and its status on one line, or in a narrow row the status beneath; in the house look the detail on its own full-width lines (`FaceDetailLines`, folded only for a row that `moves`, whole for one that stays put), a typed field on a line of its own, measured there, and a wait with its Cancel wherever the row has room for it, beneath when it has none; and the title with its marks and detail that a tap focuses and opens (`FaceRowHeading`) |

struct FaceRowFields: View {
    let plan: FaceRowPlan
    let act: FaceRowAct

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !plan.row.group.isEmpty {
                FaceBesideOrBeneath(spacing: 12, lineSpacing: 4) {
                    FaceRowHeading(plan: plan, act: act)
                        #if os(macOS)
                        .frame(minHeight: (!plan.keepsActions && !act.actions.isEmpty) || plan.pending ? 32 : 0, alignment: .leading)
                        .overlay(alignment: .trailing) { FaceRowFloat(plan: plan, act: act) }
                        #endif
                    FaceRowTrailing(plan: plan, act: act)
                }
            } else if plan.speaks {
                FaceRowSpoken(plan: plan, act: act)
            }
            if plan.stripBeneath {
                if plan.slotsActions { FaceRowSlot(plan: plan, act: act, showing: true, alignment: .leading).padding(.leading, plan.titleLeading) }
                else { FaceRowStrip(plan: plan, act: act).padding(.leading, plan.titleLeading) }
            }
        }
        .background(alignment: .topLeading) {
            if plan.connectsTimeline && !plan.inList {
                Rectangle().fill(.foreground.opacity(0.14))
                    .frame(width: 1)
                    .padding(.top, 13)
                    .padding(.bottom, -(plan.rowInsets.top + plan.rowInsets.bottom + 6))
                    .offset(x: 3 - plan.leading)
            }
        }
    }
}

struct FaceRowSpoken: View {
    let plan: FaceRowPlan
    let act: FaceRowAct

    var body: some View {
        VStack(alignment: .leading, spacing: FaceInk.stroke) {
            if plan.compact {
                lead
            } else {
                FaceRowLine(spacing: NativeAgentSpacing.md, fillsLast: plan.clampsValueLabel || fieldBeside,
                            top: !plan.look && plan.stacksDetail && (plan.whole || !plan.slotsActions)) {
                    lead
                        .frame(width: plan.clampsValueLabel ? max(0, plan.width * 0.45) : nil, alignment: .leading)
                        .frame(maxWidth: plan.clampsValueLabel ? nil : .infinity, alignment: .leading)
                    FaceRowTrailing(plan: plan, act: act)
                        .frame(maxWidth: plan.clampsValueLabel || fieldBeside ? .infinity : nil, alignment: .trailing)
                }
            }
            if plan.look, let detail = plan.row.detail, !detail.isEmpty {
                FaceDetailLines(detail: detail, whole: plan.whole, folds: plan.moves, session: act.session, item: act.item)
                    .padding(.leading, plan.titleLeading)
                    .contentShape(Rectangle()).onTapGesture { act.tapped() }
            }
        }
        if plan.fieldApart, let control = plan.row.control {
            FaceRowControl(plan: plan, act: act, control: control)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { act.measured($0) }
                .padding(.leading, plan.titleLeading)
        }
        if plan.compact, !plan.look || trailsBeside {
            FaceRowTrailing(plan: plan, act: act).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, plan.look ? plan.titleLeading : 0)
        } else if plan.look, plan.compact, !plan.slotsActions, plan.pending {
            FaceRowPending(act: act, cancelling: plan.cancelling).padding(.leading, plan.titleLeading)
        }
    }

    @ViewBuilder private var lead: some View {
        if plan.look { FaceRowKitTitle(plan: plan, act: act) } else { FaceRowHeading(plan: plan, act: act) }
    }

    private var fieldBeside: Bool { !plan.look && plan.row.control?.text != nil }

    private var trailsBeside: Bool {
        let row = plan.row
        return row.meter != nil || row.value?.isEmpty == false || row.at != nil || row.open != nil || (row.control != nil && row.control?.text == nil)
    }
}

struct FaceRowHeading: View {
    let plan: FaceRowPlan
    let act: FaceRowAct

    var body: some View {
        FaceRowLine(spacing: 8, fillsLast: true, top: true) {
            FaceRowMarks(plan: plan, act: act)
            Group {
                if plan.stacksDetail {
                    VStack(alignment: .leading, spacing: 2) { FaceRowTitle(plan); FaceRowDetail(plan) }
                } else {
                    FaceRowBeside(plan).faceHelp(plan.row.detail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
        .onTapGesture { act.tapped() }
    }
}
