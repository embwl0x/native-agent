import Foundation
// Blueprint: | `InspectorThinkingLane.swift` | Inspector thinking display preference and surface eligibility |

public enum InspectorThinkingLane {
    public static let defaultsKey = "inspectorThinkingSummarized"

    public static let eligibleSurface = "chat"

    public static func isEnabledForSurface(
        _ surface: String,
        defaults: UserDefaults = .standard
    ) -> Bool {
        guard surface == eligibleSurface else { return false }
        return defaults.bool(forKey: defaultsKey)
    }
}
