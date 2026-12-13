// Blueprint: | `KnowledgeGraphExtractedEntity.swift` | Entity identity extracted for graph indexing |

public struct KnowledgeGraphExtractedEntity: Sendable, Equatable {
    public var name: String
    public var type: String
    public var summary: String
    public var aliases: [String]

    public init(name: String, type: String, summary: String, aliases: [String] = []) {
        self.name = name
        self.type = type
        self.summary = summary
        self.aliases = aliases
    }
}
