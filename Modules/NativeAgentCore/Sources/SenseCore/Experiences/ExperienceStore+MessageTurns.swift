import Foundation
import GRDB
import NativeAgentShared
// Blueprint: | `ExperienceStore+MessageTurns.swift` | One read of the turns named by transcript references and their dispatches, restricted to the messages’ conversations |

extension ExperienceStore {
    package struct MessageTurn: Codable, Hashable, Sendable {
        package let message: String
        package let session: String?
        package var turn: String?
        package var issue: String?
        package var additions: [Addition]?

        package struct Addition: Codable, Hashable, Sendable {
            package let message: String
            package let run: String?
            package let author: String?
            package let arrived: String?
            package let confirmed: String?
            var startedBefore: [Int64]?
            var timingUnknown: [Int64]?

            package init(message: String, run: String?, author: String?, arrived: String?, confirmed: String?) {
                self.message = message
                self.run = run
                self.author = author
                self.arrived = arrived
                self.confirmed = confirmed
            }
        }

        package func disclosing(_ shown: Set<Int64>) -> Self {
            var link = self
            link.additions = additions?.map { addition in
                var visible = addition
                visible.startedBefore = addition.startedBefore?.filter(shown.contains)
                visible.timingUnknown = addition.timingUnknown?.filter(shown.contains)
                return visible
            }
            return link
        }

        package init(_ message: String, session: String?) {
            self.message = message
            self.session = session
        }
    }

    @concurrent package nonisolated func recordedCalls(_ query: DetailQuery, messages: [MessageTurn], rows: Bool) async throws
        -> (tally: Tally, items: [Detail], scopeUnchecked: Bool, messages: [MessageTurn], looks: Int) {
        try readRecorded { db in
            var query = query
            if !messages.isEmpty {
                query.messageTurns = messages
            }
            var links = query.messageTurns ?? []
            if !links.isEmpty, query.before == nil, let found = try Self.conditions(query) {
                let sql = "SELECT DISTINCT subject FROM detail WHERE " + found.clauses.joined(separator: " AND ")
                let turns = Set(try String.fetchAll(db, sql: sql, arguments: found.arguments))
                for index in links.indices {
                    if let turn = links[index].turn, !turns.contains(turn) {
                        links[index].issue = "No matching receipts on this part of the record. Effects and outputs unknown."
                    }
                }
            }
            let total = try Self.tally(of: query, in: db)
            var looks = 0
            if query.deskLooks == false {
                var all = query
                all.deskLooks = true
                all.before = nil
                all.by = nil
                looks = try Self.tally(of: all, in: db).count
            }
            let items = rows ? try Self.selectDetails(query, in: db) : []
            if !items.isEmpty, links.contains(where: { $0.additions != nil }) {
                try Self.markAdditions(&links, among: items, in: db)
            }
            return try (total, items, Self.hasUnreadableScope(query, in: db), links, looks)
        }
    }

    private static func markAdditions(_ links: inout [MessageTurn], among items: [Detail], in db: Database) throws {
        let seqs = String(decoding: try JSONEncoder().encode(items.map(\.seq)), as: UTF8.self)
        let calls = try Row.fetchAll(db, sql: """
            WITH page AS (
                SELECT seq, subject, source, at, \(detailConversation) AS room, \(dispatchKey) AS call_id
                FROM detail WHERE seq IN (SELECT value FROM json_each(?)))
            SELECT p.seq, p.subject, p.at, p.room, (
                SELECT min(at) FROM detail WHERE \(beginning) AND subject = p.subject AND source = p.source
                AND \(dispatchKey) = p.call_id AND \(detailConversation) = p.room
            ) AS started FROM page p ORDER BY p.seq
            """, arguments: [seqs])
        for index in links.indices {
            guard var additions = links[index].additions, let turn = links[index].turn else { continue }
            let same = calls.filter { $0["subject"] as String == turn && ($0["room"] as String?) == links[index].session }
            for i in additions.indices {
                let confirmed = NativeTimestampFormat.parseTrimmedISO8601FractionalFirst(additions[i].confirmed)
                let mark = (confirmed ?? NativeTimestampFormat.parseTrimmedISO8601FractionalFirst(additions[i].arrived))?.timeIntervalSince1970
                var before: [Int64] = [], unknown: [Int64] = []
                for call in same {
                    let started: Double? = call["started"]
                    let at = started ?? (call["at"] as Double)
                    if let mark, at < mark { before.append(call["seq"]) }
                    else if confirmed == nil || started == nil || (mark.map { at - $0 < 0.001 } ?? true) {
                        unknown.append(call["seq"])
                    }
                }
                additions[i].startedBefore = before.isEmpty ? nil : before
                additions[i].timingUnknown = unknown.isEmpty ? nil : unknown
            }
            links[index].additions = additions
        }
    }
}
