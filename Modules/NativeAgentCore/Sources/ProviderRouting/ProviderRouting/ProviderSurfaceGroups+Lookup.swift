import NativeAgentShared
// Blueprint: | `ProviderSurfaceGroups+Lookup.swift` | Find routing groups and member surfaces |

extension ProviderSurfaceGroups {
    public static func group(for surface: String) -> ProviderSurfaceGroup? {
        let canonical = canonicalRoutingSurface(surface)
        return all.first { $0.surfaces.contains(canonical) }
    }

    public static func members(of surface: String) -> [String] {
        group(for: surface)?.surfaces ?? [canonicalRoutingSurface(surface)]
    }

}

