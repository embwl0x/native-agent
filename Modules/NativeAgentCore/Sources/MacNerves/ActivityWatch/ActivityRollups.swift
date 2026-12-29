import Foundation

// Blueprint: | `ActivityRollups.swift` | `ActivityRollups`: timezone-relative buckets, top apps and exemplars; span overlap is clipped to the requested range |

struct ActivityRollups: Sendable {
    enum RollupError: Error, LocalizedError, Equatable {
        case sourceRowsExceeded(limit: Int)
        case invalidEventCount(source: String)
        case unreadableInterval

        var errorDescription: String? {
            switch self {
            case .sourceRowsExceeded(let limit):
                return """
                    More than \(limit) activity spans match this request. Ask for a shorter range or one bundle_id so NativeAgent \
                    does not return an incomplete answer.
                    """
            case .unreadableInterval:
                return "The calendar could not divide this range into local hours or days."
            case .invalidEventCount(let source):
                return "Activity event counts are negative or exceed the supported integer range (\(source)); retained history was left unchanged."
            }
        }
    }

    static let answerRowCap = 50
    static let sourceSpanLimit = 20_000

    let store: ActivitySpanStore
    let policy: ActivityPolicy

    private struct Total {
        var name = ""
        var seconds = 0.0
        var events = 0.0
        var count = 0

        @discardableResult mutating func add(_ span: ActivitySpan, seconds overlap: Double) -> Double {
            let share = Double(span.eventCount) * (overlap / span.duration)
            name = span.appName
            seconds += overlap
            events += share
            count += 1
            return share
        }
    }

