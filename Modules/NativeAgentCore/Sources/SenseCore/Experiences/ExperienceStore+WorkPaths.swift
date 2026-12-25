import Foundation
import GRDB
// Blueprint: | `ExperienceStore+WorkPaths.swift` | Latest file and working directory evidence from successful acts in the retained record |

extension ExperienceStore {
    package struct WorkPath: Sendable {
        package var at: Date
        package var changedAt: Date?
    }

    @concurrent package nonisolated func workPaths() async throws -> [String: WorkPath] {
        do {
            return try await workPathIndex.read(recordedPool())
        } catch CocoaError.fileReadNoSuchFile { return [:] }
    }

    actor WorkPathIndex {
        private weak var source: DatabasePool?
        private var through: Int64 = 0
        private var known = [String: WorkPath]()

        func read(_ pool: DatabasePool) throws -> [String: WorkPath] {
            let after = source === pool ? through : 0
            let cutoff = Date().addingTimeInterval(-ExperienceStore.detailHorizon)
            let (seq, additions) = try pool.read { db -> (Int64, [String: WorkPath]) in
                let end = try Int64.fetchOne(db, sql: "SELECT max(seq) FROM detail") ?? 0
                guard end > after else { return (end, [:]) }
                let rows = try Row.fetchCursor(db, sql: """
                    WITH acts AS MATERIALIZED (
                        SELECT at, row -> '$.actAccount.about' AS about, row -> '$.actAccount.folders' AS folders,
                            row ->> '$.actAccount.target.cwd' AS cwd, row ->> '$.actAccount.target.path' AS file FROM detail
                        WHERE kind = 'tool.dispatch' AND seq > ? AND at >= ? AND CASE WHEN \(ExperienceStore.detailJSONValid) THEN
                            (row ->> '$.actAccount.action') GLOB 'files.*' OR
                            (row ->> '$.actAccount.action') GLOB 'shell.*' OR
                            (row ->> '$.actAccount.action') GLOB 'git.*' END
                    ), paths AS (
                        SELECT at, value ->> '$.thing' AS path, ifnull(value ->> '$.changed', 0) AS changed FROM acts, json_each(acts.about)
                        UNION ALL SELECT at, value, 0 FROM acts, json_each(acts.folders)
                        UNION ALL SELECT at, cwd, 0 FROM acts
                        UNION ALL SELECT at, file, 0 FROM acts
                    )
                    SELECT path, MAX(at) AS worked, MAX(CASE WHEN changed THEN at END) AS changed FROM paths WHERE path LIKE '/%' GROUP BY path
                    """, arguments: [after, cutoff.timeIntervalSince1970])
                var paths = [String: WorkPath]()
                while let row = try rows.next() {
                    try Task.checkCancellation()
                    paths[row["path"] as String] = WorkPath(at: Date(timeIntervalSince1970: row["worked"]),
                                                            changedAt: (row["changed"] as Double?).map(Date.init(timeIntervalSince1970:)))
                }
                return (end, paths)
            }
            if source !== pool || seq < after { known.removeAll() }
            known = known.compactMapValues { path in
                path.at >= cutoff ? WorkPath(at: path.at, changedAt: path.changedAt.flatMap { $0 >= cutoff ? $0 : nil }) : nil
            }
            known.merge(additions) { WorkPath(at: max($0.at, $1.at), changedAt: [$0.changedAt, $1.changedAt].compactMap { $0 }.max()) }
            source = pool
            through = seq
            return known
        }
    }
}
