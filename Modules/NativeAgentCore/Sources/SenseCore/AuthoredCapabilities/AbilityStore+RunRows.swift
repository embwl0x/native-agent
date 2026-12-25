import Foundation
import GRDB
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AbilityStore+RunRows.swift` | Run accounting saved as one row for each ability, so a run writes its own ability's row (`writeRow`, `RowStore`) and publishes one snapshot; the earlier file of all of them is taken over whole |

extension AbilityStore {
    static let stateFile = "state.sqlite"
    private static let earlierStateFile = "state.json"
    public static let runsPath = "abilities/" + stateFile

    private static let runShape = RowStore.Shape(table: "run", schema: "CREATE TABLE run(id TEXT PRIMARY KEY, row TEXT NOT NULL) WITHOUT ROWID",
                                                 earlier: earlierStateFile) { bytes, db in
        guard let rows = (try? JSONValue.parse(bytes))?.objectValue else { throw uncheckableRows() }
        for (id, row) in rows {
            try db.execute(sql: "INSERT INTO run(id, row) VALUES(?, ?)", arguments: [id, try row.serialize(pretty: false)])
        }
    }

    static func isRunStorage(_ name: String) -> Bool { name.hasPrefix(stateFile) || name.hasPrefix(earlierStateFile) }

    public var runsURL: URL { root.appendingPathComponent(Self.stateFile) }
    var runRows: RowStore { RowStore.at(runsURL, Self.runShape) }

    func stateRevision() throws -> String {
        do { return try runRows.stands() ? try Self.fileRevision(runsURL) : "missing" }
        catch { throw stateRepairFailure(error) }
    }

    func runRowTexts() throws -> [String: String] {
        try runRows.read { db in
            Dictionary(uniqueKeysWithValues: try Row.fetchAll(db, sql: "SELECT id, row FROM run").map { ($0["id"] as String, $0["row"] as String) })
        } ?? [:]
    }

    package func runState(id: String) throws -> [String: JSONValue]? {
        do {
            let text = try runRows.read { db in
                try String.fetchOne(db, sql: "SELECT row FROM run WHERE id = ?", arguments: [id])
            } ?? nil
            guard let text else { return nil }
            return try Self.runRow(id: id, text).objectValue
        } catch { throw stateRepairFailure(error) }
    }

    static func runRow(id: String, _ text: String) throws -> JSONValue {
        guard let saved = try JSONValue.parse(Data(text.utf8)).objectValue else {
            throw failure("Ability run state for \(id) must be an accounting row.")
        }
        let row = JSONValue.object(saved.filter { $0.key != "practice" })
        try validateCounterRow(id: id, value: row)
        return row
    }

    func loadState(_ revision: String) throws -> [String: JSONValue] {
        guard revision != "missing" else { return [:] }
        do {
            var rows: [String: JSONValue] = [:]
            for (id, text) in try runRowTexts() { rows[id] = try Self.runRow(id: id, text) }
            guard try Self.fileRevision(runsURL) == revision else { throw ReadingChanged() }
            return rows
        } catch is ReadingChanged { throw ReadingChanged() }
        catch { throw stateRepairFailure(error) }
    }

    func writeRow(_ id: String, _ fields: [String: JSONValue]?) throws {
        let previous = try accountingSnapshot().value, row = fields.map(JSONValue.object)
        guard previous.rows[id] != row else { return }
        try write(row.map { [id: $0] } ?? [:], removing: row == nil ? [id] : [], over: previous)
    }

    func writeState(_ state: [String: JSONValue]) throws {
        let previous = try accountingSnapshot().value
        try write(state.filter { previous.rows[$0.key] != $0.value }, removing: previous.rows.keys.filter { state[$0] == nil }, over: previous)
    }

    private func write(_ changed: [String: JSONValue], removing gone: [String], over previous: Accounting) throws {
        guard !changed.isEmpty || !gone.isEmpty else { return }
        for (id, row) in changed { try Self.validateCounterRow(id: id, value: row) }
        try saveRunRows(changed, removing: gone)
        publishAccounting(previous.changing(changed, removing: gone), revision: try stateRevision(), place: folder.moved(Self.stateFile))
    }

    func saveRunRows(_ rows: [String: JSONValue], removing gone: [String]) throws {
        try runRows.write { db in
            for id in gone { try db.execute(sql: "DELETE FROM run WHERE id = ?", arguments: [id]) }
            for (id, row) in rows {
                try db.execute(sql: "INSERT INTO run(id, row) VALUES(?, ?) ON CONFLICT(id) DO UPDATE SET row = excluded.row",
                               arguments: [id, try row.serialize(pretty: false)])
            }
        }
    }

    static func uncheckableRows() -> ToolFailureError {
        ToolFailureError("The saved ability state has no checkable row boundaries. Restoring now could erase readable accounting and pending work. The saved bytes were kept in place.",
            effects: .none, owner: runsPath, status: .refused)
    }
}
