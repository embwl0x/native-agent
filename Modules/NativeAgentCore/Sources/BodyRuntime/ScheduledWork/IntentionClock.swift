import Foundation
import NativeAgentShared
import DeskCore
import PersistenceCore

// Blueprint: | `IntentionClock.swift` | `IntentionClock`: a MY QUEUE rhythm's occurrences from its own anchors and end |

public enum IntentionClock {
    public static func occurrence(_ step: DeskStep, at now: Date) -> Date? {
        guard let rhythm = step.rhythm, let filed = filed(step) else { return nil }
        let first = firstOccurrence(step, rhythm: rhythm)
        guard step.clockStart == nil || first != nil else { return nil }
        if let end = step.ends.endsAt, now >= end { return nil }
        var latest: Date? = step.watch != nil && filed <= now ? filed : nil
        if let interval = SchedulerJobNormalizer.rhythmInterval(rhythm) {
            let anchor = first ?? filed.addingTimeInterval(interval)
            let count = (now.timeIntervalSince(anchor) / interval).rounded(.down)
            if count >= 0 { latest = anchor.addingTimeInterval(count * interval) }
        } else {
            if let first, first <= now { latest = first }
            var lower = first ?? filed, upper = now
            guard lower <= now else { return nil }
            guard let earliest = SchedulerJobNormalizer.nextOccurrence(rhythm, after: lower) else { return nil }
            if earliest > now { return latest }
            latest = earliest
            lower = earliest
            while upper.timeIntervalSince(lower) >= 60 {
                let middle = lower.addingTimeInterval(upper.timeIntervalSince(lower) / 2)
                let probe = upper.timeIntervalSince(lower) < 120 ? lower : middle
                guard let next = SchedulerJobNormalizer.nextOccurrence(rhythm, after: probe) else { return nil }
                if next <= now {
                    latest = next
                    lower = next
                } else {
                    upper = probe
                }
            }
        }
        return latest
    }

    public static func next(_ step: DeskStep, after date: Date, zone: TimeZone = .current) -> Date? {
        guard let rhythm = step.rhythm, let filed = filed(step) else { return nil }
        let first = firstOccurrence(step, rhythm: rhythm, zone: zone)
        guard step.clockStart == nil || first != nil else { return nil }
        let next: Date?
        if let first, date < first { next = first }
        else if let interval = SchedulerJobNormalizer.rhythmInterval(rhythm) {
            let anchor = first ?? filed
            next = anchor.addingTimeInterval((max(0, date.timeIntervalSince(anchor)) / interval).rounded(.down) * interval + interval)
        } else {
            next = SchedulerJobNormalizer.nextOccurrence(rhythm, after: max(first ?? filed, date), zone: zone)
        }
        guard let next, step.ends.endsAt.map({ next < $0 }) ?? true else { return nil }
        return next
    }

    static func filed(_ step: DeskStep) -> Date? { step.filedAt.flatMap(DeskClock.parseISO) }

    private static func firstOccurrence(_ step: DeskStep, rhythm: JSONValue, zone: TimeZone = .current) -> Date? {
        guard let start = step.clockStart else { return nil }
        if SchedulerJobNormalizer.rhythmInterval(rhythm) != nil { return DeskClock.parseISO(start) }
        let parts = start.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        guard let whole = parts.first, whole.count == 19,
              let civil = DeskClock.parseISO(whole.replacingOccurrences(of: " ", with: "T") + "Z"),
              let utc = TimeZone(secondsFromGMT: 0) else { return nil }
        let fraction: TimeInterval
        if parts.count == 2 {
            guard !parts[1].isEmpty, parts[1].allSatisfy({ $0.isASCII && $0.isNumber }),
                  let value = Double("0." + String(parts[1])), value < 1 else { return nil }
            fraction = value
        } else { fraction = 0 }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: civil)
        calendar.timeZone = zone
        return calendar.date(from: components)?.addingTimeInterval(fraction)
    }
}
