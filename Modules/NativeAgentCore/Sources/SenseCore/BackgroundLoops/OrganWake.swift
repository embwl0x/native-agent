import Foundation
// Blueprint: | `OrganWake.swift` | Wake inputs and their observed reason |

/// What wakes an organ of the body. A rhythm is its nature (a daily backup, a weekly Doctor run, a presence heartbeat). An organ that runs on change
/// has no clock: its events, its own next meaningful deadline and launch are its only wakes, so a missed event is a defect fixed where it was lost,
/// never covered by a slow repair pass.
public enum OrganWake: Sendable, Equatable {
    case every(TimeInterval)
    case onChange

    public var period: TimeInterval? {
        if case .every(let period) = self { return max(0, period) }
        return nil
    }
}
