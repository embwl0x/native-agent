import Foundation
import SwiftUI
// Blueprint: | `FaceStatView.swift` | A stat block: its label as a caption above one leading figure on the door's figure type (steady digits for a number, proportional for words) and its unit beside it, the signed change beneath, a quiet trace under it of the stat's own trace once it holds three numbers (the numbers the agent gave or bound, or the past its bound value's read remembers; drawn only while the value is a number), a plain "No value" while nothing is there, the value rolling to a new number on the door's glide (still under Reduce Motion), dimmed when its source is stale unless contrast is raised, and one spoken line |

struct FaceStatView: View {
    private static let traceHeight: CGFloat = 20

    let stat: PartFace.Stat
    @Environment(\.faceStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
            if let label = stat.label {
                Text(label).font(style.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            if let figure = stat.figure {
                HStack(alignment: .firstTextBaseline, spacing: NativeAgentSpacing.xs) {
                    Text(figure).font(wordy ? style.figure : style.figure.monospacedDigit())
                        .foregroundStyle(dimmed ? .secondary : .primary)
                        .lineLimit(wordy ? 3 : 1).minimumScaleFactor(wordy ? 0.6 : 0.5)
                        .fixedSize(horizontal: false, vertical: true)
                        .contentTransition(.numericText(value: stat.value?.doubleValue ?? 0))
                    if let unit = stat.shownUnit {
                        Text(unit).font(style.detail).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                if let change = stat.change {
                    Text(change).font(style.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                        .contentTransition(.numericText(value: stat.delta ?? 0))
                }
                if !wordy, let trace = stat.trace, trace.count >= 3 {
                    Trace(samples: trace)
                        .stroke(.tertiary, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                        .frame(maxWidth: .infinity).frame(height: Self.traceHeight)
                        .padding(.top, NativeAgentSpacing.xs)
                        .opacity(dimmed ? 0.5 : 1)
                        .accessibilityHidden(true)
                }
            } else {
                Text("No value").font(style.detail).foregroundStyle(.secondary)
            }
            FaceStaleNote(stale: stat.stale)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(style.insets)
        .animation(Animation.respecting(.smooth(duration: style.glide), reduceMotion: reduceMotion), value: stat)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(spoken))
    }

    private var wordy: Bool { stat.value?.doubleValue == nil }

    private var traced: String? {
        guard !wordy, let trace = stat.trace, trace.count >= 3, let low = trace.min(), let high = trace.max() else { return nil }
        return "recently " + PartFace.figure(low, digits: stat.digits) + " to " + PartFace.figure(high, digits: stat.digits)
    }

    private var dimmed: Bool { stat.stale?["value"] != nil && contrast != .increased }

    private var spoken: String {
        [stat.label, stat.figure.map { $0 + (stat.shownUnit.map { " " + $0 } ?? "") } ?? "No value", stat.change, traced,
         FaceStaleNote.words(stat.stale)]
            .compactMap { $0 }.joined(separator: ", ")
    }

    private struct Trace: Shape {
        let samples: [Double]

        func path(in rect: CGRect) -> Path {
            let least = samples.min() ?? 0, most = samples.max() ?? 0
            let span = max(most - least, abs(most + least) / 2 * 0.02), low = (most + least - span) / 2
            let step = rect.width / CGFloat(max(1, samples.count - 1))
            var path = Path()
            for (index, sample) in samples.enumerated() {
                let rise = span > 0 ? CGFloat((sample - low) / span) : 0.5
                let point = CGPoint(x: rect.minX + step * CGFloat(index), y: rect.maxY - rect.height * rise)
                if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            return path
        }
    }
}
