import NativeAgentShared
import SwiftUI

// Blueprint: | `TranscriptTurnLine+Steps.swift` | Under the turn line: the steps taken this turn opened in place with the turn's own Withdraw unstarted steps lever, and that request kept readable with its Check after the turn ends until it settles or is dismissed |

struct TranscriptTurnSteps: View {
    private struct Row: Equatable, Identifiable {
        let id: String
        let text: String
        let outcome: String
        let running: Bool
        let link: String?
    }

    let session: String
    let turnID: String
    let scale: CGFloat
    let rowsAtOpen: Int
    let steps: FacePageSession
    @Binding var levers: TranscriptTurnLine.Levers?
    @Environment(AppModel.self) private var appModel

    var body: some View {
        let rows = appModel.turnPart("transcript.turnLine.steps", for: session) { turn -> [Row] in
            guard let turn else { return [] }
            return PartFace.turnSteps(Array(turn.steps.reversed())).allRows.map { row in
                Row(id: row.id, text: row.title, outcome: row.value ?? "", running: row.tone == .live, link: row.open)
            }
        }
        let page = PageFaceKey.turnSteps(session)
        let snapshot = appModel.face.slot(.page(page)).value(as: PartFaceSnapshot.self)
        let live = snapshot.flatMap { $0.part == turnID && $0.levers?.isEmpty == false ? TranscriptTurnLine.Levers(turn: turnID, sections: $0.levers ?? []) : nil }
        let line = TranscriptTurnType.line(TranscriptLook.Mac.labelSize, scale: scale) + NativeAgentSpacing.xs
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { row in
                    let name = Text(row.text).foregroundStyle(row.running ? ShellInk.text : ShellInk.quiet)
                    let result = Text(row.outcome).foregroundStyle(ShellInk.quiet)
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: NativeAgentSpacing.sm) {
                            name
                            Spacer(minLength: 0)
                            result
                        }
                        VStack(alignment: .leading, spacing: 0) {
                            name
                            result
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, minHeight: line, alignment: .leading)
                    .modifier(TranscriptStepOpens(link: row.link))
                    .help(row.outcome.isEmpty ? row.text : row.text + " · " + row.outcome)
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
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Steps so far")
        .accessibilityIdentifier("chat.turn.steps")
    }
}

struct TranscriptStepOpens: ViewModifier {
    @State private var activityTarget: WorkDetailTarget?
    let link: String?
    @Environment(AppModel.self) private var appModel
    @State private var hovering = false

    func body(content: Content) -> some View {
        if let link {
            Button { MacFaceLinks.open(link, appModel, card: $activityTarget) } label: {
                content.underline(hovering).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .onHover { hovering = $0 }
            .accessibilityHint("Opens it")
            .workDetail($activityTarget)
        } else {
            content.accessibilityElement(children: .combine)
        }
    }
}

struct TranscriptTurnHeld: View {
    let held: TranscriptTurnLine.Held
    let session: String
    let scale: CGFloat
    let dismiss: () -> Void
    @Environment(AppModel.self) private var appModel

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
        .accessibilityElement(children: .contain)
        .accessibilityLabel("The ended turn's request, still settling")
        .accessibilityIdentifier("chat.turn.held")
    }
}
