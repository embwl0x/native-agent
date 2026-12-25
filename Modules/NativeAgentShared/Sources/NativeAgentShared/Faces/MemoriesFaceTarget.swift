import Foundation
// Blueprint: | `MemoriesFaceTarget.swift` | `MemoriesFaceTarget`: the exact places a Memories row leads (graph, upkeep, a memory, a proposal waiting for the user, a rejected proposal) and the one link each of them has |

public enum MemoriesFaceTarget: Equatable, Sendable {
    case graph, upkeep
    case memory(String), proposal(String), rejected(String)

    public init?(row: String) {
        func id(_ kind: String) -> String? { row.hasPrefix(kind) && row.count > kind.count ? String(row.dropFirst(kind.count)) : nil }
        if row == "graph" { self = .graph }
        else if row == "upkeep" { self = .upkeep }
        else if let id = id("memory:") { self = .memory(id) }
        else if let id = id("proposal:") { self = .proposal(id) }
        else if let id = id("rejected:") { self = .rejected(id) }
        else { return nil }
    }

    public var row: String {
        switch self {
        case .graph: "graph"
        case .upkeep: "upkeep"
        case .memory(let id): "memory:" + id
        case .proposal(let id): "proposal:" + id
        case .rejected(let id): "rejected:" + id
        }
    }

    public var reads: Bool { self != .graph && self != .upkeep }

    public var link: String { "page:memories/" + row }
}
