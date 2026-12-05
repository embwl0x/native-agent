import Foundation
// Blueprint: | `ChemicalState.swift` | Body chemical channels and their snapshot values |

public struct ChemicalState: Codable, Sendable, Equatable {
    public var warmth: Double
    public var vigilance: Double
    public var curiosity: Double
    public var fatigue: Double
    public var coherence: Double
    public var agency: Double
    public var tenderness: Double
    public var confidence: Double
    public var novelty: Double
    public var urgency: Double

    public init(
        warmth: Double = 0,
        vigilance: Double = 0,
        curiosity: Double = 0,
        fatigue: Double = 0,
        coherence: Double = 0.5,
        agency: Double = 0,
        tenderness: Double = 0,
        confidence: Double = 0.5,
        novelty: Double = 0,
        urgency: Double = 0
    ) {
        self.warmth = warmth.clampedSigned()
        self.vigilance = vigilance.clamped01()
        self.curiosity = curiosity.clamped01()
        self.fatigue = fatigue.clamped01()
        self.coherence = coherence.clamped01()
        self.agency = agency.clamped01()
        self.tenderness = tenderness.clamped01()
        self.confidence = confidence.clamped01()
        self.novelty = novelty.clamped01()
        self.urgency = urgency.clamped01()
    }

    public static let neutral = ChemicalState()

    public var isNeutral: Bool {
        self == .neutral
    }
}
