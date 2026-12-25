import NativeAgentShared
import SwiftUI
// Blueprint: | `AwayLine.swift` | An unsaved window or draft with Save again, and the line while no body is there (`WindowAway.line`), with the button once it is not opened again by itself: a pill where the notices are (`AwayLine`), and in the HUD a line of the card (`HUDAwayLine`) |

private struct AwayWords: View {
    let line: WindowAway.Line?
    let issue: String?

    var body: some View {
        VStack(spacing: NativeAgentSpacing.xs) {
            if let issue {
                HStack(alignment: .firstTextBaseline, spacing: NativeAgentSpacing.sm) {
                    Text(issue).foregroundStyle(ShellInk.trouble).fixedSize(horizontal: false, vertical: true)
                    Button("Save again") { FaceSession.shared.model.picture.saveAgain() }.buttonStyle(.shellPlain)
                }
            }
            if let line { connection(line) }
        }
        .font(ShellType.label)
    }

    private func connection(_ line: WindowAway.Line) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: NativeAgentSpacing.sm) {
            Text(line.words)
                .foregroundStyle(ShellInk.text)
                .fixedSize(horizontal: false, vertical: true)
            if case .stopped = line {
                Button("Start again") { WindowAway.shared.startAgain() }.buttonStyle(.shellPlain)
            }
        }
    }
}

struct AwayLine: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let line = WindowAway.shared.line
        let issue = FaceSession.shared.model.picture.saveIssue
        VStack(spacing: 0) {
            if line != nil || issue != nil {
                AwayWords(line: line, issue: issue)
                    .padding(.horizontal, NativeAgentSpacing.md)
                    .padding(.vertical, NativeAgentSpacing.sm)
                    .houseSurface(in: Capsule(style: .continuous))
                    .frame(maxWidth: 520)
                    .padding(.bottom, NativeAgentSpacing.sm)
                    .transition(NativeAgentMotion.pop(reduceMotion: reduceMotion, anchor: .top))
            }
        }
        .animation(Animation.respecting(NativeAgentMotion.springCurve, reduceMotion: reduceMotion), value: line)
    }
}

struct HUDAwayLine: View {
    var body: some View {
        let line = WindowAway.shared.line
        let issue = FaceSession.shared.model.picture.saveIssue
        HUDPlacesFold(open: line != nil || issue != nil) {
            if line != nil || issue != nil {
                AwayWords(line: line, issue: issue)
                    .frame(minHeight: NativeAgentShellLayout.controlHeight)
                    .padding(.horizontal, NativeAgentSpacing.md)
                    .padding(.bottom, NativeAgentSpacing.sm)
            }
        }
    }
}
