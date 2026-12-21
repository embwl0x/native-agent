import NativeAgentShared
import SwiftUI

// Blueprint: | `TranscriptTurnLine+Plan.swift` | Under the turn line: the agent's plan as a quiet checklist, the steps taken this turn opened in place with the turn's own Withdraw unstarted steps lever, and that request kept readable with its Check after the turn ends until it settles or is dismissed |

struct TranscriptTurnPlan: View {
    let rows: [TranscriptTurnLineReading.PlanRow]
    let scale: CGFloat
    @Environment(\.chatStage) private var chatStage
    private var visible: Bool { chatStage.shown }

    var body: some View {
        let line = TranscriptTurnType.line(TranscriptLook.Mac.labelSize, scale: scale) + NativeAgentSpacing.xs
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { row in
                HStack(spacing: NativeAgentSpacing.sm) {
                    marker(row.state)
                        .frame(width: TranscriptTurnType.mark, height: TranscriptTurnType.mark)
                    Text(row.text)
                        .strikethrough(row.state == .dropped)
                        .foregroundStyle(ink(row.state))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: line)
                .help(row.text)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(word(row.state) + ": " + row.text)
            }
        }
        .font(TranscriptTurnType.font(TranscriptLook.Mac.labelSize, scale: scale))
        .padding(.leading, TranscriptTurnType.mark + NativeAgentSpacing.sm)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("My plan")
    }

    @ViewBuilder
    private func marker(_ state: TranscriptTurnLineReading.PlanRow.State) -> some View {
        switch state {
        case .done:
            Image(systemName: "checkmark")
                .font(ShellType.glyph)
                .imageScale(.small)
                .foregroundStyle(ShellInk.quiet)
        case .doing:
            PulsingDot(color: NativeAgentShell.text, size: 5, animates: visible)
        case .pending:
            Circle().strokeBorder(ShellInk.quiet, lineWidth: 1).frame(width: 5, height: 5)
        case .dropped:
            Capsule().fill(ShellInk.faint).frame(width: 6, height: 1.5)
        }
    }

    private func ink(_ state: TranscriptTurnLineReading.PlanRow.State) -> ShellInk {
        switch state {
        case .doing: .text
        case .done, .dropped, .pending: .quiet
        }
    }

    private func word(_ state: TranscriptTurnLineReading.PlanRow.State) -> String {
        switch state {
        case .done: "Done"
        case .doing: "Doing now"
        case .pending: "To do"
        case .dropped: "Dropped"
        }
    }
}

struct TranscriptTurnSteps: View {
    private struct Row: Equatable, Identifiable {
        let id: String
        let text: String
        let outcome: String
        let running: Bool
    }

    let session: String
    let turnID: String
    let scale: CGFloat
    let rowsAtOpen: Int
    let steps: FacePageSession
    @Binding var levers: TranscriptTurnLine.Levers?
    @Environment(AppModel.self) private var appModel
    @Environment(\.chatStage) private var chatStage
    private var active: Bool { chatStage.shown }

    var body: some View {
        let rows = appModel.turnPart("transcript.turnLine.steps", for: session) { turn -> [Row] in
            guard let turn else { return [] }
            return PartFace.turnSteps(Array(turn.steps.reversed())).allRows.map { row in
                Row(id: row.id, text: row.title, outcome: row.value ?? "", running: row.tone == .live)
            }
        }
        let page = PageFaceKey.turnSteps(session)
        let snapshot = appModel.face.slot(.page(page)).value(as: PartFaceSnapshot.self)
        let live = snapshot.flatMap { $0.part == turnID && !$0.drawnLevers.isEmpty ? TranscriptTurnLine.Levers(turn: turnID, sections: $0.drawnLevers) : nil }
        let line = TranscriptTurnType.line(TranscriptLook.Mac.labelSize, scale: scale) + NativeAgentSpacing.xs
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { row in
                    HStack(alignment: .firstTextBaseline, spacing: NativeAgentSpacing.sm) {
                        Text(row.text)
                            .foregroundStyle(row.running ? ShellInk.text : ShellInk.quiet)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(row.outcome)
                            .foregroundStyle(ShellInk.quiet)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .frame(height: line)
                    .help(row.outcome.isEmpty ? row.text : row.text + " · " + row.outcome)
                    .accessibilityElement(children: .combine)
                }
                if let live {
                    FaceView(face: PartFace(sections: live.sections), door: appModel.pageDoor(page: page, open: { _ in }),
                             session: steps, inline: true)
                        .padding(.top, NativeAgentSpacing.xs)
                }
            }
            .font(TranscriptTurnType.font(TranscriptLook.Mac.labelSize, scale: scale))
        }
        .scrollIndicators(.automatic)
        .defaultScrollAnchor(.bottom)
        .frame(height: line * CGFloat(min(6, max(2, rowsAtOpen + 1))))
        .padding(.leading, TranscriptTurnType.mark + NativeAgentSpacing.sm)
        .padding(.top, NativeAgentSpacing.xs)
        .onChange(of: live, initial: true) { _, next in if let next { levers = next } }
        .onChange(of: active, initial: true) { _, shown in FaceFollows.shared.holdChatSteps(steps, held: shown) }
        .onDisappear { FaceFollows.shared.holdChatSteps(steps, held: false) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Steps so far")
        .accessibilityIdentifier("chat.turn.steps")
    }
}

struct TranscriptTurnHeld: View {
    let held: TranscriptTurnLine.Held
    let session: String
    let scale: CGFloat
    let dismiss: () -> Void
    @Environment(AppModel.self) private var appModel
    @Environment(\.chatStage) private var chatStage
    private var active: Bool { chatStage.shown }

    var body: some View {
        let operations = held.session.operations.values
        let waiting = operations.contains { $0.outcome == nil || $0.checking }
        let sections = held.levers.sections.map { section in
            var section = section
            section.rows = section.rows.map { row in
                var row = row
                row.actions = nil
                return row
            }
            return section
        }
        VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
            HStack {
                Text("The turn ended")
                    .foregroundStyle(ShellInk.quiet)
                    .lineLimit(1)
                Spacer()
                Button("Dismiss", action: dismiss)
                    .buttonStyle(.shellPlain)
                    .disabled(waiting)
                    .help(waiting ? "Waiting on the answer to that request" : "Close this reading")
            }
            FaceView(face: PartFace(sections: sections), door: appModel.pageDoor(page: PageFaceKey.turnSteps(session), open: { _ in }),
                     session: held.session, inline: true)
        }
        .font(TranscriptTurnType.font(TranscriptLook.Mac.labelSize, scale: scale))
        .padding(.leading, TranscriptTurnType.mark + NativeAgentSpacing.sm)
        .padding(.top, NativeAgentSpacing.xs)
        .onChange(of: active, initial: true) { _, shown in FaceFollows.shared.holdChatSteps(held.session, held: shown) }
        .onDisappear { FaceFollows.shared.holdChatSteps(held.session, held: false) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("The ended turn's request, still settling")
        .accessibilityIdentifier("chat.turn.held")
    }
}
