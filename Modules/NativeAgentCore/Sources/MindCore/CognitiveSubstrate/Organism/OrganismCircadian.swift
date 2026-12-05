import Foundation
// Blueprint: | `OrganismCircadian.swift` | Circadian phase, sleep pressure and chemical targets |

public enum OrganismCircadian {
    /// Hard cap on the arousal lean the curve publishes. ≤ 0.15 by contract.
    public static let arousalAmplitude = 0.12
    /// Hard cap on the curiosity lean the curve applies. ≤ 0.15 by contract.
    public static let curiosityAmplitude = 0.09

    static func localHour(_ date: Date) -> Double {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
        let hour = Double(parts.hour ?? 0)
        let minute = Double(parts.minute ?? 0)
        let second = Double(parts.second ?? 0)
        return hour + minute / 60 + second / 3_600
    }

    /// The hour the body bottoms out: the midpoint of the declared quiet window (wrap-aware — 23→7 gives 3 AM).
    static func troughHour(_ clock: OrganismDiurnalClock) -> Double {
        let start = clock.quietStartHour, end = clock.quietEndHour
        let span = start < end ? Double(end - start) : Double(24 - start + end)
        return (Double(start) + span / 2).truncatingRemainder(dividingBy: 24)
    }

    public static func read(at date: Date, clock: OrganismDiurnalClock) -> OrganismDiurnalRead {
        let hour = localHour(date)
        let phase = (hour / 24).truncatingRemainder(dividingBy: 1)
        var offset = hour - troughHour(clock)
        offset = offset.truncatingRemainder(dividingBy: 24)
        if offset < -12 { offset += 24 }
        if offset >= 12 { offset -= 24 }
        let curve = -cos(.pi * offset / 12)
        return OrganismDiurnalRead(
            timeOfDayPhase: phase < 0 ? phase + 1 : phase,
            nightliness: (1 - curve) / 2,
            arousalOffset: arousalAmplitude * curve,
            curiosityOffset: curiosityAmplitude * curve
        )
    }

    /// Modulate only projected curiosity: negative clock lean applies fully, positive lean scales existing curiosity so silence stays silent; no clock changes
    /// nothing.
    public static func modulate(
        _ state: ChemicalState,
        at date: Date,
        clock: OrganismDiurnalClock?
    ) -> (state: ChemicalState, read: OrganismDiurnalRead?) {
        guard let clock else { return (state, nil) }
        let read = read(at: date, clock: clock)
        var next = state
        let delta = read.curiosityOffset
        next.curiosity = (
            delta >= 0 ? state.curiosity + delta * state.curiosity : state.curiosity + delta
        ).clamped01()
        return (next, read)
    }
}
