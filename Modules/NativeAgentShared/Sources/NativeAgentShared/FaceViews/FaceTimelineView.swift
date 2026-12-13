import Foundation
import SwiftUI
// Blueprint: | `FaceTimelineView.swift` | A timeline block: events in their given order on one grid: a dot for each on a thin rail drawn behind the rows from the first dot to the last, then each time in tertiary caption type with steady digits in the grid's time column (an ISO instant as a short time, seconds on every time when two neighbours fall in the same minute, the day added when it is not today, other words as written) beside what happened in primary ink, a plain "Nothing yet" when empty, one stale note, changes easing on the door's glide (still under Reduce Motion), and the events spoken in order |

struct FaceTimelineView: View {
    private static let dot: CGFloat = 7
    private static let lift: CGFloat = 4
    private static let railFill = 0.2
    private static let space = "FaceTimelineView.rail"

    let timeline: PartFace.Timeline
    @Environment(\.faceStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var centers: [Int: CGFloat] = [:]

    var body: some View {
        let events = timeline.events ?? []
        let times = Self.times(events.map(\.time))
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            if events.isEmpty {
                Text("Nothing yet").font(style.detail).foregroundStyle(.secondary)
            } else {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: NativeAgentSpacing.md, verticalSpacing: NativeAgentSpacing.sm) {
                    ForEach(Array(events.enumerated()), id: \.offset) { index, event in
                        GridRow {
                            Circle().fill(.secondary).frame(width: Self.dot, height: Self.dot)
                                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + Self.lift }
                                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.space)).midY } action: { centers[index] = $0 }
                            Text(times[index]).font(style.caption.monospacedDigit()).foregroundStyle(.tertiary).lineLimit(1)
                            Text(event.words ?? "No words").font(style.detail).foregroundStyle(event.words == nil ? .secondary : .primary)
                                .lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .background(alignment: .topLeading) {
                    let top = centers[0] ?? 0, bottom = centers[events.count - 1] ?? 0
                    Rectangle().fill(.foreground.opacity(Self.railFill))
                        .frame(width: 1, height: max(0, bottom - top))
                        .offset(x: (Self.dot - 1) / 2, y: top)
                        .accessibilityHidden(true)
                }
                .coordinateSpace(.named(Self.space))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(events.indices.map { times[$0] + ", " + (events[$0].words ?? "No words") }.joined(separator: "; ")))
            }
            FaceStaleNote(stale: timeline.stale)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(style.insets)
        .animation(Animation.respecting(.smooth(duration: style.glide), reduceMotion: reduceMotion), value: timeline)
    }

    static func times(_ given: [String?]) -> [String] {
        let dates = given.map { $0.flatMap(UserDisplayFormatters.parseISOTimestamp) }
        let close = dates.indices.contains { index in
            guard index > 0, let date = dates[index], let before = dates[index - 1] else { return false }
            return Calendar.current.isDate(before, equalTo: date, toGranularity: .minute)
        }
        return given.indices.map { index in
            guard let time = given[index], !time.isEmpty else { return "No time" }
            guard let date = dates[index] else { return time }
            var shape = Date.FormatStyle.dateTime.hour().minute()
            if close { shape = shape.second() }
            if !Calendar.current.isDateInToday(date) { shape = shape.month(.abbreviated).day() }
            return date.formatted(shape)
        }
    }
}
