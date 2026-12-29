import CoreGraphics
import SwiftUI
// Blueprint: | `FaceRowView+Actions.swift` | A `FaceRowView`'s actions: the strip (`FaceRowStrip`: every action in main's order and emphasis on a wrapping line for a row held in place, the answers and More for a whole row, else as many answers as fit and the rest in More, the lead in the door's answer ink only where it answers what the row asks and can be pressed here, an unavailable one with its reason beside or beneath it), the More menu (`FaceRowMore`), the slot in the status (`FaceRowSlot`: the strip and, while an act waits, the wait beside it) and the wait with its Cancel, whose place the check takes when the act is done (`FaceRowPending`) |

struct FaceRowStrip: View {
    let plan: FaceRowPlan
    let act: FaceRowAct
    @Environment(\.faceStyle) private var style
    @Environment(\.faceAsksMarkWaiting) private var asksMarkWaiting

    var body: some View {
        if plan.holdsActions || plan.whole {
            let rest = act.actions.filter { action in !plan.answers.contains { $0.id == action.id } }
            FaceFlow(spacing: 8) {
                ForEach(plan.holdsActions ? plan.answers + rest : plan.answers) { action in button(action) }
                if !plan.holdsActions, !rest.isEmpty { FaceRowMore(act: act, rest: rest, quiet: plan.moves) }
            }
            .controlSize(.small)
        } else {
            let first = plan.compact && plan.answers.count > 3 ? Array(plan.answers.prefix(2)) : plan.answers
            ViewThatFits(in: .horizontal) {
                buttons(first).fixedSize()
                if first.count > 2 { buttons(Array(plan.answers.prefix(2))).fixedSize() }
                if plan.answers.count > 1 { buttons(Array(plan.answers.prefix(1))).fixedSize() }
                FaceRowMore(act: act, rest: act.actions, quiet: plan.moves)
            }
            .controlSize(.small)
        }
    }

    private func buttons(_ shown: [PartFace.Action]) -> some View {
        HStack(spacing: 8) {
            ForEach(shown) { action in
                button(action)
            }
            let rest = act.actions.filter { action in !shown.contains { $0.id == action.id } }
            if !rest.isEmpty { FaceRowMore(act: act, rest: rest, quiet: plan.moves) }
        }
        .lineLimit(1)
    }

    @ViewBuilder private func button(_ action: PartFace.Action) -> some View {
        if let reason = action.unavailable {
            FaceBesideOrBeneath(spacing: NativeAgentSpacing.sm, lineSpacing: NativeAgentSpacing.xs) {
                lever(action)
                Text(reason).font(style.detail).foregroundStyle(.secondary)
            }
        } else { lever(action) }
    }

    private func lever(_ action: PartFace.Action) -> some View {
        let leads = action.id == act.primary?.id && action.aside != true && !(plan.moves && action.role == .destructive)
        let answers = leads && action.unavailable == nil && plan.row.tone == .attention && (!asksMarkWaiting || action.id == PartFace.Ask.action)
        return act.button(action).buttonStyle(FaceActionButtonStyle(fill: answers ? style.answer ?? .accentColor : nil, quiet: plan.moves && !leads))
            .ownControl(OwnControlName.lever(action.id))
            .focused(act.focus, equals: .action(act.item, action.id))
    }
}

struct FaceRowMore: View {
    let act: FaceRowAct
    let rest: [PartFace.Action]
    let quiet: Bool

    var body: some View {
        Menu { ForEach(rest) { action in act.entry(action) } } label: { Text(Image(systemName: "ellipsis")) }
            .menuStyle(.button).buttonStyle(FaceActionButtonStyle(fill: nil, quiet: quiet)).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(Text("More actions"))
            .focused(act.focus, equals: .actionMenu(act.item))
            #if os(macOS)
            .help(rest.map(\.label).joined(separator: ", "))
            #endif
    }
}

struct FaceRowSlot: View {
    let plan: FaceRowPlan
    let act: FaceRowAct

    var body: some View {
        FaceRowLine(spacing: NativeAgentSpacing.sm) {
            FaceRowStrip(plan: plan, act: act)
            if plan.works { FaceRowPending(act: act, plan: plan) }
        }
    }
}

struct FaceRowPending: View {
    let act: FaceRowAct
    let plan: FaceRowPlan
    @Environment(\.faceStyle) private var style

    var body: some View {
        HStack(spacing: NativeAgentSpacing.sm) {
            if plan.landed { FaceKept() } else {
                ProgressView().controlSize(.mini)
                act.cancelButton(cancelling: plan.cancelling)
            }
        }
        .font(style.detail)
    }
}
