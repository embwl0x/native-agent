import Foundation
import NativeAgentShared

// Blueprint: | `CognitiveConfiguration.swift` | `CognitiveConfiguration`: cognition settings, Observatory availability and reflection spend ceilings |

public struct CognitiveConfiguration: Sendable, Equatable {
    public static let turnHalfLife: TimeInterval = 60 * 60

    public var enabled: Bool
    public var persistenceEnabled: Bool
    public var replyVoice = true
    public var replyFeelings = true
    public var replyAssociations = true
    public var capsuleInjectionEnabled: Bool
    public var backgroundMicrocyclesEnabled: Bool
    public var reflectiveCallsEnabled: Bool
    public var maximumActiveNodes: Int
    public var defaultDecayHalfLife: TimeInterval
    public var maximumMetadataKeys: Int
    public var maximumMetadataStringCharacters: Int
    public var maximumSummaryCharacters: Int
    public var maximumCapsuleCharacters: Int
    public var maximumWorkspaceItems: Int
    public var dailyReflectionCallBudget: Int
    public var reflectionSurface: String

    public init(
        enabled: Bool = false,
        persistenceEnabled: Bool = false,
        capsuleInjectionEnabled: Bool = false,
        backgroundMicrocyclesEnabled: Bool = false,
        reflectiveCallsEnabled: Bool = false,
        maximumActiveNodes: Int = 256,
        defaultDecayHalfLife: TimeInterval = CognitiveConfiguration.turnHalfLife,
        maximumMetadataKeys: Int = 12,
        maximumMetadataStringCharacters: Int = 500,
        maximumSummaryCharacters: Int = 500,
        maximumCapsuleCharacters: Int = 1800,
        maximumWorkspaceItems: Int = 12,
        dailyReflectionCallBudget: Int = 0,
        reflectionSurface: String = "cognition_reflection"
    ) {
        self.enabled = enabled
        self.persistenceEnabled = persistenceEnabled
        self.capsuleInjectionEnabled = capsuleInjectionEnabled
        self.backgroundMicrocyclesEnabled = backgroundMicrocyclesEnabled
        self.reflectiveCallsEnabled = reflectiveCallsEnabled
        self.maximumActiveNodes = max(1, maximumActiveNodes)
        self.defaultDecayHalfLife = max(1, defaultDecayHalfLife)
        self.maximumMetadataKeys = max(0, maximumMetadataKeys)
        self.maximumMetadataStringCharacters = max(0, maximumMetadataStringCharacters)
        self.maximumSummaryCharacters = max(0, maximumSummaryCharacters)
        self.maximumCapsuleCharacters = max(0, maximumCapsuleCharacters)
        self.maximumWorkspaceItems = max(1, maximumWorkspaceItems)
        self.dailyReflectionCallBudget = max(0, dailyReflectionCallBudget)
        self.reflectionSurface = reflectionSurface.trimmedNonEmpty ?? "cognition_reflection"
    }

    public static let disabled = CognitiveConfiguration(enabled: false)
}
