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
        let store = AbilityStore(dataRoot: root)
        return try store.records(kind: kind, snapshot: snapshot).map(Self.readRow)
    }

    public func storedRows(kind: AbilityStore.Kind? = .part) throws -> [[String: JSONValue]] {
        try AbilityStore(dataRoot: root).records(kind: kind, snapshot: nil)
    }

    package static func match<Row>(_ name: String, in rows: [Row], fields: (Row) -> [String: JSONValue]) -> Row? {
        func matches(_ value: JSONValue?) -> Bool { value?.stringValue?.caseInsensitiveCompare(name) == .orderedSame }
        return rows.first { matches(fields($0)["id"]) }
            ?? rows.first { matches(fields($0)["name"]) }
            ?? rows.first { matches(fields($0)["face"]?.objectValue?["action"]) }
    }

    static func readRow(_ fields: [String: JSONValue]) throws -> [String: JSONValue] {
        let id = try JSONRow(.object(fields)).string("id")
        var row = fields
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
