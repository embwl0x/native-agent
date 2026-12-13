import PersistenceCore
// Blueprint: | `MacLookCompileCaps.swift` | AX walk and perception compile bounds |

public struct MacLookCompileCaps: Sendable, Equatable {
    public let truncated: Bool
    public let affordancesOmitted: Bool
    public let maxAffordances: Int?
    public let maxNodes: Int?
    public let maxDepth: Int?
    public init(
        truncated: Bool,
        affordancesOmitted: Bool = false,
        maxAffordances: Int? = nil,
        maxNodes: Int? = nil,
        maxDepth: Int? = nil
    ) {
        self.truncated = truncated
        self.affordancesOmitted = affordancesOmitted
        self.maxAffordances = maxAffordances
        self.maxNodes = maxNodes
        self.maxDepth = maxDepth
    }
    public func toJSON() -> JSONValue {
        var object: [String: JSONValue] = ["truncated": .bool(truncated)]
        if let maxAffordances { object["max_affordances"] = .int(Int64(maxAffordances)) }
        if let maxNodes { object["max_nodes"] = .int(Int64(maxNodes)) }
        if let maxDepth { object["max_depth"] = .int(Int64(maxDepth)) }
        return .object(object)
    }
}
