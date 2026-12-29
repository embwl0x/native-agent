import Foundation
import SwiftUI
// Blueprint: | `FaceTimelineView.swift` | A timeline block: events in their given order, each known by its time and words (`LineKey`), on one grid: a mark for each on a rail in the family's rail ink drawn behind the rows between the marks (broken evenly, the same whole-point gap above and below each mark, and easing with the rows on the door's glide), each mark a ring in the full quiet ink (a calm ring for a good event, a heavier trouble ring for a warn one, a dot filled in the bad ink for a bad one), the newest event's mark filled (in its tone's ink, else the lead ink) inside a quiet halo whenever there are two or more events and every time is an instant, or every time a clock time such as 09:30 (read as `PartFace.Timeline` reads them; otherwise no event is named newest and the given order stands alone), then each time in caption type with steady digits in the quiet ink in the grid's time column (an ISO instant as a short time, seconds on every time when two neighbours fall in the same minute, the day added when it is not today, other words as written; a span's start and end joined by a dash) beside what happened in primary ink (a name in its words under its dotted line, pointed at by itself), under which a span (an event whose end is the same kind as its time and not before it, every span of the timeline's first span's kind) draws in its own row 3 points under its own words as a 4-point round-capped bar in its tone's ink, else the lead ink, on a hairline track every span of the timeline shares (one leading edge and one width: as wide as the widest spanned event's words, at least 96 points, but never wider than the words column, so equal spans draw equal and equal times line up) standing for the timeline's whole window (every start and end of that kind), at its place in that window, an event whose span cannot be drawn keeping its words and leaving the others' spans as they are; a plain "Nothing yet" when empty, one stale note, changes easing on the door's glide (still under Reduce Motion), and the events spoken in order with their ends, tones and the newest named; set from the block's top when a levelled row of columns makes the card taller |

struct FaceTimelineView: View {
    nonisolated private static let lift: CGFloat = 4
    nonisolated private static let space = "FaceTimelineView.rail"
    private static let gap: CGFloat = 3
    private static let track: CGFloat = 96

