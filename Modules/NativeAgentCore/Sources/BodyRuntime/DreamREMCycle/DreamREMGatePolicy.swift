import Foundation
import DeskCore
import PersistenceCore
// Blueprint: | `DreamREMGatePolicy.swift` | Decide dream and REM admission from the supplied facts |

public struct DreamREMGatePolicy: Sendable, Equatable {
    public var dreamScheduler: Bool
    public var dreamCycleEnabled: Bool
    public var remCycleEnabled: Bool

    public init(
        dreamScheduler: Bool = true,
        dreamCycleEnabled: Bool = true,
        remCycleEnabled: Bool = true
    ) {
        self.dreamScheduler = dreamScheduler
        self.dreamCycleEnabled = dreamCycleEnabled
        self.remCycleEnabled = remCycleEnabled
    }

    /// Resolve all flags from the same validated authority snapshot.
    public init(policy: [String: JSONValue]) throws {
        try self.init(
            dreamScheduler: SwiftNativeTrustCenter.policyFlag(policy, block: "trainingPolicy", key: "dream_scheduler", default: true),
            dreamCycleEnabled: SwiftNativeTrustCenter.policyFlag(policy, block: "personalityPolicy", key: "dream_cycle_enabled", default: true),
            remCycleEnabled: SwiftNativeTrustCenter.policyFlag(policy, block: "trainingPolicy", key: "rem_cycle_enabled", default: true)
        )
    }

    public var dreamEnabled: Bool { dreamScheduler && dreamCycleEnabled }

    public var remEnabled: Bool { remCycleEnabled }

    public static let dreamDisabledDetail =
        "Enable the Dream cycle toggle in Dreams to run a dream cycle."
    public static let remDisabledDetail =
        "Enable the REM cycle toggle in Dreams to run REM consolidation."
}
