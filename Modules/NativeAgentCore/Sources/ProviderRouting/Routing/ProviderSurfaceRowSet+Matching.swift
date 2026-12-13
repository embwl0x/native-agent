import NativeAgentShared
// Blueprint: | `ProviderSurfaceRowSet+Matching.swift` | Match stored provider settings to current routing surfaces |

extension ProviderSurfaceRowSet {
    public init(surfacePreferenceKeys: Set<String>, activeProviderKeys: Set<String>) {
        let stored = Set(surfacePreferenceKeys.union(activeProviderKeys).map(canonicalRoutingSurface))
        self.init(visibleSurfaces: MODEL_SURFACES, unsupportedStoredKeys: stored.subtracting(Set(MODEL_SURFACES)).sorted())
    }
}
