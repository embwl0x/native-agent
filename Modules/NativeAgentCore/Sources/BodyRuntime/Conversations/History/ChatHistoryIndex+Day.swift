import Foundation
import GRDB
// Blueprint: | `ChatHistoryIndex+Day.swift` | Tally daily speech and routes by conversation from the existing history index |

struct ConversationDay: Sendable {
    let session: String
    let routes: Set<String>
    let theirs: Int
    let mine: Int
    let first: Date
    let last: Date
    let peers: Set<String>
}

extension ChatHistoryIndex {
    func day(since: Date, until: Date) throws -> [ConversationDay] {
        try readExisting { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT h.path, l.role, l.author, l.route, l.instant, COALESCE(l.message_id, l.identity, hex(l.hash)) AS id
                FROM line l JOIN held h ON h.hash = l.hash
                WHERE l.valid = 1 AND l.shape = 2 AND l.mechanical = 0 AND l.instant >= ? AND l.instant <= ?
                    AND l.role IN ('user', 'assistant') AND l.route IN ('chat', 'telegram', 'ios', 'slack', 'agent-bridge', 'mind')
                ORDER BY l.instant, l.hash
                """, arguments: [since.timeIntervalSince1970, until.timeIntervalSince1970])
            return Dictionary(grouping: rows) { $0["path"] as String }.compactMap { path, rows in
                var seen: Set<String> = []
                let lines = rows.filter { seen.insert($0["id"] as String).inserted }
                guard let first = lines.first, let last = lines.last else { return nil }
                let theirs = lines.count { ($0["role"] as String) == "user" }
                return ConversationDay(session: URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent,
                    routes: Set(lines.map { $0["route"] as String }), theirs: theirs, mine: lines.count - theirs,
                    first: Date(timeIntervalSince1970: first["instant"]), last: Date(timeIntervalSince1970: last["instant"]),
                    peers: Set(lines.compactMap { row in
                        let author: String? = row["author"]
                        return author.flatMap { $0.hasPrefix("peer:") ? $0 : nil }
                    }))
            }
        } ?? []
    }
}
