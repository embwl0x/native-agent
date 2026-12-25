import Foundation
import NativeAgentShared
// Blueprint: | `ProviderRoutingSurfaceLookup.swift` | Routing surface and preference vocabulary and normalized surface lookup |

public let MODEL_SURFACES: [String] = ProviderSurfaceGroups.routing.flatMap(\.surfaces)

public func canonicalRoutingSurface(_ surface: String) -> String {
    TextNormalization.trimmedLowercased(surface)
}

public let REASONING_EFFORT_OPTIONS: [String] = ["default", "none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"]

public let SERVICE_TIER_OPTIONS: [String] = ["default", "priority"]

public let DEFAULT_REASONING_EFFORT: String = "high"

public enum ProviderRoutingSurfaceLookup {
    public static func value<V>(_ map: [String: V], _ surface: String) -> V? {
        map[canonicalRoutingSurface(surface)]
    }
}
