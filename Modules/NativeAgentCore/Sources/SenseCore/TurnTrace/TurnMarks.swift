import Foundation
import GRDB
import PersistenceCore
// Blueprint: | `TurnMarks.swift` | What today's and yesterday's turns leave standing, asked of the record by column: when, what kind, where from and each model call's measure |

struct TurnMarks: Identifiable, Sendable {
    enum Count: Sendable { case absent, damaged, of(Int64) }
    enum Measure: Sendable { case none, call(tokens: Count, ttftMs: Count) }
    struct Mark: Sendable {
        let at: Date
        let kind: TurnSummaryComputer.Kind
        let measure: Measure
    }

    let id: String
    private(set) var marks: [Mark] = []
    private(set) var surface: String?
    private(set) var sessionId: String?
    var startedAt: Date { marks.first?.at ?? .distantPast }
    var lastAt: Date { marks.last?.at ?? .distantPast }

    private init(id: String) { self.id = id }

    static func read(from: Date, after last: Int64?, into turns: [Self], in db: Database) throws -> (turns: [Self], lastSeq: Int64?) {
        func measured(_ field: String) -> String {
            "CASE WHEN kind = 'llm.call' AND json_valid(row, 5) THEN row -> '$.payload.\(field)' END"
        }
        var arguments: StatementArguments = [TurnTracePersistLane.source, from.timeIntervalSince1970]
        if let last { arguments += [last] }
        let rows = try Row.fetchCursor(db, sql: """
            SELECT seq, subject, at, kind, CASE WHEN kind = 'llm.call' THEN json_valid(row, 5) END AS readable, \(measured("inputTokens")) AS input,
                \(measured("outputTokens")) AS output, \(measured("ttftMs")) AS ttft
            FROM detail WHERE source = ? AND at >= ? AND subject <> ''\(last == nil ? "" : " AND seq > ?")
            """, arguments: arguments)
        var fresh: [String: [Mark]] = [:], lastSeq = last
        while let row = try rows.next() {
            let seq: Int64 = try row.decode(forColumn: "seq"), turn: String = try row.decode(forColumn: "subject")
            let at: Double = try row.decode(forColumn: "at"), kind: String = try row.decode(forColumn: "kind")
            let input: String? = try row.decode(forColumn: "input"), output: String? = try row.decode(forColumn: "output")
            let ttft: String? = try row.decode(forColumn: "ttft"), readable: Bool? = try row.decode(forColumn: "readable")
            let measure: Measure = switch readable {
            case nil: .none
            case false?: .call(tokens: .damaged, ttftMs: .damaged)
            case true?: .call(tokens: sum(count(input), count(output)), ttftMs: count(ttft))
            }
            fresh[turn, default: []].append(Mark(at: Date(timeIntervalSince1970: at), kind: .init(kind), measure: measure))
            lastSeq = max(lastSeq ?? 0, seq)
        }
        var next = turns.map { turn in
            var turn = turn
            turn.take(fresh.removeValue(forKey: turn.id) ?? [])
            return turn.within { $0 >= from }
        }
        next += fresh.map { id, marks in
            var turn = Self(id: id)
            turn.take(marks)
            return turn
        }
        next.removeAll(where: \.marks.isEmpty)
        try name(&next, from: from, in: db)
        return (next.sorted { $0.startedAt == $1.startedAt ? $0.id > $1.id : $0.startedAt > $1.startedAt }, lastSeq)
    }

    static func settled(_ turns: [Self], by now: Date) -> [Self] {
        guard turns.contains(where: { $0.lastAt > now }) else { return turns }
        return turns.map { $0.within { $0 <= now } }.filter { !$0.marks.isEmpty }
    }

    private static func name(_ turns: inout [Self], from: Date, in db: Database) throws {
        func first(_ field: String) -> String {
            """
            (SELECT row ->> '$.\(field)' FROM detail WHERE subject = turn.value AND source = ? AND at >= ?
                AND CASE WHEN json_valid(row, 5) THEN json_type(row, '$.\(field)') END = 'text' ORDER BY seq LIMIT 1)
            """
        }
        let ids = turns.filter { $0.surface == nil || $0.sessionId == nil }.map(\.id)
        guard !ids.isEmpty else { return }
        let scope: StatementArguments = [TurnTracePersistLane.source, from.timeIntervalSince1970]
        let named = try Row.fetchAll(db, sql: """
            SELECT turn.value AS id, \(first("surface")) AS surface, \(first("sessionId")) AS session FROM json_each(?) AS turn
            """, arguments: scope + scope + [String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)])
        var known: [String: (surface: String?, session: String?)] = [:]
        for row in named {
            let id: String = try row.decode(forColumn: "id")
            let surface: String? = try row.decode(forColumn: "surface"), session: String? = try row.decode(forColumn: "session")
            known[id] = (surface: surface, session: session)
        }
        for index in turns.indices {
            guard let found = known[turns[index].id] else { continue }
            turns[index].surface = turns[index].surface ?? found.surface
            turns[index].sessionId = turns[index].sessionId ?? found.session
        }
    }

    private mutating func take(_ fresh: [Mark]) {
        guard !fresh.isEmpty else { return }
        marks.append(contentsOf: fresh)
        marks.sort { $0.at < $1.at }
    }

    private func within(_ holds: (Date) -> Bool) -> Self {
        guard !marks.allSatisfy({ holds($0.at) }) else { return self }
        var turn = self
        turn.marks.removeAll { !holds($0.at) }
        return turn
    }

    private static func count(_ json: String?) -> Count {
        guard let json, json != "null" else { return .absent }
        guard let count = Int64(json), count >= 0 else { return .damaged }
        return .of(count)
    }

    private static func sum(_ left: Count, _ right: Count) -> Count {
        switch (left, right) {
        case (.damaged, _), (_, .damaged): return .damaged
        case (.absent, let one), (let one, .absent): return one
        case (.of(let left), .of(let right)):
            let sum = left.addingReportingOverflow(right)
            return sum.overflow ? .damaged : .of(sum.partialValue)
        }
    }
}
