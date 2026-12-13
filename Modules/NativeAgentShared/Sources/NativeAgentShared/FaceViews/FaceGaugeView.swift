import Foundation
import SwiftUI
// Blueprint: | `FaceGaugeView.swift` | A gauge block: its label and value on one line, a round-capped track in a quiet fill that shows at any share with the shown, rounded value's share in neutral ink (a share above 0 at least a cap no wider than 2% of the track; amber at or past its warn line, red at or past its critical line, nothing drawn at 0, full and never past it at the top, a plain note when the value is outside its range), the range's ends beneath unless it is the plain 0 to 100 percent, the share easing on the door's glide (still under Reduce Motion), the track outlined over its fill when contrast is raised, dimmed when stale, and one spoken line |

struct FaceGaugeView: View {
    private static let thickness: CGFloat = 10
    private static let trackFill = 0.2
    private static let capShare: CGFloat = 0.02

    let gauge: PartFace.Gauge
    @Environment(\.faceStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
            HStack(alignment: .firstTextBaseline, spacing: NativeAgentSpacing.sm) {
                if let label = gauge.label {
                    Text(label).font(style.detail).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: NativeAgentSpacing.sm)
                Text(shown).font(style.value).foregroundStyle(gauge.share == nil || dimmed ? .secondary : .primary).lineLimit(1)
                    .contentTransition(.numericText(value: gauge.value ?? 0))
            }
            track
            if let range = gauge.range, !gauge.plainPercent {
                HStack(spacing: NativeAgentSpacing.sm) {
                    Text(gauge.words(range.lowerBound))
                    Spacer(minLength: NativeAgentSpacing.sm)
                    Text(gauge.words(range.upperBound))
                }
                .font(style.caption.monospacedDigit()).foregroundStyle(.tertiary).lineLimit(1)
            }
            if let outside = gauge.outside {
                Text("The value is " + outside + ".").font(style.caption).foregroundStyle(.secondary)
            }
            FaceStaleNote(stale: gauge.stale)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(style.insets)
        .animation(Animation.respecting(.smooth(duration: style.glide), reduceMotion: reduceMotion), value: gauge)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(gauge.label ?? "Gauge"))
        .accessibilityValue(Text(spoken))
    }

    private var shown: String {
        guard let value = gauge.value, gauge.range != nil else { return "No value" }
        return gauge.words(value)
    }

    private var dimmed: Bool { gauge.stale != nil && contrast != .increased }

    private var ink: AnyShapeStyle {
        if dimmed { return AnyShapeStyle(.secondary) }
        return switch gauge.level {
        case .critical?: AnyShapeStyle(Color.red)
        case .warn?: AnyShapeStyle(style.inks.trouble)
        case nil: AnyShapeStyle(.primary)
        }
    }

    private var track: some View {
        Capsule().fill(.foreground.opacity(Self.trackFill))
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    let share = CGFloat(gauge.share ?? 0)
                    if share > 0 {
                        Capsule().fill(ink)
                            .frame(width: max(proxy.size.width * share, min(Self.thickness, proxy.size.width * Self.capShare)))
                    }
                }
            }
            .overlay {
                if contrast == .increased { Capsule().strokeBorder(.secondary) }
            }
            .frame(height: Self.thickness)
            .accessibilityHidden(true)
    }

    private var spoken: String {
        var words = [shown]
        if let range = gauge.range { words.append("from " + gauge.words(range.lowerBound) + " to " + gauge.words(range.upperBound)) }
        if let level = gauge.level { words.append("past its " + level.rawValue + " line") }
        if let outside = gauge.outside { words.append(outside) }
        if let stale = FaceStaleNote.words(gauge.stale) { words.append(stale) }
        return words.joined(separator: ", ")
    }
}
