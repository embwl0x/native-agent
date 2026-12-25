import Foundation
// Blueprint: | `OneClock+Acceptance.swift` | Accepted instants grouped by spacing and zone, the local times they settle on a traveling queue, and cancellation of the declaration |

extension OneClock.Time {
    struct Acceptance: Codable, Equatable, Sendable {
        let first: Date
        var spacing: TimeInterval?
        var last: Date?
        var zone: TimeZone?

        func includes(_ instant: Date) -> Bool {
            if instant == first { return true }
            guard let spacing, spacing > 0, let last, first < instant, instant <= last else { return false }
            return instant.timeIntervalSince(first).truncatingRemainder(dividingBy: spacing) == 0
        }

        mutating func extend(_ instant: Date) -> Bool {
            let delta = instant.timeIntervalSince(last ?? first)
            guard delta > 0, spacing == nil || spacing == delta else { return false }
            spacing = delta
            last = instant
            return true
        }
    }

    struct Settlement: Codable, Equatable, Sendable {
        let stamp: String?
        let accepted: [Acceptance]?
        let cancelled: Bool?
    }

    var settlement: Settlement? {
        guard cancelled == true || acceptances != nil else { return nil }
        return Settlement(stamp: declarationStamp, accepted: acceptances, cancelled: cancelled)
    }

    package var settledOnly: Self? {
        guard settlement != nil || retired != nil else { return nil }
        var kept = self
        kept.ended = true
        kept.owed = nil
        kept.sourceDeadline = nil
        return kept
    }

    package mutating func keepSettlements(from other: Self) {
        guard id == other.id else { return }
        if retired == other.retired && sharesDeliveryHistory(with: other) { return }
        var history = other.retired ?? []
        if !sharesDeliveryHistory(with: other), let answer = other.settlement { history.append(answer) }
        for answer in history {
            if answer.stamp == declarationStamp {
                mergeAnswers(answer.accepted, cancelled: answer.cancelled, owed: nil)
            } else if retired?.contains(answer) != true {
                if retired == nil { retired = [] }
                retired?.append(answer)
            }
        }
    }

    package func accepted(_ instant: Date) -> Bool {
        guard let acceptances else { return false }
        if acceptances.contains(where: { $0.includes(instant) }) { return true }
        guard let zone = queueZone ?? projectionZone, acceptances.contains(where: { $0.zone != nil && $0.zone != zone }) else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let fields: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute, .second]
        let local = calendar.dateComponents(fields, from: instant)
        let fraction = instant.timeIntervalSinceReferenceDate - instant.timeIntervalSinceReferenceDate.rounded(.down)
        return acceptances.contains { series in
            guard let origin = series.zone, origin != zone else { return false }
            calendar.timeZone = origin
            guard let date = calendar.date(from: local), calendar.dateComponents(fields, from: date) == local else { return false }
            return series.includes(date.addingTimeInterval(fraction))
        }
    }

    package mutating func accept(_ instant: Date) {
        owed?.removeAll { $0 == instant }
        if owed?.isEmpty == true { owed = nil }
        guard !accepted(instant) else { return }
        let zone = queueZone
        if var series = acceptances?.last, series.zone == zone, series.extend(instant) {
            acceptances?.removeLast()
            acceptances?.append(series)
        } else {
            acceptances = (acceptances ?? []) + [Acceptance(first: instant, zone: zone)]
        }
    }

    mutating func cancel() {
        cancelled = true
        ended = true
        sourceDeadline = nil
        owed = nil
        if let delivered { next = delivered }
    }

    mutating func mergeAnswers(_ acceptedSeries: [Acceptance]?, cancelled withdrawn: Bool?, owed debt: [Date]?) {
        for series in acceptedSeries ?? [] where acceptances?.contains(series) != true {
            acceptances = (acceptances ?? []) + [series]
        }
        if let deadline = sourceDeadline, isSourceDriven, accepted(deadline) { sourceDeadline = nil }
        if cancelled == true || withdrawn == true {
            cancel()
        } else {
            let outstanding = Set((owed ?? []) + (debt ?? [])).filter { !accepted($0) }
            owed = outstanding.isEmpty ? nil : outstanding.sorted()
        }
    }
}

extension OneClock.Time {
    package mutating func projectQueue(next future: Self?, due: Date?) {
        if var future {
            future.queueZone = queueZone
            future.delivered = delivered
            future.owed = owed
            future.acceptances = acceptances
            future.retired = retired
            self = future
        } else {
            ended = true
        }
        if let due, !accepted(due) {
            delivered = max(delivered ?? due, due)
            owe(due)
        }
        if !isPending, let delivered { next = delivered }
    }

    package var disposable: Bool {
        !isPending && delivered == nil && owed == nil && acceptances == nil && cancelled != true
    }

    package mutating func retireQueue() {
        guard !disposable else { return }
        for date in owed ?? [] { accept(date) }
        cancel()
    }
}
