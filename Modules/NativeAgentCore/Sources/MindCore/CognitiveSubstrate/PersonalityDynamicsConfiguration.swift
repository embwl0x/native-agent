import Foundation

// Blueprint: | `PersonalityDynamicsConfiguration.swift` | `PersonalityDynamicsConfiguration`: bounds and checked persona warmth/humor |

public struct PersonalityDynamicsConfiguration: Sendable, Equatable {
    private static let baseWarmthEarnedSpan = 0.30
    private static let restToFormerRest = 0.15


    /// Where felt warmth rests with no earned warmth at all: neutral, between the `reserved` gate (0.35) and the `warm` gate (0.45). Warmth is earned upward
    /// from here and uncertainty cools downward, so every warmth word from lonely to tender is reachable and rest itself reads neither warm nor cold.
    public let feltWarmthRest: Double = 0.40
    public let feltWarmthEarnedSpan: Double?
    public let feltWarmthUncertaintyCooling: Double = 0.45


    public let soundEchoWindow: TimeInterval = 7 * 24 * 60 * 60
    /// AUTHENTICITY FLOOR, not a register filter: its only job is keeping never-minted stock phrasing out of the candidate pool.
    public let soundEchoWarmthFloor: Double = 0.25
    public let soundEchoFragmentMaxCharacters: Int = 90
    public let soundEchoCount: Int = 2
    public let soundEchoRecencyHalfLife: TimeInterval = 2.5 * 24 * 60 * 60
    /// Use one echo in N capsules; every-turn cues would become standing instructions.
    public let soundEchoDutyCycle: Int = 4
    public let soundRutRecentTurnLimit: Int = 20
    /// Half-width of the register band: candidates are ranked by how well they MATCH the room, not by how warm they are in absolute terms.
    public let soundEchoRegisterTolerance: Double = 0.35
    public let wornEchoThreshold: Int = 3
    public let soundRutMinimumTurnGap: Int = 2
    public let soundRutRepeatTurnGap: Int = 20
    public let soundRutRepeatWindow: TimeInterval = 6 * 60 * 60
    /// Echo ranking is `register-fit × age-decay × (1 + weight·landing)`. The 0.85…1.15 landing factor cannot override a register mismatch.
    public let soundEchoLandingWeight: Double = 0.15


    public let fingerprintTintHalfLife: TimeInterval = 300
    public let personaValenceLift: Double = 0
    /// Below this intensity no expressive fingerprint word is chosen; the frame still describes the available mood and body.
    public let feltIntensityFloor: Double = 0.14


    /// Refuse subject labels beyond the bound; truncation would invent a named thing.
    public let feltObjectMaximumLabelCharacters: Int = 32
    /// Match the silence floor so ambivalence requires two actual feelings rather than faint noise.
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
    /// Fixed rates remain usable; no warmth/humor is invented before a good read.
    public static let unavailable = PersonalityDynamicsConfiguration(feltWarmthEarnedSpan: nil, playModeWeight: nil)

    public static func derived(warmth: Double, humor: Double) -> PersonalityDynamicsConfiguration {
        let centeredWarmth = (warmth.clamped01() - 0.5) * 2
        return PersonalityDynamicsConfiguration(
            // Every persona can reach tender and beyond (at least 0.85); a warmer persona rises faster.
            feltWarmthEarnedSpan: max(0.45, restToFormerRest + baseWarmthEarnedSpan * (1 + centeredWarmth * 0.5)),
            playModeWeight: humor.clamped01()
        )
    }
}
