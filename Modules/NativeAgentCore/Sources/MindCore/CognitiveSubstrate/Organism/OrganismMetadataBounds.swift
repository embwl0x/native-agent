// Blueprint: | `OrganismMetadataBounds.swift` | Organism observation metadata bounds |

public struct OrganismMetadataBounds: Sendable, Equatable {
    public var maximumKeys: Int
    public var maximumStringCharacters: Int
    public var maximumArrayItems: Int
    public var maximumDepth: Int

    public init(
        maximumKeys: Int = 12,
        maximumStringCharacters: Int = 240,
        maximumArrayItems: Int = 8,
        maximumDepth: Int = 3
    ) {
        self.maximumKeys = max(0, maximumKeys)
        self.maximumStringCharacters = max(0, maximumStringCharacters)
        self.maximumArrayItems = max(0, maximumArrayItems)
        self.maximumDepth = max(1, maximumDepth)
    }

    public static let defaults = OrganismMetadataBounds()
}
