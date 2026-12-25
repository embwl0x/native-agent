import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AttentionNotebook.swift` | The live turn notebook and measured changes commit together, attributed to the program and trial held by the writer |

public enum AttentionNotebook {
    private struct Book: Sendable, Equatable {
        var values: [String: JSONValue] = [:]
        var changes: [JSONValue] = []
    }

    private static func saved(_ root: URL) -> Kept<Book> {
        let url = root.appendingPathComponent("attention/notebook.json")
        return .at(url, empty: Book(), form: KeptForm(encode: {
            let record = JSONValue.array([.object($0.values), .array($0.changes)])
            return Data(try record.serialize(pretty: false).utf8)
        }, decode: { data in
            switch try JSONValue.parse(data) {
            case .object(let values): return Book(values: values)
            case .array(let pair) where pair.count == 2:
                if case .object(let values) = pair[0], case .array(let changes) = pair[1] {
                    return Book(values: values, changes: changes)
                }
            default: break
            }
            throw PersistenceCoreError.ioFailure("Unreadable turn notebook at \(url.path)")
        }))
    }

    public static func read(dataRoot: URL) throws -> [String: JSONValue] { try saved(dataRoot).read().values }

    package static func changes(dataRoot: URL, trial: String) throws -> [JSONValue] {
        try saved(dataRoot).read().changes.filter {
            let fields = $0.objectValue
            return fields?["writer"]?.stringValue == trial || fields?["during"]?.stringValue == trial
        }
    }

    @concurrent package static func write(_ set: [String: JSONValue], dataRoot: URL, turn: String, version: String, trial: String?) async throws {
        try AbilityStore.withLock {
            let row = try AbilityStore(dataRoot: dataRoot).runState(id: "turn")
            let open = row?["trial"]?.objectValue
            let history = row?["trials"]?.arrayValue ?? []
            let retained = Set((history + [row?["trial"] ?? .null]).compactMap { $0.objectValue?["trial_id"]?.stringValue })
            let writer = history.first { trial != nil && $0.objectValue?["trial_id"]?.stringValue == trial }?.objectValue
            try saved(dataRoot).edit { book in
                book.changes.removeAll {
                    let fields = $0.objectValue
                    let ids = [fields?["writer"]?.stringValue, fields?["during"]?.stringValue].compactMap { $0 }
                    return retained.isDisjoint(with: ids)
                }
                for (key, value) in set {
                    let before = book.values[key] ?? .null
                    book.values[key] = value == .null ? nil : value
                    guard before != value, open?["measure"] == .string(key) || writer?["measure"] == .string(key) else { continue }
                    var change: [String: JSONValue] = ["key": .string(key), "turn": .string(turn), "version": .string(version),
                        "before": before, "after": value, "writer": trial.map(JSONValue.string) ?? .null]
                    if open?["measure"] == .string(key) { change["during"] = open?["trial_id"] }
                    book.changes.append(.object(change))
                }
            }
        }
    }
}