    let timeline: PartFace.Timeline
    @Environment(\.faceStyle) private var style
    @Environment(\.faceSecondaryInk) private var quiet
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.faceFillsRow) private var fills
    @State private var centers: [LineKey: CGFloat] = [:]
    @State private var reach: [LineKey: CGFloat] = [:]

    var body: some View {
        let ink = FaceInk(style, quiet: quiet, contrast: contrast)
        let events = timeline.events ?? []
        let keys = LineKey.keys(events.map { ($0.time ?? "") + "\u{0}" + ($0.words ?? "") })
        let times = Self.times(events.map(\.time)), ends = Self.times(events.map(\.end))
        let latest = Self.latest(events.map(\.time))
        let window = Self.window(events)
        let track = max(Self.track, (window?.spans.keys.compactMap { reach[keys[$0]] }.max() ?? 0))
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            if events.isEmpty {
                ink.nothing("Nothing yet", style)
            } else {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: NativeAgentSpacing.md, verticalSpacing: NativeAgentSpacing.sm) {
                    ForEach(Array(zip(keys, events.indices)), id: \.0) { key, index in
                        let event = events[index]
                        GridRow {
                            Group {
                                mark(event.tone, newest: index == latest, ink)
                                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + Self.lift }
                                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.space)).midY } action: { now in
                                        NativeAgentMotion.show(.moved) {
                                            centers[key] = now.rounded()
                                        }
                                    }
                                    .onDisappear { centers[key] = nil }
                                Text(times[index] + (event.end == nil ? "" : "\u{2013}" + ends[index])).font(style.caption.monospacedDigit())
                                    .foregroundStyle(ink.quiet).lineLimit(1)
                                VStack(alignment: .leading, spacing: Self.gap) {
                                    FaceWords.text(event.words ?? "No words", event.named, "words").font(style.detail)
                                        .foregroundStyle(event.words == nil ? ink.quiet : AnyShapeStyle(.primary))
                                        .lineLimit(3)
                                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { reach[key] = $0 }
                                        .onDisappear { reach[key] = nil }
                                    if let window, let span = window.spans[index] {
                                        spanBar(span, tone: event.tone, ink)
                                            .frame(maxWidth: track, alignment: .leading)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .faceNamedCell(index, event.about)
                        }
                    }
                }
                .background(alignment: .topLeading) { rail(keys, ink) }
                .coordinateSpace(.named(Self.space))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(events.indices.map { index in
                    let event = events[index]
                    return (index == latest ? "Latest, " : "") + times[index] + (event.end == nil ? "" : " to " + ends[index]) + ", "
                        + (event.words ?? "No words") + (event.tone.map { ", " + $0 } ?? "")
                }.joined(separator: "; ")))
                .modifier(FaceNamedLines(names: Dictionary(uniqueKeysWithValues: events.enumerated().compactMap { index, event in
                    event.about.map { (index, $0) }
                }), worded: events.contains { $0.named != nil }, reach: Self.gap))
            }
            FaceStaleNote(stale: timeline.stale)
        }
        .frame(maxWidth: .infinity, maxHeight: fills ? .infinity : nil, alignment: .topLeading)
        .padding(style.insets)
        .animation(Animation.respecting(NativeAgentMotion.glideCurve, reduceMotion: reduceMotion), value: timeline)
    }

    @ViewBuilder private func mark(_ tone: String?, newest: Bool, _ ink: FaceInk) -> some View {
        let toned = ink.status(tone)
        ZStack {
            if newest {
                Circle().strokeBorder(ink.rail, lineWidth: FaceInk.rule).frame(width: FaceInk.dot + 6, height: FaceInk.dot + 6)
            }
            if newest || tone == "bad" {
                Circle().fill(toned ?? ink.lead).frame(width: FaceInk.dot, height: FaceInk.dot)
            } else {
                Circle().strokeBorder(toned ?? ink.quietColor, lineWidth: tone == "warn" ? 2.5 : FaceInk.fine)
                    .frame(width: FaceInk.dot, height: FaceInk.dot)
            }
        }
        .frame(width: FaceInk.dot, height: FaceInk.dot)
    }

    private func spanBar(_ span: ClosedRange<Double>, tone: String?, _ ink: FaceInk) -> some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Rectangle().fill(ink.grid).frame(height: FaceInk.hairline)
                Capsule().fill(ink.status(tone) ?? ink.lead)
                    .frame(width: max(4, width * CGFloat(span.upperBound - span.lowerBound)), height: 4)
                    .offset(x: min(width * CGFloat(span.lowerBound), max(0, width - 4)))
            }
            .frame(width: width, height: 4)
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }

    private func rail(_ keys: [LineKey], _ ink: FaceInk) -> some View {
        let gap = FaceInk.dot / 2 + Self.gap
        return ZStack(alignment: .topLeading) {
            ForEach(Array(zip(keys, keys.dropFirst())), id: \.0) { above, below in
                if let top = centers[above], let bottom = centers[below], bottom - top > 2 * gap {
                    Rectangle().fill(ink.rail)
                        .frame(width: FaceInk.rule, height: bottom - top - 2 * gap)
                        .offset(x: (FaceInk.dot - FaceInk.rule) / 2, y: top + gap)
                }
            }
        }
        .accessibilityHidden(true)
    }

    static func moments(_ given: [String?]) -> [Double]? {
        let found = given.map { $0.flatMap(PartFace.Timeline.moment) }
        guard let first = found.first ?? nil, found.allSatisfy({ $0?.clock == first.clock }) else { return nil }
        return found.compactMap { $0?.seconds }
    }

    static func latest(_ given: [String?]) -> Int? {
        guard given.count >= 2, let moments = moments(given) else { return nil }
        return moments.indices.max { moments[$0] < moments[$1] }
    }

    static func window(_ events: [PartFace.Timeline.Event]) -> (spans: [Int: ClosedRange<Double>], all: ClosedRange<Double>)? {
        var kind: Bool?
        var spanned: [Int: (start: Double, stop: Double)] = [:]
        for (index, event) in events.enumerated() {
            guard let end = event.end, PartFace.Timeline.spanFault(from: event.time, to: end, kind: kind) == nil,
                  let start = event.time.flatMap(PartFace.Timeline.moment), let stop = PartFace.Timeline.moment(end) else { continue }
            kind = kind ?? stop.clock
            spanned[index] = (start.seconds, stop.seconds)
        }
        guard let kind else { return nil }
        let starts = events.compactMap { $0.time.flatMap(PartFace.Timeline.moment) }.filter { $0.clock == kind }.map(\.seconds)
        let low = min(starts.min() ?? .infinity, spanned.values.map(\.start).min() ?? .infinity)
        let high = max(starts.max() ?? -.infinity, spanned.values.map(\.stop).max() ?? -.infinity)
        guard low.isFinite, high.isFinite, high > low else { return nil }
        var spans: [Int: ClosedRange<Double>] = [:]
        for (index, span) in spanned { spans[index] = ((span.start - low) / (high - low))...((span.stop - low) / (high - low)) }
        return (spans, low...high)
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
