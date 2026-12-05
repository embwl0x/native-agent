import NativeAgentShared
import Foundation
// Blueprint: | `CognitiveAffectState.swift` | Affect state and named feelings held across turns |

public struct CognitiveAffectState: Codable, Sendable, Equatable {
    public struct NamedFeeling: Codable, Sendable, Equatable {
        public enum Name: String, Codable, Sendable {
            case alarmed, angry, ashamed, guilty, longing, bored, disgusted, envious, awed, proud
        }

        static let retentionFloor = 0.05
        public let name: Name
        public internal(set) var strength: Double
        public let at: Date
    }

    public var arousal: Double
    public var uncertainty: Double
    public var taskPressure: Double
    public var socialWarmth: Double
    public var updatedAt: Date
    /// Save the lived fold seq with affect axes and anchors so every writer retains the mutation's proof; zero carries no watermark.
    public var lived: UInt64
    public var chosenRegister: CognitiveChosenRegister?
    public var namedFeeling: NamedFeeling?

    public init(
        arousal: Double = 0,
        uncertainty: Double = 0,
        taskPressure: Double = 0,
        socialWarmth: Double = 0,
        updatedAt: Date = Date(timeIntervalSince1970: 0),
        lived: UInt64 = 0,
        chosenRegister: CognitiveChosenRegister? = nil,
        namedFeeling: NamedFeeling? = nil
    ) {
        self.arousal = (arousal).clamped01()
        self.uncertainty = (uncertainty).clamped01()
        self.taskPressure = (taskPressure).clamped01()
        self.socialWarmth = socialWarmth.clampedSigned()
        self.updatedAt = updatedAt
        self.lived = lived
        self.chosenRegister = chosenRegister
        self.namedFeeling = namedFeeling
    }
}
