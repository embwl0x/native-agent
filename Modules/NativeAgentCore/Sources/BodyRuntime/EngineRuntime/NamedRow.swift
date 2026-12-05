import Foundation
import NativeAgentShared
// Blueprint: | `NamedRow.swift` | Look up exact or named rows and report stale selections |

enum NamedRow {
    static func find<Row>(_ wanted: String, kind: String, in rows: [Row], ids: (Row) -> [String], names: (Row) -> [String] = { _ in [] },
                          shown: (Row) -> String) throws -> Row {
        let key = wanted.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty, let row = rows.first(where: { ids($0).contains(key) })
            ?? rows.first(where: { names($0).contains { $0.caseInsensitiveCompare(key) == .orderedSame } }) { return row }
        let listed = rows.map(shown)
        throw PartCallError(code: "unknown_\(kind)", message: "No \(kind) called \(key.isEmpty ? "that" : key) is listed. "
            + (listed.isEmpty ? "None is listed; refresh Connectors." : "Listed: \(listed.joined(separator: ", "))."))
    }

    static func stale(_ why: String) -> PartCallError { PartCallError(code: "stale_row", message: why + " Refresh Connectors.") }
}
