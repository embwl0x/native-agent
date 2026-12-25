import NativeAgentShared
// Blueprint: | `ProviderSurfaceGroups+Lookup.swift` | Find routing groups and member surfaces |

extension ProviderSurfaceGroups {
    static func parent(of surface: String) -> ProviderSurfaceGroup {
        surface == hourSurface ? mind : chat
    }

    static func savedProvider(for surface: String, in routes: [String: String]) -> String? {
        routes[surface] ?? parent(of: surface).surfaces.first.flatMap { routes[$0] } ?? routes["chat"]
    }

    public static func group(for surface: String) -> ProviderSurfaceGroup? {
        let canonical = canonicalRoutingSurface(surface)
        return routing.first { $0.surfaces.contains(canonical) }
    }

    public static func members(of surface: String) -> [String] {
        group(for: surface)?.surfaces ?? [canonicalRoutingSurface(surface)]
    }

}

