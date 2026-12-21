import SwiftUI
// Blueprint: | `FaceRowView+Kit.swift` | `FaceRowView`'s house-look parts, for a row `FaceFence.keepsMain` does not keep on a page that draws it (`look`): the title with its marks that a tap focuses and opens (`FaceRowKitTitle`), and a tool strip's pill (`FaceRowKitPill`) as the lead chip or a quiet word with its wait and Cancel beside it |

struct FaceRowKitTitle: View {
    let plan: FaceRowPlan
    let act: FaceRowAct

    var body: some View {
        FaceRowLine(spacing: NativeAgentSpacing.sm, fillsLast: true, top: true) {
            FaceRowMarks(plan: plan, act: act)
            FaceRowTitle(plan).frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
        .onTapGesture { act.tapped() }
    }
}

struct FaceRowKitPill: View {
    let plan: FaceRowPlan
    let act: FaceRowAct
    let leads: Bool
    @Environment(\.faceStyle) private var style

    var body: some View {
        HStack(spacing: NativeAgentSpacing.sm) {
            Button { _ = act.activate() } label: {
                Text(plan.row.title).lineLimit(1)
                    .opacity(plan.pending ? 0 : 1)
                    .overlay { if plan.pending { ProgressView().controlSize(.mini) } }
            }
            .buttonStyle(FaceActionButtonStyle(fill: nil, quiet: !leads))
            .disabled(act.pillDisabled)
            .accessibilityHint(Text(plan.row.detail ?? ""))
            .faceHelp(plan.row.detail)
            if plan.pending { act.cancelButton(cancelling: plan.cancelling).font(style.detail) }
        }
    }
}
