import AppKit
import NativeAgentShared
import SwiftUI

// Blueprint: | `TranscriptTurnLine+Row.swift` | The turn line's one row at the transcript's type: the agent's living mark, words that slide in place, elapsed time that stops once the turn stalls, the trail of finished steps, the running step's glimpse, the opener and Stop; words and Stop keep their room as the row narrows |

struct TranscriptTurnLineRow: View {
    let reading: TranscriptTurnLineReading
    let session: String
    let scale: CGFloat
    @Binding var opened: Int?
    @Environment(AppModel.self) private var appModel
    @Environment(\.chatPageIsVisible) private var active
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let line = TranscriptTurnType.line(TranscriptLook.Mac.bodySize, scale: scale)
        Group {
            if active, let clock = reading.clock, !reading.stalled(at: Date()) {
                TimelineView(TranscriptTurnClock(from: clock.startedAt, until: reading.stallsAt)) { context in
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
        let stalled = reading.stalled(at: instant)
        let floor = TranscriptLook.Mac.bodySize * scale * 5
        return ViewThatFits(in: .horizontal) {
            layout(line: line, floor: floor) {
                meta(at: instant, stalled: stalled)
                TranscriptTurnTrail(marks: reading.trail, hidden: reading.trailHidden, condensed: false)
                TranscriptTurnGlimpse(session: session, height: max(12, line - 4))
            }
            layout(line: line, floor: floor) {
                meta(at: instant, stalled: stalled)
                TranscriptTurnTrail(marks: reading.trail, hidden: reading.trailHidden, condensed: true)
                TranscriptTurnGlimpse(session: session, height: max(12, line - 4))
            }
            layout(line: line, floor: floor) {
                meta(at: instant, stalled: stalled)
                TranscriptTurnTrail(marks: reading.trail, hidden: reading.trailHidden, condensed: true)
            }
            layout(line: line, floor: floor) {
                meta(at: instant, stalled: stalled)
            }
            layout(line: line, floor: floor) {
                EmptyView()
            }
        }
        .font(quiet)
    }

    private func layout<Extras: View>(line: CGFloat, floor: CGFloat, @ViewBuilder extras: () -> Extras) -> some View {
        HStack(spacing: NativeAgentSpacing.sm) {
            AgentMarkAlive(session: session, animates: active)
                .frame(width: TranscriptTurnType.mark, height: TranscriptTurnType.mark)
            words
                .frame(minWidth: floor, idealWidth: floor, maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)
            extras()
            opener(line: line)
            stop(line: line)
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
                    .frame(width: 20, height: line)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(NativeAgentShell.secondary)
            .fixedSize()
            .animation(Animation.respecting(NativeAgentMotion.quickCurve, reduceMotion: reduceMotion), value: opened == nil)
            .help(opened == nil ? "Show the steps I have taken so far" : "Hide the steps")
            .accessibilityLabel(opened == nil ? "Show the steps so far" : "Hide the steps")
        }
    }

    private func stop(line: CGFloat) -> some View {
        let turn = reading.turnID
        return Button { appModel.stopTurn(turn, in: session) } label: {
            Text("Stop")
                .fontWeight(.semibold)
                .frame(minHeight: line)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(reading.stopping ? NativeAgentShell.tertiary : NativeAgentShell.secondary)
        .disabled(reading.stopping)
        .fixedSize()
        .help(reading.stopping ? "Stop already asked" : "Stop what I am doing")
        .accessibilityLabel("Stop this turn")
        .accessibilityIdentifier("chat.turn.stop")
        .ownControl(active ? .stop : nil)
    }

    private var swap: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                              removal: .move(edge: .top).combined(with: .opacity))
    }

    private var words: some View {
        let after = [reading.count, reading.aside].compactMap { $0 }.joined(separator: " · ")
        return ZStack(alignment: .leading) {
            Text("\(Text(reading.doing).foregroundStyle(NativeAgentShell.text))\(Text(after.isEmpty ? "" : " · " + after).foregroundStyle(NativeAgentShell.secondary))")
                .font(TranscriptTurnType.font(TranscriptLook.Mac.bodySize, scale: scale))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .id(reading.doing)
                .transition(swap)
        }
        .clipped()
        .animation(NativeAgentMotion.crossfade, value: reading.doing)
        .help(reading.words)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(reading.words)
    }

    @ViewBuilder
    private func meta(at instant: Date, stalled: Bool) -> some View {
        if stalled, let since = reading.stillSince, let clock = reading.clock {
            let full = "No movement since " + since.formatted(date: .omitted, time: .standard)
                + "; the turn began at " + clock.startedAt.formatted(date: .omitted, time: .standard)
            Text("no movement")
                .foregroundStyle(NativeAgentShell.secondary)
                .lineLimit(1)
                .fixedSize()
                .help(full)
                .accessibilityLabel(full)
        } else if let elapsed = reading.elapsed(at: instant) {
            Text(MacChatTurnCardFormat.duration(elapsed))
                .foregroundStyle(NativeAgentShell.secondary)
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
                .accessibilityLabel(MacChatTurnCardFormat.elapsedPhrase(elapsed, isTerminal: false))
                .accessibilityAddTraits(.updatesFrequently)
        }
    }
}

private struct TranscriptTurnTrail: View {
    let marks: [TranscriptTurnLineReading.Mark]
    let hidden: Int
    let condensed: Bool

