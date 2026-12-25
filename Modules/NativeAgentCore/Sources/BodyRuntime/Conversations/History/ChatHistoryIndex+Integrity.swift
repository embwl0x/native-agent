import Foundation
import GRDB
import PersistenceCore
import Synchronization
import SenseCore
// Blueprint: | `ChatHistoryIndex+Integrity.swift` | What each saved conversation's lines came to for the Doctor: how many read, how many do not and which surface it began on, worked out once for a transcript's revision and shared by every check that asks |

extension ChatHistoryIndex {
    struct Integrity: Sendable {
        let stamp: SnapshotTailOpLog.FileStamp
        var rows = 0
        var malformed = 0
        var identity: SessionIdentityLedger.FileSummary?
    }

    @concurrent func integrity(of files: [URL]) async throws -> [URL: Integrity] {
        try absorption.withLock { held in
            let (read, failed) = try manifests(of: files, &held)
            if let error = failed.values.first(where: { $0 is DatabaseError }) { throw error }
            let owed = read.filter { held.integrity[$1.file]?.stamp != $1.stamp }
            if !owed.isEmpty {
                let found = try using(held.pool) { try $0.read { db in try owed.values.map { ($0.file, try Self.integrity(of: $0, in: db)) } } }
                held.integrity.merge(found) { $1 }
            }
            return read.compactMapValues { held.integrity[$0.file] }
        }
    }

    private static func integrity(of manifest: Manifest, in db: Database) throws -> Integrity {
        let rows = try db.cachedStatement(sql: """
            SELECT h.line, l.shape, l.shape = 0 AND l.identity = '' AS blank, l.source, l.message_id, l.role, l.timestamp
            FROM held h LEFT JOIN line l ON l.number = h.line WHERE h.file = ? ORDER BY h.ending
            """)
        var found = Integrity(stamp: manifest.stamp, identity: .init(stamp: manifest.stamp)), isWhole = true
        let lines = try Row.fetchCursor(rows, arguments: [manifest.file])
        while let line = try lines.next() {
            guard (line["line"] as Int?) != nil else { isWhole = false; continue }
            found.rows += 1
            if (line["shape"] as Int) == 2 {
                found.identity?.observe(source: line["source"], id: line["message_id"], role: line["role"], createdAt: line["timestamp"])
            } else {
                isWhole = false
                if (line["blank"] as Bool?) != true { found.malformed += 1 }
            }
        }
        if !isWhole { found.identity = nil }
        return found
    }
}
