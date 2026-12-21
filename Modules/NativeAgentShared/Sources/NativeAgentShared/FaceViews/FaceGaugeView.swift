import Foundation
import SwiftUI
// Blueprint: | `FaceGaugeView.swift` | A gauge block, a drawn instrument in its form: `bar` handed to `FaceGaugeBar`; otherwise its label in the family's label above a dial (as wide as it is given up to 176 points; a three-quarter ring open at the bottom, or with `ring` a full ring from the top): a round-capped track in the family's track ink, on the dial eleven one-point ticks inside it (the two ends and the middle longer, in the rule ink; the rest shorter, in the faint grid ink), its warn and critical zones told apart from each other and from the track without hue (outside the track, warn a dashed 3-point arc from its line to the critical line, or to the worse end when there is none, critical a solid 4-point arc from its line to the worse end, toward the start with low_is_bad, in the trouble and bad inks; the track itself stronger inside each zone, more in critical; and a rule across the track where each zone begins), its target a 2-point primary marker across the track and out past it, with "target" and its exact value in medium caption type printed in the centre under the state word when that line, measured, fits the hole and the type is not an accessibility size, else on its own line beneath the dial, wrapping rather than ever being cut, the shown, rounded value's share as the gauge reports it (each place found after scaling the range by its largest magnitude, so a range whose width overflows still places it) as a round-capped arc in its state's ink (the lead ink while normal, the trouble ink when its exact value is at or past its warn line, the bad ink at or past its critical line; a dot above 0, the arc hidden at 0, never past the end), its figure and unit centred in the ring on the door's figure type with steady digits over its state word (its zone's name, Normal, Warning or Critical by default, in the state's ink, medium caption) when it has a line or named zones, both fitted to the hole, the range's ends under the dial's two ends (under the ring as one line) unless it is the plain 0 to 100 percent, a plain note when the value is outside its range, the arc easing and the figure rolling on the door's glide (still under Reduce Motion), its track and ticks stronger under Increase Contrast through the family's inks, the figure, arc and word in the quiet ink when stale unless contrast is raised, and one spoken line with its state and its target said exactly; set from the block's top when a levelled row of columns makes the card taller |

struct FaceGaugeView: View {
    typealias Zone = (from: CGFloat, to: CGFloat, ink: Color, critical: Bool)

