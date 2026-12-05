import Foundation
// Blueprint: | `OrganismDiurnalClock.swift` | Diurnal clock and derived sleep rhythm reading |

/// Interpret the user's declared day in the Mac's current local zone; never retain a separate zone.
public struct OrganismDiurnalClock: Sendable, Equatable {
    /// The declared quiet window in LOCAL wall-clock hours; `start > end` wraps midnight. Only a complete, nondegenerate window supplies a clock.
    public let quietStartHour: Int
    public let quietEndHour: Int

    public init?(
        quietStartHour: Int,
        quietEndHour: Int
    ) {
        guard (0...23).contains(quietStartHour), (0...23).contains(quietEndHour),
              quietStartHour != quietEndHour else { return nil }
        self.quietStartHour = quietStartHour
        self.quietEndHour = quietEndHour
    }

}

/// The clock publishes local phase (0 midnight, 0.5 noon) and nightliness (1 trough, 0 peak). Consumers add/clamp arousal offset without creating arousal from
/// silence; curiosity offset is already applied and must not be applied twice.
public struct OrganismDiurnalRead: Sendable, Equatable, Codable {
    public var timeOfDayPhase: Double
    public var nightliness: Double
    public var arousalOffset: Double
    public var curiosityOffset: Double

    public init(
        timeOfDayPhase: Double,
        nightliness: Double,
        arousalOffset: Double,
        curiosityOffset: Double
    ) {
        self.timeOfDayPhase = timeOfDayPhase.clamped01()
        self.nightliness = nightliness.clamped01()
        self.arousalOffset = arousalOffset.clampedSigned()
        self.curiosityOffset = curiosityOffset.clampedSigned()
    }
}
