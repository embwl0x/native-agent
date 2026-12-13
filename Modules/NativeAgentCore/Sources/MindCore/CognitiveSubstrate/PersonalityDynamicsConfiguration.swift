import Foundation

// Blueprint: | `PersonalityDynamicsConfiguration.swift` | `PersonalityDynamicsConfiguration`: bounds and checked persona warmth/humor |

public struct PersonalityDynamicsConfiguration: Sendable, Equatable {
    private static let baseWarmthEarnedSpan = 0.30
    private static let restToFormerRest = 0.15


    public let feltWarmthRest: Double = 0.40
    public let feltWarmthEarnedSpan: Double?
    public let feltWarmthUncertaintyCooling: Double = 0.45


    public let soundEchoWindow: TimeInterval = 7 * 24 * 60 * 60
    public let soundEchoWarmthFloor: Double = 0.25
    public let soundEchoFragmentMaxCharacters: Int = 90
    public let soundEchoCount: Int = 2
    public let soundEchoRecencyHalfLife: TimeInterval = 2.5 * 24 * 60 * 60
    public let soundEchoDutyCycle: Int = 4
    public let soundRutRecentTurnLimit: Int = 20
    public let soundEchoRegisterTolerance: Double = 0.35
    public let wornEchoThreshold: Int = 3
    public let soundRutMinimumTurnGap: Int = 2
    public let soundRutRepeatTurnGap: Int = 20
    public let soundRutRepeatWindow: TimeInterval = 6 * 60 * 60
    public let soundEchoLandingWeight: Double = 0.15


    public let fingerprintTintHalfLife: TimeInterval = 300
    public let personaValenceLift: Double = 0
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


    public let playModeWeight: Double?

    private init(feltWarmthEarnedSpan: Double? = PersonalityDynamicsConfiguration.restToFormerRest + PersonalityDynamicsConfiguration.baseWarmthEarnedSpan, playModeWeight: Double? = 0.5) {
        self.feltWarmthEarnedSpan = feltWarmthEarnedSpan
        self.playModeWeight = playModeWeight
    }

    public static let `default` = PersonalityDynamicsConfiguration()
    public static let unavailable = PersonalityDynamicsConfiguration(feltWarmthEarnedSpan: nil, playModeWeight: nil)

    public static func derived(warmth: Double, humor: Double) -> PersonalityDynamicsConfiguration {
        let centeredWarmth = (warmth.clamped01() - 0.5) * 2
        return PersonalityDynamicsConfiguration(
            feltWarmthEarnedSpan: max(0.45, restToFormerRest + baseWarmthEarnedSpan * (1 + centeredWarmth * 0.5)),
            playModeWeight: humor.clamped01()
        )
    }
}
