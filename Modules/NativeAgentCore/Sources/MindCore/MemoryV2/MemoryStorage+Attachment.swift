import Foundation
import GRDB
import PersistenceCore
// Blueprint: | `MemoryStorage+Attachment.swift` | Checks canonical memory and its indexes on attachment |

extension MemoryStorage {
    package struct QuickCheckInterrupted: LocalizedError {
        package let rows: [String]
        package let detail: String
        package var errorDescription: String? { detail }
    }

    public func quickCheck() async throws -> [String] {
        let rows = try await quickCheckOnFreshSnapshot()
        // A search index kept from another table is rebuilt from that table: its damage costs no memory.
        let damaged = Set(rows.compactMap { row -> String? in
            if row.hasPrefix("fts5: corruption"), let from = row.range(of: "from table \"") {
                return row[from.upperBound...].split(separator: "\"").first.map(String.init)
            }
            if let named = row.range(of: "malformed inverted index for FTS5 table ") {
                return row[named.upperBound...].split(separator: ".").last.map(String.init)
            }
            return nil
        })
        guard !damaged.isEmpty else { return rows }
        do {
            try await dbPool.write { db in
                for table in damaged where !table.contains("\"") {
                    guard let sql = try String.fetchOne(db, sql: "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = ?", arguments: [table]),
                          sql.localizedCaseInsensitiveContains("fts5"), sql.contains("content=") else { continue }
                    try db.execute(sql: "INSERT INTO \"\(table)\"(\"\(table)\") VALUES('rebuild')")
                }
            }
        } catch let error where !(error is CancellationError) {
            throw QuickCheckInterrupted(rows: rows, detail: "Derived index rebuild failed: \(error)")
        }
        do {
            return try await quickCheckOnFreshSnapshot()
        } catch let error where !(error is CancellationError) {
            throw QuickCheckInterrupted(rows: rows, detail: "Post-rebuild quick_check could not be completed: \(error)")
        }
    }

    private func quickCheckOnFreshSnapshot() async throws -> [String] {
        dbPool.invalidateReadOnlyConnections()
        do {
            let snapshot = try dbPool.makeSnapshot()
            return try await snapshot.read { db in try String.fetchAll(db, sql: "PRAGMA quick_check") }
        } catch let error as DatabaseError where error.resultCode == .SQLITE_CORRUPT || error.resultCode == .SQLITE_NOTADB {
            return [String(describing: error)]
        }
    }
}