    let gauge: PartFace.Gauge
    @Environment(\.faceStyle) private var style
    @Environment(\.faceSecondaryInk) private var quiet
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.faceFillsRow) private var fills
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var aimWidth: CGFloat = 0
    @State private var dialWidth: CGFloat = 0

    private static let room: CGFloat = 0.8

    private var ringed: Bool { gauge.form == "ring" }

    static func printed(_ gauge: PartFace.Gauge) -> Double? {
        gauge.aimed.flatMap { aimed in place(gauge, aimed).map { _ in aimed } }
    }

    private var centred: Bool {
        guard Self.printed(gauge) != nil, !typeSize.isAccessibilitySize, aimWidth > 0, dialWidth > 0 else { return false }
        return aimWidth <= DialShape(width: dialWidth, ringed: ringed).hole * Self.room
    }

    static func aim(_ gauge: PartFace.Gauge, _ aimed: Double, _ ink: FaceInk, _ style: FaceStyle) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: NativeAgentSpacing.xs) {
            Text("target").foregroundStyle(ink.quiet)
            Text(gauge.exact(aimed)).foregroundStyle(.primary)
        }
        .font(style.caption.weight(.medium).monospacedDigit())
    }

    var body: some View {
        let ink = FaceInk(style, quiet: quiet, contrast: contrast)
        Group {
            if gauge.form == "bar" {
                FaceGaugeBar(gauge: gauge, ink: ink)
            } else {
                VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
                    if let label = gauge.label {
                        ink.label(label, style).lineLimit(1)
                    }
                    Dial(ranged: ends != nil, ringed: ringed) { size in dial(size, ink, centred: centred) }
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { dialWidth = $0 }
                    if !centred, let aimed = Self.printed(gauge) {
                        Self.aim(gauge, aimed, ink, style).fixedSize(horizontal: false, vertical: true)
                    }
                    if let outside = gauge.outside {
                        Text("The value is " + outside + ".").font(style.caption).foregroundStyle(ink.quiet)
                    }
                    FaceStaleNote(stale: gauge.stale)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: fills ? .infinity : nil, alignment: .topLeading)
        .background(alignment: .topLeading) {
            if let aimed = Self.printed(gauge) {
                Self.aim(gauge, aimed, ink, style).fixedSize().hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { aimWidth = $0 }
            }
        }
        .padding(style.insets)
        .animation(Animation.respecting(.smooth(duration: style.glide), reduceMotion: reduceMotion), value: gauge)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(gauge.label ?? "Gauge"))
        .accessibilityValue(Text(Self.spoken(gauge)))
    }

    private var ends: (low: String, high: String)? {
        guard let range = gauge.range, !gauge.plainPercent else { return nil }
        return (gauge.words(range.lowerBound), gauge.words(range.upperBound))
    }

    static func dimmed(_ gauge: PartFace.Gauge, _ ink: FaceInk) -> Bool { gauge.stale != nil && !ink.raised }

    static func stateInk(_ gauge: PartFace.Gauge, _ ink: FaceInk) -> Color {
        if dimmed(gauge, ink) { return ink.quietColor }
        return switch gauge.level {
        case .critical?: ink.inks.bad
        case .warn?: ink.inks.trouble
        case nil: ink.lead
        }
    }

    static func share(_ gauge: PartFace.Gauge) -> CGFloat { CGFloat(gauge.share ?? 0) }

    static func place(_ gauge: PartFace.Gauge, _ number: Double) -> Double? { gauge.place(number) }

    static func zones(_ gauge: PartFace.Gauge, _ ink: FaceInk) -> [Zone] {
        guard let range = gauge.range else { return [] }
        func at(_ line: Double?) -> CGFloat? {
            guard let line, range.contains(line) else { return nil }
            return place(gauge, line).map { CGFloat($0) }
        }
        let low = gauge.lowIsBad == true
        let warn = at(gauge.warn), critical = at(gauge.critical)
        var zones: [Zone] = []
        if let warn {
            let stop = critical ?? (low ? 0 : 1)
            zones.append(low ? (stop, warn, ink.inks.trouble, false) : (warn, stop, ink.inks.trouble, false))
        }
        if let critical { zones.append(low ? (0, critical, ink.inks.bad, true) : (critical, 1, ink.inks.bad, true)) }
        return zones.filter { $0.to > $0.from }
    }

    static func zoneStroke(_ zone: Zone) -> StrokeStyle {
        zone.critical ? StrokeStyle(lineWidth: DialShape.criticalWidth, lineCap: .butt)
            : StrokeStyle(lineWidth: DialShape.warnWidth, lineCap: .butt, dash: [3, 2.5])
    }

    static func spoken(_ gauge: PartFace.Gauge) -> String {
        let shown = gauge.value.flatMap { value in gauge.range.map { _ in gauge.words(value) } } ?? "No value"
        var words = [shown]
        if let state = gauge.state { words.append(state) }
        if let range = gauge.range { words.append("from " + gauge.words(range.lowerBound) + " to " + gauge.words(range.upperBound)) }
        if let level = gauge.level { words.append("past its " + level.rawValue + " line") }
        if let target = gauge.aimed { words.append("target " + gauge.exact(target)) }
        if let outside = gauge.outside { words.append(outside) }
        if let stale = FaceStaleNote.words(gauge.stale) { words.append(stale) }
        return words.joined(separator: ", ")
    }

    private func dial(_ size: CGSize, _ ink: FaceInk, centred: Bool) -> some View {
        let shape = DialShape(width: size.width, ringed: ringed)
        let share = Self.share(gauge), zones = Self.zones(gauge, ink)
        return ZStack(alignment: .topLeading) {
            ring(shape, from: 0, to: 1).stroke(ink.track, style: StrokeStyle(lineWidth: shape.thickness, lineCap: .round))
            ForEach(Array(zones.enumerated()), id: \.offset) { _, zone in
                ring(shape, from: zone.from, to: zone.to)
                    .stroke(ink.track.opacity(zone.critical ? 1 : 0.6), style: StrokeStyle(lineWidth: shape.thickness, lineCap: .butt))
                ring(shape, from: zone.from, to: zone.to, radius: shape.zone).stroke(zone.ink, style: Self.zoneStroke(zone))
            }
            Canvas { context, _ in
                if !ringed {
                    for step in 0...10 {
                        let major = step % 5 == 0
                        let inner = shape.tickOuter - (major ? DialShape.majorTick : DialShape.minorTick)
                        var tick = Path()
                        tick.move(to: shape.point(Double(step) / 10, inner))
                        tick.addLine(to: shape.point(Double(step) / 10, shape.tickOuter))
                        context.stroke(tick, with: .color(major ? ink.rule : ink.grid), lineWidth: FaceInk.rule)
                    }
                }
                for zone in zones {
                    let start = gauge.lowIsBad == true ? zone.to : zone.from
                    var edge = Path()
                    edge.move(to: shape.point(Double(start), shape.radius - shape.thickness / 2))
                    edge.addLine(to: shape.point(Double(start), shape.zone + DialShape.criticalWidth / 2))
                    context.stroke(edge, with: .color(ink.rule), lineWidth: FaceInk.rule)
                }
            }
            .allowsHitTesting(false)
            ring(shape, from: 0, to: max(share, 0.002))
                .stroke(Self.stateInk(gauge, ink), style: StrokeStyle(lineWidth: shape.thickness, lineCap: .round))
                .opacity(share > 0 ? 1 : 0)
            if let target = gauge.aimed.flatMap({ Self.place(gauge, $0) }) {
                Path { path in
                    path.move(to: shape.point(target, shape.radius - shape.thickness / 2 - 2))
                    path.addLine(to: shape.point(target, shape.zone + DialShape.criticalWidth / 2 + 1))
                }
                .stroke(.primary, style: StrokeStyle(lineWidth: FaceInk.stroke, lineCap: .round))
            }
            centre(shape, ink, centred: centred)
            if let ends {
                Group {
                    if ringed {
                        Text(ends.low + " \u{2013} " + ends.high).frame(width: size.width)
                    } else {
                        HStack(spacing: NativeAgentSpacing.xs) {
                            Text(ends.low)
                            Spacer(minLength: NativeAgentSpacing.xs)
                            Text(ends.high)
                        }
                        .frame(width: shape.endsSpan)
                    }
                }
                .font(style.caption.monospacedDigit()).foregroundStyle(ink.quiet).lineLimit(1)
                .position(x: shape.centre.x, y: shape.endsBaseline)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    private func centre(_ shape: DialShape, _ ink: FaceInk, centred: Bool) -> some View {
        let dimmed = Self.dimmed(gauge, ink)
        return VStack(spacing: 0) {
            if let value = gauge.value, gauge.range != nil {
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(gauge.amount(value)).font(style.figure.monospacedDigit())
                        .foregroundStyle(gauge.share == nil || dimmed ? ink.quiet : AnyShapeStyle(.primary))
                        .contentTransition(.numericText(value: value))
                    if let unit = gauge.unit {
                        Text(unit).font(style.detail).foregroundStyle(ink.quiet)
                    }
                }
                .lineLimit(1).minimumScaleFactor(0.4)
                if let state = gauge.state {
                    Text(state).font(style.caption.weight(.medium))
                        .foregroundStyle(gauge.level == nil || dimmed ? ink.quiet : AnyShapeStyle(Self.stateInk(gauge, ink)))
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
            } else {
                ink.nothing("No value", style).lineLimit(1).minimumScaleFactor(0.6)
            }
            if centred, let aimed = Self.printed(gauge) {
                Self.aim(gauge, aimed, ink, style).lineLimit(1).fixedSize()
            }
        }
        .frame(width: shape.hole)
        .position(shape.centre)
    }

    private func ring(_ shape: DialShape, from: CGFloat, to: CGFloat, radius: CGFloat? = nil) -> some SwiftUI.Shape {
        let r = radius ?? shape.radius
        return Circle().trim(from: from * shape.sweep, to: to * shape.sweep)
            .rotation(.degrees(shape.start))
            .offset(x: shape.centre.x - r, y: shape.centre.y - r)
            .size(width: 2 * r, height: 2 * r)
    }

    struct DialShape {
        static let widest: CGFloat = 176
        static let warnWidth: CGFloat = 3
        static let criticalWidth: CGFloat = 4
        static let endsLine: CGFloat = 18
        static let majorTick: CGFloat = 5
        static let minorTick: CGFloat = 3

        let width: CGFloat
        let ringed: Bool

        var sweep: CGFloat { ringed ? 1 : 0.75 }
        var start: Double { ringed ? -90 : 135 }
        var thickness: CGFloat { min(10, max(6, width * 0.07)) }
        var margin: CGFloat { thickness / 2 + 3 + Self.criticalWidth }
        var radius: CGFloat { max(0, width / 2 - margin) }
        var zone: CGFloat { radius + thickness / 2 + 2 + Self.criticalWidth / 2 }
        var tickOuter: CGFloat { radius - thickness / 2 - 3 }
        var centre: CGPoint { CGPoint(x: width / 2, y: width / 2) }
        var hole: CGFloat { max(0, 2 * ((ringed ? radius - thickness / 2 : tickOuter) - 7)) }
        var bottom: CGFloat { ringed ? width : width / 2 + radius * 0.7071 + thickness / 2 }
        var endsSpan: CGFloat { 2 * (radius * 0.7071 + thickness / 2) }
        var endsBaseline: CGFloat { bottom + Self.endsLine / 2 }

        func point(_ share: Double, _ at: CGFloat) -> CGPoint {
            let angle = (start + 360 * Double(sweep) * share) * Double.pi / 180
            return CGPoint(x: centre.x + at * CGFloat(cos(angle)), y: centre.y + at * CGFloat(sin(angle)))
        }

        func height(ranged: Bool) -> CGFloat { bottom + (ranged ? Self.endsLine : 0) }
    }

    private struct Dial<Content: View>: View {
        let ranged: Bool
        let ringed: Bool
        @ViewBuilder let content: (CGSize) -> Content

        var body: some View {
            Fit(ranged: ranged, ringed: ringed) { GeometryReader { proxy in content(proxy.size) } }
        }

        private struct Fit: Layout {
            let ranged: Bool
            let ringed: Bool

            private func size(_ proposal: ProposedViewSize) -> CGSize {
                let given = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? DialShape.widest
                let width = min(DialShape.widest, max(0, given))
                return CGSize(width: width, height: DialShape(width: width, ringed: ringed).height(ranged: ranged))
            }

            func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { size(proposal) }

            func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
                subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(size(proposal)))
            }
        }
    }
}
