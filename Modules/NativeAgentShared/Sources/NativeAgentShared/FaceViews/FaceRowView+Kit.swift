import SwiftUI
// Blueprint: | `FaceRowView+Kit.swift` | `FaceRowView`'s house-look parts, for a row `FaceFence.keepsMain` does not keep on a page that draws it (`look`): the title with its marks (`FaceRowKitTitle`), and a tool strip's pill (`FaceRowKitPill`) as the lead chip or a quiet word with its wait and Cancel beside it |

struct FaceRowKitTitle: View {
    let plan: FaceRowPlan
    let act: FaceRowAct

    var body: some View {
        FaceRowLine(spacing: NativeAgentSpacing.sm, fillsLast: true, top: true) {
            FaceRowMarks(plan: plan, act: act)
            FaceRowTitle(plan).frame(maxWidth: .infinity, alignment: .leading)
        }
        .modifier(FaceRowPress(act: act, whole: false))
    }
}

struct FaceRowKitPill: View {
    let plan: FaceRowPlan
    let act: FaceRowAct
    let leads: Bool

    var body: some View {
        HStack(spacing: NativeAgentSpacing.sm) {
            Button { act.press() } label: {
                Text(plan.row.title).lineLimit(1)
            }
            .buttonStyle(FaceActionButtonStyle(fill: nil, quiet: !leads))
            .focused(act.focus, equals: act.buttonFocus)
            .disabled(act.pillDisabled)
            .accessibilityHint(Text(plan.row.detail ?? ""))
            .faceHelp(plan.row.detail)
            if plan.works { FaceRowPending(act: act, plan: plan) }
        }
    }
}
