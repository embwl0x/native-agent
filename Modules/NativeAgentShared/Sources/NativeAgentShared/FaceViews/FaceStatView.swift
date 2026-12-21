import Foundation
import SwiftUI
// Blueprint: | `FaceStatView.swift` | A stat block: its label in the family's label (caption, medium, quiet) above one leading figure on the door's figure type (steady digits for a number, proportional for words; in its tone's status ink when it names one) and its unit beside it in the quiet ink, the signed change beneath (in the good ink when it moves the way `better` names, the bad ink the other way, else quiet), a trace under it of the stat's own trace once it holds three finite numbers (the numbers the agent gave or bound, or the past its bound value's read remembers; drawn only while the value is a number): a round-capped line on the family's data stroke in the lead ink (its tone's ink when it names one) over one fill of the area under the line only, a gradient of that ink from under a fifth of it at the line's highest point, easing, to nothing at the baseline (each point's height worked out once per trace, the area drawn as one path), scaled to the trace's own lowest and highest (each point placed after scaling by the trace's largest magnitude so huge numbers never overflow; a flat trace drawn level through the middle), its last point a dot in that ink inside a quiet ring, 36 points tall, and inside a levelled row of columns (`faceFillsRow`) growing to fill the height the row gives the card, so the card holds what it shows with no empty floor; a plain "No value" while nothing is there, the value rolling to a new number on the door's glide (still under Reduce Motion), dimmed when its source is stale unless contrast is raised, and one spoken line |

struct FaceStatView: View {
    private static let traceHeight: CGFloat = 36
    private static let end: CGFloat = 6

