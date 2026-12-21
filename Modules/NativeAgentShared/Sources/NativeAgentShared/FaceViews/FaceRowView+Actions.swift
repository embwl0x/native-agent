import CoreGraphics
import SwiftUI
// Blueprint: | `FaceRowView+Actions.swift` | A `FaceRowView`'s actions: the strip (`FaceRowStrip`: every action in main's order and emphasis on a wrapping line for a row held in place, the answers and More for a whole row, else as many answers as fit and the rest in More, the lead in the door's answer ink only where it answers what the row asks), the More menu (`FaceRowMore`), the slot in the status (`FaceRowSlot`: the strip while shown or an act waits, else its More menu held invisibly for its width) and the wait with its Cancel (`FaceRowPending`) |

struct FaceRowStrip: View {
    let plan: FaceRowPlan
    let act: FaceRowAct
    @Environment(\.faceStyle) private var style
    @Environment(\.faceAsksMarkWaiting) private var asksMarkWaiting

    var body: some View {
        if plan.holdsActions {
            FaceFlow(spacing: 8) {
                ForEach(plan.answers + act.actions.filter { action in !plan.answers.contains { $0.id == action.id } }) { action in
                    button(action)
                }
            }
            .controlSize(.small)
        } else if plan.whole {
            FaceFlow(spacing: 8) {
                ForEach(plan.answers) { action in
                    button(action)
                }
                let rest = act.actions.filter { action in !plan.answers.contains { $0.id == action.id } }
                if !rest.isEmpty { FaceRowMore(act: act, rest: rest, quiet: plan.moves) }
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

    private func button(_ action: PartFace.Action) -> some View {
        let leads = action.id == act.primary?.id && action.aside != true && !(plan.moves && action.role == .destructive)
        let answers = leads && plan.row.tone == .attention && (!asksMarkWaiting || action.id == PartFace.Ask.action)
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
        Menu { ForEach(rest) { action in act.button(action) } } label: { Text(Image(systemName: "ellipsis")) }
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
    let showing: Bool
    let alignment: Alignment

    var body: some View {
        let strip = showing && !plan.pending
        ZStack(alignment: alignment) {
            Group {
                if showing || plan.pending { FaceRowStrip(plan: plan, act: act) }
                else { FaceRowMore(act: act, rest: act.actions, quiet: plan.moves).controlSize(.small) }
            }
            .opacity(strip ? 1 : 0).allowsHitTesting(strip).accessibilityHidden(!strip)
            if plan.pending { FaceRowPending(act: act, cancelling: plan.cancelling) }
        }
    }
}

struct FaceRowPending: View {
    let act: FaceRowAct
    let cancelling: Bool
    @Environment(\.faceStyle) private var style

    var body: some View {
        HStack(spacing: NativeAgentSpacing.sm) {
            ProgressView().controlSize(.mini)
            act.cancelButton(cancelling: cancelling)
        }
        .font(style.detail)
    }
}
