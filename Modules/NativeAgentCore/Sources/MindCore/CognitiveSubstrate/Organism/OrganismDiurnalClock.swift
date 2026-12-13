import Foundation
// Blueprint: | `OrganismDiurnalClock.swift` | Diurnal clock and derived sleep rhythm reading |

public struct OrganismDiurnalClock: Sendable, Equatable {
    public let troughHour: Double

    public init?(
        quietStartHour: Int,
        quietEndHour: Int
    ) {
        guard (0...23).contains(quietStartHour), (0...23).contains(quietEndHour),
              quietStartHour != quietEndHour else { return nil }
        let span = quietStartHour < quietEndHour
            ? Double(quietEndHour - quietStartHour) : Double(24 - quietStartHour + quietEndHour)
        troughHour = (Double(quietStartHour) + span / 2).truncatingRemainder(dividingBy: 24)
    }

    public init?(troughHour: Double) {
        guard troughHour.isFinite, (0..<24).contains(troughHour) else { return nil }
        self.troughHour = troughHour
    }
}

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
