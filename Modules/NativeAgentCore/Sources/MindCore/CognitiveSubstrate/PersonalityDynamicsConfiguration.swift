import Foundation

// Blueprint: | `PersonalityDynamicsConfiguration.swift` | `PersonalityDynamicsConfiguration`: bounds and checked persona warmth |

public struct PersonalityDynamicsConfiguration: Sendable, Equatable {
    private static let baseWarmthEarnedSpan = 0.30
    private static let restToFormerRest = 0.15

    public let feltWarmthRest: Double = 0.40
    public let feltWarmthEarnedSpan: Double?
    public let feltWarmthUncertaintyCooling: Double = 0.45

    public let fingerprintTintHalfLife: TimeInterval = 300
    public let feltIntensityFloor: Double = 0.14

    public let feltObjectMaximumLabelCharacters: Int = 32
    public let feltAmbivalenceNodeFloor: Double = 0.14

    public let moodRecencyHalfLife: TimeInterval = 6 * 60 * 60
    public let dispositionHalfLife: TimeInterval = 30 * 60 * 60
    public let dispositionNudgeMagnitude: Double = 0.08
    public let dispositionValenceCap: Double = 0.35

    public let arousalHalfLife: TimeInterval = 20 * 60
    public let uncertaintyHalfLife: TimeInterval = 45 * 60
    public let taskPressureHalfLife: TimeInterval = 45 * 60
    public let socialWarmthHalfLife: TimeInterval = 90 * 60

    public let sessionBridgeGapHours: Double = 6

    private init(feltWarmthEarnedSpan: Double? = PersonalityDynamicsConfiguration.restToFormerRest + PersonalityDynamicsConfiguration.baseWarmthEarnedSpan) {
        self.feltWarmthEarnedSpan = feltWarmthEarnedSpan
    }

    public static let `default` = PersonalityDynamicsConfiguration()
    public static let unavailable = PersonalityDynamicsConfiguration(feltWarmthEarnedSpan: nil)

    public static func derived(warmth: Double) -> PersonalityDynamicsConfiguration {
        let centeredWarmth = (warmth.clamped01() - 0.5) * 2
        return PersonalityDynamicsConfiguration(
            feltWarmthEarnedSpan: max(0.45, restToFormerRest + baseWarmthEarnedSpan * (1 + centeredWarmth * 0.5))
        )
    }
}
