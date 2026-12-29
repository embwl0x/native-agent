import Foundation
import GRDB
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import Synchronization
// Blueprint: | `ChatHistoryIndex+Night.swift` | One ordered reading of the settled exchanges in live conversations through the start of the night, with each source's revision and the steering of all its speakers |

extension ChatHistoryIndex {
    struct NightExchange: Sendable {
        struct Message: Sendable {
            let run: String?
            let id: String
            let at: Date
            let role: String
            let content: String
        }

        let room: String
        let address: String
        let at: Date
        let position: Int
        let source: String
        let revision: String
        let messages: [Message]
    }

    struct NightReading: Sendable {
        var exchanges: [NightExchange] = []
        var gaps: [String] = []
    }

    func night(since: Double, through: Date, read: [String: String]) throws -> NightReading {
        let sessions = try SessionConversation(dataRoot: dataRoot, includingArchived: true)
        let files = try ChatSessionRetention.transcriptFiles(dataRoot: dataRoot, archived: [:]).filter { room, _ in
            sessions.kind(room)?.isOwnWork != true && !sessions.isHelper(room)
        }
        var result = try absorption.withLock { held -> NightReading in
            let (current, failed) = try manifests(of: files.map(\.1), &held)
            return try using(held.pool) { pool in
                try pool.read { db in
                    try Self.nightRows(files, sessions: sessions, current: current, failed: failed, since: since, through: through, read: read, in: db)
                }
            }
        }
        result.exchanges.sort { ($0.at, $0.room, $0.position) < ($1.at, $1.room, $1.position) }
        return result
    }

    private static func nightRows(_ files: [(String, URL)], sessions: SessionConversation, current: [URL: Manifest], failed: [URL: any Error],
                                  since: Double, through: Date, read: [String: String], in db: Database) throws -> NightReading {
        let damage = try db.cachedStatement(sql: """
            SELECT 1 FROM held h JOIN line l ON l.number = h.line WHERE h.file = ?
            AND ((l.shape = 0 AND l.identity != '') OR (h.question IS NOT NULL AND h.settled IS NULL)
                OR (l.role IN ('user','assistant') AND l.shape = 2 AND l.instant IS NULL)) LIMIT 1
            """)
        let members = try db.cachedStatement(sql: """
            SELECT q.question, q.settled, q.ending AS position, h.clean, h.line, l.role, l.message_id,
                   l.room, l.run_id, l.revision, l.instant, l.mechanical, l.author, l.peer
            FROM held q JOIN held h ON h.file = q.file AND h.opening = q.ending JOIN line l ON l.number = h.line
            WHERE q.file = ? AND q.settled > ? AND q.settled <= ? AND l.role IN ('user','assistant')
            ORDER BY q.ending, h.ending
            """)
        let words = try db.cachedStatement(sql: "SELECT raw_content FROM line WHERE number = ?")
        var result = NightReading()
        for (room, url) in files {
            try Task.checkCancellation()
            guard let file = current[url]?.file else {
                result.gaps.append("Conversation \(room) unread: \(failed[url]?.localizedDescription ?? "missing")")
                continue
            }
            guard try Int.fetchOne(damage, arguments: [file]) == nil else {
                result.gaps.append("Unreadable line or settlement time in \(room)")
                continue
            }
            let rows = try Row.fetchAll(members, arguments: [file, since, through.timeIntervalSince1970])
            for (position, group) in Dictionary(grouping: rows, by: { $0["position"] as Int }) {
                guard let first = group.first, first["role"] as String == "user", !(first["mechanical"] as Bool),
                      group.allSatisfy({ ($0["clean"] as Bool?) == true && ($0["room"] as String? ?? room) == room }) else { continue }
                let question: String = first["question"]
                let source = room + "/" + question
                let lived = group.filter { !($0["mechanical"] as Bool) }
                let revisions = lived.compactMap { $0["revision"] as String? }
                guard revisions.count == lived.count else { throw CocoaError(.fileReadCorruptFile) }
                let revision = SHA256Hex.of(utf8: revisions.joined())
                guard read[source] != revision else { continue }
                var messages: [NightExchange.Message] = []
                for row in lived {
                    guard let content = try String.fetchOne(words, arguments: [row["line"] as Int]) else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    if !content.isEmpty {
                        messages.append(.init(run: row["run_id"], id: row["message_id"], at: Date(timeIntervalSince1970: row["instant"]),
                                              role: row["role"], content: content))
                    }
                }
                guard !messages.isEmpty else { continue }
                let kind = sessions.kind(room)
                let peer = kind?.isPeerConversation == true || (first["peer"] as String?) != nil
                let user = !peer && (first["author"] as String?) == ChatHistorySearchRow.ownerAuthor
                let address = SessionStrand.address(room, kind: peer ? .agent : kind, user: user)
                result.exchanges.append(.init(room: room, address: address, at: Date(timeIntervalSince1970: first["settled"]),
                                              position: position, source: source, revision: revision, messages: messages))
            }
        }
        return result
    }
}
