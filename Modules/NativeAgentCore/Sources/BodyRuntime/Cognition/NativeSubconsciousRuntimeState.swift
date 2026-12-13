// Blueprint: | `NativeSubconsciousRuntimeState.swift` | Report active subconscious controls |

public struct NativeSubconsciousRuntimeState: Sendable, Equatable {
    public let enabled: Bool
    public let capsuleEnabled: Bool
    public let backgroundEnabled: Bool
    public let reflectionEnabled: Bool
    public let reflectionBudget: Int
    public let organismEnabled: Bool
    public let suspended: [String]
}