    private static func buckets(
        spans: [ActivitySpan], from: Double, to: Double, timezone: TimeZone
    ) throws -> [ActivityAnswer.Bucket] {
        guard !spans.isEmpty else { return [] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timezone
        let grain: Calendar.Component = (to - from) > 36 * 3600 ? .day : .hour
        let ordered = spans.sorted {
            if $0.startedAt != $1.startedAt { return $0.startedAt < $1.startedAt }
            return $0.id < $1.id
        }
        var out: [ActivityAnswer.Bucket] = []
        var cursor = 0
        var active: [ActivitySpan] = []

        var windowStart = from
        while windowStart < to {
            let date = Date(timeIntervalSince1970: windowStart)
            guard let interval = calendar.dateInterval(of: grain, for: date),
                  interval.start.timeIntervalSince1970 <= windowStart, interval.end.timeIntervalSince1970 > windowStart else {
                throw RollupError.unreadableInterval
            }
            let bucketStart = interval.start.timeIntervalSince1970
            let bucketEnd = interval.end.timeIntervalSince1970
            let windowEnd = min(bucketEnd, to)
            active.removeAll { ($0.endedAt ?? $0.lastSeenAt) <= windowStart }
            while cursor < ordered.count, ordered[cursor].startedAt < windowEnd {
                let span = ordered[cursor]
                if (span.endedAt ?? span.lastSeenAt) > windowStart {
                    active.append(span)
                }
                cursor += 1
            }

            var totals: [String: Total] = [:]
            for span in active {
                let end = min(span.endedAt ?? span.lastSeenAt, windowEnd)
                totals[span.bundleId, default: Total()].add(span, seconds: end - max(span.startedAt, windowStart))
            }
            for (bundle, total) in totals {
                out.append(.init(start: bucketStart, end: bucketEnd, appName: total.name, seconds: total.seconds,
                                 bundleId: bundle, spanCount: total.count, eventCount: total.events))
            }
            windowStart = windowEnd
        }
        return out
    }

    private static func merge(_ spans: [ActivitySpan]) throws -> [ActivitySpan] {
        var out: [ActivitySpan] = []
        for span in spans {
            guard let previous = out.last,
                  previous.bundleId == span.bundleId,
                  previous.titleRedacted == span.titleRedacted else {
                out.append(span)
                continue
            }
            let previousEnd = previous.endedAt ?? previous.lastSeenAt
            guard span.startedAt <= previousEnd else {
                out.append(span)
                continue
            }
            let spanEnd = span.endedAt ?? span.lastSeenAt
            let count = previous.eventCount.addingReportingOverflow(span.eventCount)
            guard !count.overflow, previous.eventCount >= 0, span.eventCount >= 0 else {
                throw RollupError.invalidEventCount(source: "spans \(previous.id), \(span.id)")
            }
            _ = out.popLast()
            out.append(ActivitySpan(
                id: previous.id,
                startedAt: previous.startedAt,
                endedAt: max(previousEnd, spanEnd),
                lastSeenAt: max(previous.lastSeenAt, span.lastSeenAt),
                bundleId: previous.bundleId,
                appName: previous.appName,
                titleRedacted: previous.titleRedacted,
                eventCount: count.partialValue,
                closeReason: span.closeReason,
                tzOffsetMin: previous.tzOffsetMin
            ))
        }
        return out
    }

    private static func checkedEventCount(_ value: Double, source: String) throws -> Int {
        guard let count = Int(exactly: value.rounded()), count >= 0 else {
            throw RollupError.invalidEventCount(source: source)
        }
        return count
    }


    @concurrent func answerBundle(_ request: ActivityQueries.Request) async throws -> ActivityAnswer {
        let from = request.from, to = request.to
        let spans = try await store.spansOverlapping(
            from: from,
            to: to,
            limit: Self.sourceSpanLimit + 1,
            policy: policy,
            bundleID: request.bundleID
        )
        guard spans.count <= Self.sourceSpanLimit else {
            throw RollupError.sourceRowsExceeded(limit: Self.sourceSpanLimit)
        }

        let cap = max(3, request.rowCap)
        let sectionLimit = min(10, max(1, cap / 5))
        let bucketLimit = cap - 2 * sectionLimit

        var totalSeconds = 0.0
        var totals: [String: Total] = [:]
        let clipped = try spans.map { span -> ActivitySpan in
            let start = max(span.startedAt, from)
            let end = min(span.endedAt ?? span.lastSeenAt, to)
            let overlap = end - start
            totalSeconds += overlap
            let events = totals[span.bundleId, default: Total()].add(span, seconds: overlap)
            return ActivitySpan(
                id: span.id, startedAt: start,
                endedAt: span.endedAt == nil ? nil : end, lastSeenAt: end,
                bundleId: span.bundleId, appName: span.appName,
                titleRedacted: span.titleRedacted,
                eventCount: try Self.checkedEventCount(events, source: "span \(span.id)"),
                closeReason: span.closeReason, tzOffsetMin: span.tzOffsetMin
            )
        }
        let apps = try totals.map { bundle, total in
            ActivityAnswer.AppTime(appName: total.name, seconds: total.seconds, bundleId: bundle, spanCount: total.count,
                                   eventCount: try Self.checkedEventCount(total.events, source: "app \(bundle)"))
        }.sorted { ($0.seconds, $1.bundleId) > ($1.seconds, $0.bundleId) }
        let dropped = apps.dropFirst(sectionLimit)

        let allBuckets = try Self.buckets(spans: spans, from: from, to: to, timezone: request.timezone)
        let keptBuckets = allBuckets
            .sorted { lhs, rhs in
                if lhs.seconds != rhs.seconds { return lhs.seconds > rhs.seconds }
                if lhs.start != rhs.start { return lhs.start < rhs.start }
                return lhs.bundleId < rhs.bundleId
            }
            .prefix(bucketLimit)
            .sorted { ($0.start, $0.seconds) < ($1.start, $1.seconds) }

        let allExemplars = try Self.merge(clipped)
        var keptExemplars: [ActivitySpan] = []
        for span in allExemplars {
            func precedes(_ other: ActivitySpan) -> Bool { (span.duration, other.startedAt) > (other.duration, span.startedAt) }
            if keptExemplars.count == sectionLimit, let last = keptExemplars.last {
                guard precedes(last) else { continue }
                keptExemplars.removeLast()
            }
            keptExemplars.insert(span, at: keptExemplars.firstIndex(where: precedes) ?? keptExemplars.endIndex)
        }

        var truncated: [String] = []
        if !dropped.isEmpty {
            let droppedSeconds = dropped.reduce(0) { $0 + $1.seconds }
            truncated.append(
                "topApps: \(dropped.count) of \(apps.count) apps omitted "
                    + "(\(Int(droppedSeconds.rounded())) s)"
            )
        }
        if keptBuckets.count < allBuckets.count {
            truncated.append(
                "buckets: \(allBuckets.count - keptBuckets.count) of \(allBuckets.count) omitted"
            )
        }
        if keptExemplars.count < allExemplars.count {
            truncated.append(
                "exemplars: \(allExemplars.count - keptExemplars.count) of "
                    + "\(allExemplars.count) omitted"
            )
        }

        var titles = ActivityPolicy.TitleFilter()
        let titlesOn = policy.captureTitles && !policy.appNameOnlyMode
        return ActivityAnswer(
            totalSeconds: totalSeconds, topApps: Array(apps.prefix(sectionLimit)), buckets: keptBuckets,
            exemplars: keptExemplars.map {
                .init(appName: $0.appName, titleRedacted: titles.allows($0.bundleId, under: policy) ? $0.titleRedacted : nil,
                    seconds: $0.duration, startedAt: $0.startedAt, endedAt: $0.endedAt, bundleId: $0.bundleId, eventCount: $0.eventCount,
                    closeReason: $0.closeReason?.rawValue)
            },
            truncated: truncated, from: from, to: to, timezone: request.timezone.identifier, rowCap: cap,
            recordingLimits: .init(titlesRecorded: titlesOn, browserTitlesRecorded: titlesOn && policy.browserTitlesEnabled,
                appNameOnlyMode: policy.appNameOnlyMode, excludedAppCount: policy.effectiveExcludedBundleIDs.count,
                retentionDays: policy.retentionDays, note: """
                    Excluded apps are filtered on read as well as at capture time, so this answer omits them even for days when they were still being \
                    recorded. Window titles, where recorded, are secret-redacted only — redaction catches shaped secrets such as tokens and codes, it does \
                    not make a title private.
                    """))
    }
}
