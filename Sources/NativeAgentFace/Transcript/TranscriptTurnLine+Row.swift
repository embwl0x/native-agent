import AppKit
import NativeAgentShared
import SwiftUI

// Blueprint: | `TranscriptTurnLine+Row.swift` | The turn line's one row at the transcript's type: the agent's living mark, words that slide in place and say "No movement" once the turn stalls, when the elapsed time leaves, the trail of finished steps, the running step's glimpse, and the opener; words keep their room as the row narrows |

struct TranscriptTurnLineRow: View {
    let reading: TranscriptTurnLineReading
    let session: String
    let scale: CGFloat
    @Binding var opened: Int?
    @Environment(\.chatStage) private var chatStage
    private var active: Bool { chatStage.shown }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let line = TranscriptTurnType.line(TranscriptLook.Mac.bodySize, scale: scale)
        Group {
            if active, let clock = reading.clock, !reading.still(at: Date()) {
                TimelineView(TranscriptTurnClock(from: clock.startedAt, until: reading.activity.stallsAt)) { context in
                    row(at: context.date, line: line)
                }
            } else {
                row(at: Date(), line: line)
            }
        }
        .frame(height: line)
    }

    private func row(at instant: Date, line: CGFloat) -> some View {
        let quiet = TranscriptTurnType.font(TranscriptLook.Mac.labelSize, scale: scale)
        let floor = TranscriptLook.Mac.bodySize * scale * 5
        return ViewThatFits(in: .horizontal) {
            layout(at: instant, line: line, floor: floor) {
                meta(at: instant)
                TranscriptTurnTrail(reading: reading, condensed: false)
                TranscriptTurnGlimpse(session: session, height: max(12, line - 4))
            }
            layout(at: instant, line: line, floor: floor) {
                meta(at: instant)
                TranscriptTurnTrail(reading: reading, condensed: true)
                TranscriptTurnGlimpse(session: session, height: max(12, line - 4))
            }
            layout(at: instant, line: line, floor: floor) {
                meta(at: instant)
                TranscriptTurnTrail(reading: reading, condensed: true)
            }
            layout(at: instant, line: line, floor: floor) {
                meta(at: instant)
            }
            layout(at: instant, line: line, floor: floor) {
                EmptyView()
            }
        }
        .font(quiet)
    }

    private func layout<Extras: View>(at instant: Date, line: CGFloat, floor: CGFloat, @ViewBuilder extras: () -> Extras) -> some View {
        HStack(spacing: NativeAgentSpacing.sm) {
            AgentMarkAlive(session: session, animates: active)
                .frame(width: TranscriptTurnType.mark, height: TranscriptTurnType.mark)
            words(at: instant)
                .frame(minWidth: floor, idealWidth: floor, maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)
            extras()
            opener(line: line)
        }
    }

    @ViewBuilder
    private func opener(line: CGFloat) -> some View {
        if reading.stepCount > 0 {
            Button {
                opened = opened == nil ? reading.stepCount : nil
            } label: {
                Image(systemName: "chevron.right")
                    .rotationEffect(.degrees(opened == nil ? 0 : 90))
                    .flipsForRightToLeftLayoutDirection(true)
                    .animation(Animation.respecting(NativeAgentMotion.quickCurve, reduceMotion: reduceMotion), value: opened == nil)
                    .frame(width: Self.openerWidth, height: line)
            }
            .buttonStyle(.shellGlyph)
            .padding(.horizontal, min(0, (Self.openerWidth - NativeAgentShellLayout.controlHeight) / 2))
            .padding(.vertical, Self.controlTrim(line))
            .fixedSize()
            .help(opened == nil ? "Show the steps I have taken so far" : "Hide the steps")
            .accessibilityLabel(opened == nil ? "Show the steps so far" : "Hide the steps")
        }
    }

    private static let openerWidth: CGFloat = 20

    private static func controlTrim(_ line: CGFloat) -> CGFloat {
        min(0, (line - NativeAgentShellLayout.controlHeight) / 2)
    }

    private var swap: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                              removal: .move(edge: .top).combined(with: .opacity))
    }

    private func words(at instant: Date) -> some View {
        let doing = reading.doing(at: instant)
        let said = reading.words(at: instant)
        let after = reading.aside ?? ""
        return ZStack(alignment: .leading) {
            Text("\(Text(doing).foregroundStyle(ShellInk.text))\(Text(after.isEmpty ? "" : " · " + after).foregroundStyle(ShellInk.quiet))")
                .font(TranscriptTurnType.font(TranscriptLook.Mac.bodySize, scale: scale))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .id(doing)
                .transition(swap)
        }
        .clipped()
        .animation(NativeAgentMotion.crossfade, value: doing)
        .help(said)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(said)
        .modifier(TranscriptStepOpens(link: reading.opens))
    }

    @ViewBuilder
    private func meta(at instant: Date) -> some View {
        if !reading.still(at: instant), let elapsed = reading.elapsed(at: instant) {
            Text(MacChatTurnCardFormat.duration(elapsed))
                .foregroundStyle(ShellInk.quiet)
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
                .accessibilityLabel(MacChatTurnCardFormat.elapsedPhrase(elapsed))
                .accessibilityAddTraits(.updatesFrequently)
        }
    }
}

