// Blueprint: | `SurfaceLayoutAvailability.swift` | Checked layout readback and shipped content names |

public enum SurfaceLayoutAvailability: Codable, Sendable, Equatable {
    case available(SurfaceLayout)
    case unavailable(SurfaceLayoutFailure)

    public func get() throws -> SurfaceLayout {
        switch self {
        case .available(let layout): return layout
        case .unavailable(let failure): throw failure
        }
    }

    public var value: SurfaceLayout? {
        if case .available(let layout) = self { return layout }
        return nil
    }

    public var failure: SurfaceLayoutFailure? {
        if case .unavailable(let failure) = self { return failure }
        return nil
    }

    /// Layout controls presentation, never whether shipped content exists. An unavailable document exposes the vocabulary with its failure; it supplies no
    /// saved layout, fold state or writable version. The shipped profile still determines which content belongs in this view.
    public func contentNames(_ surface: String, profile: String?) -> [String] {
        switch self {
        case .available(let layout): return layout.shown(surface, profile: profile).map(\.name)
        case .unavailable:
            let off = Set(profile.flatMap { SurfaceLayout.shippedProfiles[$0]?.hidden } ?? [])
            return (SurfaceLayout.vocabulary.first { $0.surface == surface }?.blocks ?? [])
                .filter { !off.contains(surface + "." + $0.name) }.map(\.name)
        }
    }

    public func arranged<Item>(_ surface: String, profile: String?, _ items: [Item], name: (Item) -> String) -> [Item] {
        contentNames(surface, profile: profile).compactMap { key in items.first { name($0) == key } }
    }
}
