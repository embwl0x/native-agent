import Foundation
import GRDB
import SenseCore
// Blueprint: | `ChatHistoryIndex+Day.swift` | Read from the history index when the user spoke and at which door, and tally a day's speech and routes by conversation |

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
    public func ownerActivity(since: Date, until: Date, telegramOwnerUserId: Int64?) throws -> [(at: Date, door: String)] {
        let owner = telegramOwnerUserId.map(String.init)
        return try using { try $0.read { db in
            var seen: Set<String> = []
            return try Row.fetchAll(db, sql: """
                SELECT instant, route, COALESCE(message_id, identity, hex(hash)) AS id
                FROM line WHERE valid = 1 AND shape = 2 AND role = 'user' AND mechanical = 0
                    AND (author = 'owner' OR (author = ? AND route = 'telegram'))
                    AND instant >= ? AND instant <= ? ORDER BY instant
                """, arguments: [owner, since.timeIntervalSince1970, until.timeIntervalSince1970])
                .compactMap { row in
                    let instant: Double = row["instant"], door: String = row["route"] ?? "chat"
                    let id: String = row["id"]
                    guard ContactThread.Line.original(id) == nil, seen.insert(door + ":" + id).inserted else { return nil }
                    return (at: Date(timeIntervalSince1970: instant), door: door)
                }
        } }
    }

    func day(since: Date, until: Date) throws -> [ConversationDay] {
        try using { try $0.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT DISTINCT f.path, l.number, l.hash, l.role, l.author, l.route, l.instant, COALESCE(l.message_id, l.identity, hex(l.hash)) AS id
                FROM line l JOIN held h ON h.line = l.number JOIN file f ON f.number = h.file
                WHERE l.valid = 1 AND l.shape = 2 AND l.mechanical = 0 AND l.instant >= ? AND l.instant <= ?
                    AND l.role IN ('user', 'assistant') AND l.route IN ('chat', 'telegram', 'ios', 'slack', 'agent-bridge', 'mind')
                ORDER BY l.instant, l.hash
                """, arguments: [since.timeIntervalSince1970, until.timeIntervalSince1970])
            return Dictionary(grouping: rows) { $0["path"] as String }.compactMap { path, rows in
                var seen: Set<String> = []
                let lines = rows.filter { row in
                    let id: String = row["id"]
                    return ContactThread.Line.original(id) == nil && seen.insert(id).inserted
                }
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
        } }
    }
}