private struct TranscriptTurnTrail: View {
    let reading: TranscriptTurnLineReading
    let condensed: Bool

    var body: some View {
        if !reading.trail.isEmpty {
            Group {
                if condensed {
                    Text(summary)
                        .foregroundStyle(ShellInk.quiet)
                        .monospacedDigit()
                } else {
                    HStack(spacing: NativeAgentSpacing.xs) {
                        if reading.trailHidden > 0 {
                            Text("+\(reading.trailHidden)")
                                .foregroundStyle(ShellInk.quiet)
                                .monospacedDigit()
                        }
                        ForEach(reading.trail) { mark in
                            shape(mark.outcome)
                                .frame(width: 6, height: 6)
                        }
                    }
                }
            }
            .lineLimit(1)
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(reading.trailSpoken)
        }
    }

    private var summary: String {
        let total = reading.trail.count + reading.trailHidden
        return "\(total) " + (total == 1 ? "step" : "steps")
    }

    @ViewBuilder
    private func shape(_ kind: TurnFace.Step.Outcome?) -> some View {
        switch kind {
        case .ok?: Circle().fill(ShellInk.quiet)
        case .refused?: Circle().strokeBorder(ShellInk.quiet, lineWidth: 1.2)
        case .failed?: TranscriptTurnCross().stroke(ShellInk.quiet, style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
        case nil: Capsule().fill(ShellInk.faint).frame(height: 1.5)
        }
    }
}

private struct TranscriptTurnCross: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + 1, y: rect.minY + 1))
        path.addLine(to: CGPoint(x: rect.maxX - 1, y: rect.maxY - 1))
        path.move(to: CGPoint(x: rect.maxX - 1, y: rect.minY + 1))
        path.addLine(to: CGPoint(x: rect.minX + 1, y: rect.maxY - 1))
        return path
    }
}

private struct TranscriptTurnGlimpse: View {
    let session: String
    let height: CGFloat
    @Environment(AppModel.self) private var appModel
    @State private var hovering = false

    var body: some View {
        let preview = appModel.turnPart("transcript.turnLine.glimpse", for: session) { turn -> TurnFace.Preview? in
            guard let turn, let preview = turn.preview, preview.isShowable, preview.imageError == nil,
                  TranscriptTurnLineReading.belongsToStep(preview, turn) else { return nil }
            return preview
        }
        if let preview, let data = preview.imageData {
            let shape = RoundedRectangle(cornerRadius: NativeAgentRadius.control, style: .continuous)
            TurnPreviewImage(data: data, caption: preview.caption)
                .aspectRatio(16.0 / 10.0, contentMode: .fill)
                .frame(width: (height * 1.6).rounded(), height: height)
                .clipShape(shape)
                .overlay(shape.strokeBorder(NativeAgentShell.hairline, lineWidth: 0.5).allowsHitTesting(false))
                .onHover { hovering = $0 }
                .onDisappear { hovering = false }
                .popover(isPresented: $hovering, arrowEdge: .top) {
                    TurnPreviewImage(data: data, caption: preview.caption)
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: 480, maxHeight: 300)
                        .clipShape(RoundedRectangle(cornerRadius: NativeAgentRadius.inline, style: .continuous))
                        .padding(NativeAgentSpacing.sm)
                }
                .help(preview.caption)
                .accessibilityLabel("What I am looking at: \(preview.caption)")
                .accessibilityIdentifier("chat.turn.preview")
        }
    }
}
