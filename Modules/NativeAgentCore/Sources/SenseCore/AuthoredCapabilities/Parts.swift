import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `Parts.swift` | `storedRows`, `rows`; One part reader; display projections never write back; row-local name damage |

public struct Parts: Sendable {
    public typealias Outcome = (ok: Bool, text: String, fields: [String: JSONValue])
    public let root: URL
    public init(root: URL = PersistenceCore.defaultDataRoot()) { self.root = root }

    public func rows(kind: AbilityStore.Kind? = .part) throws -> [[String: JSONValue]] {
        try rows(kind: kind, snapshot: nil)
    }

    package func rows(kind: AbilityStore.Kind?, snapshot: AbilityStore.CatalogSnapshot?) throws -> [[String: JSONValue]] {
        try storedRows(kind: kind, snapshot: snapshot).map { try Self.readRow(.object($0)) }
    }

    public func storedRows(kind: AbilityStore.Kind? = .part) throws -> [[String: JSONValue]] {
        try storedRows(kind: kind, snapshot: nil)
    }

    private func storedRows(kind: AbilityStore.Kind?, snapshot: AbilityStore.CatalogSnapshot?) throws -> [[String: JSONValue]] {
        let abilities = AbilityStore(dataRoot: root)
        let registry = if let snapshot { try abilities.registry(snapshot, kind: kind) } else { try abilities.registry(kind: kind) }
        guard case .array(let rows) = registry else {
            throw ToolFailureError("The ability registry did not return rows.", effects: .none, owner: abilities.root.path,
                nextCall: ToolFailureError.call("app", ["action": .string("files.list"), "args": .object(["path": .string(abilities.root.path)])]),
                code: "ability_registry_shape", instruction: """
                    Inspect the ability sources and repair the reported malformed header from retained evidence; preserve versions and authority.
                    """, recovery: .inspect)
        }
        return try rows.map { try JSONRow($0).fields }
    }

    private static func readRow(_ value: JSONValue) throws -> [String: JSONValue] {
        let checked = try JSONRow(value)
        let id = try checked.string("id")
        var row = checked.fields
        switch row["name"] {
        case nil: row["name"] = .string(id)
        case .string?: break
        default:
            let detail = "Part \(id) has an invalid name field; expected a string. Repair name in its retained header."
            row["name"] = .string("\(id) (name unavailable)")
            row["status"] = .string("unavailable")
            row["unavailableReason"] = .string(detail)
        }
        return row
    }
}