    var body: some View {
        if !marks.isEmpty {
            Group {
                if condensed {
                    Text(summary)
                        .foregroundStyle(NativeAgentShell.secondary)
                        .monospacedDigit()
                } else {
                    HStack(spacing: NativeAgentSpacing.xs) {
                        if hidden > 0 {
                            Text("+\(hidden)")
                                .foregroundStyle(NativeAgentShell.secondary)
                                .monospacedDigit()
                        }
                        ForEach(marks) { mark in
                            shape(mark.kind)
                                .frame(width: 6, height: 6)
                        }
                    }
                }
            }
            .lineLimit(1)
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken)
        }
    }

    private var summary: String {
        let total = marks.count + hidden
        let filled = marks.filter { $0.kind == .ok }.count + hidden
        let planned = marks.contains { $0.kind == .pending || $0.kind == .doing || $0.kind == .dropped }
        return planned ? "\(filled)/\(total)" : "\(total) " + (total == 1 ? "step" : "steps")
    }

    @ViewBuilder
    private func shape(_ kind: TranscriptTurnLineReading.Mark.Kind) -> some View {
        switch kind {
        case .ok: Circle().fill(NativeAgentShell.secondary)
        case .doing: Circle().fill(NativeAgentShell.text)
        case .pending: Circle().strokeBorder(NativeAgentShell.tertiary, lineWidth: 1)
        case .refused: Circle().strokeBorder(NativeAgentShell.secondary, lineWidth: 1.2)
        case .failed: TranscriptTurnCross().stroke(NativeAgentShell.secondary, style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
        case .unconfirmed, .dropped: Capsule().fill(NativeAgentShell.tertiary).frame(height: 1.5)
        }
    }

    private var spoken: String {
        let count = { (kind: TranscriptTurnLineReading.Mark.Kind) in marks.filter { $0.kind == kind }.count }
        let parts = [("done", count(.ok) + hidden), ("refused", count(.refused)), ("failed", count(.failed)),
                     ("unconfirmed", count(.unconfirmed)), ("doing", count(.doing)), ("to do", count(.pending)),
                     ("dropped", count(.dropped))]
        return parts.filter { $0.1 > 0 }.map { "\($0.1) \($0.0)" }.joined(separator: ", ")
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
                        .clipShape(RoundedRectangle(cornerRadius: NativeAgentRadius.card, style: .continuous))
                        .padding(NativeAgentSpacing.sm)
                }
                .help(preview.caption)
                .accessibilityLabel("What I am looking at: \(preview.caption)")
                .accessibilityIdentifier("chat.turn.preview")
        }
    }
}