    let stat: PartFace.Stat
    @Environment(\.faceStyle) private var style
    @Environment(\.faceSecondaryInk) private var quiet
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.faceFillsRow) private var fills

    var body: some View {
        let ink = FaceInk(style, quiet: quiet, contrast: contrast)
        let toned = ink.status(stat.tone)
        VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
            if let label = stat.label {
                ink.label(label, style).lineLimit(1)
            }
            if let figure = stat.figure {
                HStack(alignment: .firstTextBaseline, spacing: NativeAgentSpacing.xs) {
                    Text(figure).font(wordy ? style.figure : style.figure.monospacedDigit())
                        .foregroundStyle(dimmed ? ink.quiet : AnyShapeStyle(toned ?? .primary))
                        .lineLimit(wordy ? 3 : 1).minimumScaleFactor(wordy ? 0.6 : 0.5)
                        .fixedSize(horizontal: false, vertical: true)
                        .contentTransition(.numericText(value: stat.value?.doubleValue ?? 0))
                    if let unit = stat.shownUnit {
                        Text(unit).font(style.detail).foregroundStyle(ink.quiet).lineLimit(1)
                    }
                }
                if let change = stat.change {
                    Text(change).font(style.caption.weight(stat.judged == nil ? .regular : .medium).monospacedDigit())
                        .foregroundStyle(dimmed ? ink.quiet : ink.status(stat.judged).map { AnyShapeStyle($0) } ?? ink.quiet)
                        .lineLimit(1)
                        .contentTransition(.numericText(value: stat.delta ?? 0))
                }
                if !wordy, let trace = samples {
                    sparkline(trace, dimmed ? ink.quietColor : toned ?? ink.lead, ink)
                }
            } else {
                ink.nothing("No value", style)
            }
            FaceStaleNote(stale: stat.stale)
        }
        .frame(maxWidth: .infinity, maxHeight: fills ? .infinity : nil, alignment: .topLeading)
        .padding(style.insets)
        .animation(Animation.respecting(.smooth(duration: style.glide), reduceMotion: reduceMotion), value: stat)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(spoken))
    }

    private func sparkline(_ trace: [Double], _ hue: Color, _ ink: FaceInk) -> some View {
        let rises = Trace.rises(trace)
        return ZStack {
            Fade(rises: rises, hue: hue)
            Trace(rises: rises, closed: false)
                .stroke(hue, style: StrokeStyle(lineWidth: FaceInk.stroke, lineCap: .round, lineJoin: .round))
            GeometryReader { proxy in
                let last = Trace.last(rises, in: CGRect(origin: .zero, size: proxy.size))
                Circle().strokeBorder(ink.rule, lineWidth: FaceInk.rule)
                    .frame(width: Self.end + 6, height: Self.end + 6)
                    .position(last)
                Circle().fill(hue)
                    .frame(width: Self.end, height: Self.end)
                    .position(last)
            }
        }
        .frame(maxWidth: .infinity, minHeight: Self.traceHeight, idealHeight: Self.traceHeight, maxHeight: fills ? .infinity : Self.traceHeight)
        .padding(.top, NativeAgentSpacing.sm)
        .opacity(dimmed ? 0.5 : 1)
        .accessibilityHidden(true)
    }

    private var wordy: Bool { stat.value?.doubleValue == nil }

    private var samples: [Double]? {
        guard let trace = stat.trace?.filter(\.isFinite), trace.count >= 3 else { return nil }
        return trace
    }

    private var traced: String? {
        guard !wordy, let trace = samples, let low = trace.min(), let high = trace.max() else { return nil }
        return "recently " + PartFace.figure(low, digits: stat.digits) + " to " + PartFace.figure(high, digits: stat.digits)
    }

    private var dimmed: Bool { stat.stale?["value"] != nil && contrast != .increased }

    private var spoken: String {
        [stat.label, stat.figure.map { $0 + (stat.shownUnit.map { " " + $0 } ?? "") } ?? "No value", stat.tone,
         stat.change.map { $0 + (stat.judged.map { $0 == "good" ? ", better" : ", worse" } ?? "") }, traced, FaceStaleNote.words(stat.stale)]
            .compactMap { $0 }.joined(separator: ", ")
    }

    private struct Fade: View {
        static let peak = 0.18

        let rises: [CGFloat]
        let hue: Color

        var body: some View {
            Canvas { context, size in
                let rect = CGRect(origin: .zero, size: size)
                guard rises.count >= 2, size.width > 0, size.height > 0 else { return }
                let area = Trace(rises: rises, closed: true).path(in: rect)
                let top = rises.indices.map { Trace.point($0, rises, in: rect).y }.min() ?? rect.minY
                let shading = Gradient(stops: [.init(color: hue.opacity(Self.peak), location: 0),
                                               .init(color: hue.opacity(Self.peak * 0.35), location: 0.45),
                                               .init(color: hue.opacity(0), location: 1)])
                context.fill(area, with: .linearGradient(shading, startPoint: CGPoint(x: rect.midX, y: top),
                                                         endPoint: CGPoint(x: rect.midX, y: rect.maxY)))
            }
        }
    }

    private struct Trace: Shape {
        static let inset: CGFloat = 4

        let rises: [CGFloat]
        let closed: Bool

        static func rises(_ samples: [Double]) -> [CGFloat] {
            let scale = samples.reduce(0) { max($0, abs($1)) }
            let least = (samples.min() ?? 0) / scale, most = (samples.max() ?? 0) / scale
            let span = most - least
            return samples.map { sample in
                let share = (sample / scale - least) / span
                return scale.isFinite && scale > 0 && span > 0 && share.isFinite ? CGFloat(min(max(share, 0), 1)) : 0.5
            }
        }

        static func point(_ index: Int, _ rises: [CGFloat], in rect: CGRect) -> CGPoint {
            let usable = rect.insetBy(dx: inset, dy: inset)
            let step = usable.width / CGFloat(max(1, rises.count - 1))
            return CGPoint(x: usable.minX + step * CGFloat(index), y: usable.maxY - usable.height * rises[index])
        }

        static func last(_ rises: [CGFloat], in rect: CGRect) -> CGPoint {
            rises.isEmpty ? .zero : point(rises.count - 1, rises, in: rect)
        }

        func path(in rect: CGRect) -> Path {
            var path = Path()
            guard rises.count >= 2 else { return path }
            for index in rises.indices {
                let point = Self.point(index, rises, in: rect)
                if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            if closed {
                path.addLine(to: CGPoint(x: Self.point(rises.count - 1, rises, in: rect).x, y: rect.maxY))
                path.addLine(to: CGPoint(x: Self.point(0, rises, in: rect).x, y: rect.maxY))
                path.closeSubpath()
            }
            return path
        }
    }
}
