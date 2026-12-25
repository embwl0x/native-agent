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

    public init(policy: [String: JSONValue]) throws {
        try self.init(
            dreamScheduler: TrustCenter.policyFlag(policy, block: "trainingPolicy", key: "dream_scheduler", default: true),
            dreamCycleEnabled: TrustCenter.policyFlag(policy, block: "personalityPolicy", key: "dream_cycle_enabled", default: true),
            remCycleEnabled: TrustCenter.policyFlag(policy, block: "trainingPolicy", key: "rem_cycle_enabled", default: true)
        )
    }

    var dreamSaved: Bool { dreamScheduler && dreamCycleEnabled }
    public var dreamEnabled: Bool { Self.innerLifeEnabled && dreamSaved }
    static var innerLifeEnabled: Bool { NativeCognitionRuntime.innerLifeIsOn(defaults: .standard) }

    public var remEnabled: Bool { Self.innerLifeEnabled && remCycleEnabled }

    public static let dreamDisabledDetail =
        "I need An inner life and Dreams at night on."
    public static let remDisabledDetail =
        "I need An inner life and Weekly dream consolidation on."
}
