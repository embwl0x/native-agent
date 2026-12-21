import SwiftUI
// Blueprint: | `FaceGaugeBar.swift` | A gauge's `bar` form, a bullet bar across the block's width: its label in the family's label and, on the same line at the trailing edge, its figure and unit (steady digits, rolling on change) over its state word in the state's ink; a 12-point track in the family's track ink with each zone a stronger band of it (critical stronger than warn) and, beneath the track, the zone itself drawn as warn a dashed 3-point line (from its line to the critical line, or to the worse end) and critical a solid 4-point line (from its line to the worse end) in the trouble and bad inks, a rule in the rule ink down through the track to that line where each zone begins, so the zones part by weight, pattern and place as well as hue; the value a 4-point round-capped bar along the track's middle in its state's ink (a dot above 0, nothing at 0); the target a 2-point primary rule across the whole track with "target" and its exact value beneath it, measured and centred on the marker but held inside the bar's width, wrapping on its own line rather than ever being cut when it is wider than the bar; the range's ends beneath at the two ends unless it is the plain 0 to 100 percent; the outside note and stale note as the dial has them |

struct FaceGaugeBar: View {
    private static let track: CGFloat = 12
    private static let value: CGFloat = 4
    private static let below: CGFloat = 6

    let gauge: PartFace.Gauge
    let ink: FaceInk
    @Environment(\.faceStyle) private var style
    @State private var barWidth: CGFloat = 0
    @State private var aimWidth: CGFloat = 0

    var body: some View {
        let dimmed = FaceGaugeView.dimmed(gauge, ink)
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            HStack(alignment: .firstTextBaseline, spacing: NativeAgentSpacing.sm) {
                if let label = gauge.label { ink.label(label, style).lineLimit(1) }
                Spacer(minLength: NativeAgentSpacing.sm)
                VStack(alignment: .trailing, spacing: 0) {
                    if let value = gauge.value, gauge.range != nil {
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text(gauge.amount(value)).font(style.figure.monospacedDigit())
                                .foregroundStyle(gauge.share == nil || dimmed ? ink.quiet : AnyShapeStyle(.primary))
                                .contentTransition(.numericText(value: value))
                            if let unit = gauge.unit { Text(unit).font(style.detail).foregroundStyle(ink.quiet) }
                        }
                        .lineLimit(1).minimumScaleFactor(0.5)
                        if let state = gauge.state {
                            Text(state).font(style.caption.weight(.medium))
                                .foregroundStyle(gauge.level == nil || dimmed ? ink.quiet : AnyShapeStyle(FaceGaugeView.stateInk(gauge, ink)))
                                .lineLimit(1)
                        }
                    } else {
                        ink.nothing("No value", style).lineLimit(1)
                    }
                }
            }
            GeometryReader { proxy in bar(proxy.size.width) }
                .frame(height: Self.track + Self.below + FaceGaugeView.DialShape.criticalWidth)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { barWidth = $0 }
            if let aimed = FaceGaugeView.printed(gauge), let target = FaceGaugeView.place(gauge, aimed) {
                let line = FaceGaugeView.aim(gauge, aimed, ink, style)
                let lead = barWidth > 0 && aimWidth > 0
                    ? min(max(barWidth * CGFloat(target) - aimWidth / 2, 0), max(0, barWidth - aimWidth)) : 0
                line.fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, lead)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(alignment: .topLeading) {
                        line.fixedSize().hidden()
                            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { aimWidth = $0 }
                    }
            }
            if let range = gauge.range, !gauge.plainPercent {
                HStack {
                    Text(gauge.words(range.lowerBound))
                    Spacer(minLength: NativeAgentSpacing.xs)
                    Text(gauge.words(range.upperBound))
                }
                .font(style.caption.monospacedDigit()).foregroundStyle(ink.quiet).lineLimit(1)
            }
            if let outside = gauge.outside {
                Text("The value is " + outside + ".").font(style.caption).foregroundStyle(ink.quiet)
            }
            FaceStaleNote(stale: gauge.stale)
        }
    }

    private func bar(_ width: CGFloat) -> some View {
        let share = FaceGaugeView.share(gauge), zones = FaceGaugeView.zones(gauge, ink)
        let middle = Self.track / 2
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: FaceInk.corner, style: .continuous).fill(ink.track)
                .frame(width: width, height: Self.track)
            ForEach(Array(zones.enumerated()), id: \.offset) { _, zone in
                Rectangle().fill(ink.track.opacity(zone.critical ? 1 : 0.6))
                    .frame(width: width * (zone.to - zone.from), height: Self.track)
                    .offset(x: width * zone.from)
                Path { path in
                    let y = Self.track + Self.below
                    path.move(to: CGPoint(x: width * zone.from, y: y))
                    path.addLine(to: CGPoint(x: width * zone.to, y: y))
                }
                .stroke(zone.ink, style: FaceGaugeView.zoneStroke(zone))
                Rectangle().fill(ink.rule)
                    .frame(width: FaceInk.rule, height: Self.track + Self.below + FaceGaugeView.DialShape.criticalWidth / 2)
                    .offset(x: min(max(0, width * (gauge.lowIsBad == true ? zone.to : zone.from) - FaceInk.rule / 2), width - FaceInk.rule))
            }
            if share > 0 {
                Capsule().fill(FaceGaugeView.stateInk(gauge, ink))
                    .frame(width: max(Self.value, width * share), height: Self.value)
                    .offset(y: middle - Self.value / 2)
            }
            if let target = gauge.aimed.flatMap({ FaceGaugeView.place(gauge, $0) }) {
                Capsule().fill(.primary)
                    .frame(width: FaceInk.stroke, height: Self.track + 4)
                    .offset(x: min(max(0, width * CGFloat(target) - FaceInk.stroke / 2), width - FaceInk.stroke), y: -2)
            }
        }
        .frame(width: width, alignment: .topLeading)
    }
}
