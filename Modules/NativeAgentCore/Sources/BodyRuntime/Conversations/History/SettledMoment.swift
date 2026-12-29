import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `SettledMoment.swift` | An ask settles with its saved answer. Only work without a question can settle at the next opening. Replacements share their exchange, copies supply none. Each moment keeps its rows, dates and provenance and folds work into one line |

struct SettledMoment: Sendable {
    static let workKind = "settled_work"
    static let momentKind = "settled_moment"
    private static let prefix = "moment:"
    private static let askedWords = 400
    private static let wokenWords = 160
    private static let closingWords = 600

    struct Basis: Equatable, Sendable {
        let index: Int
        let marks: [UInt64]
        let dates: [Date]
        let next: UInt64?
        let nextDate: Date?
    }

    let basis: Basis
    let run: String
    let runs: Set<String>
    let index: Int
    let rows: [HistoryChatMessage]
    let closing: Bool?
    var answered: Bool { closing == true }
    let settled: Date?
    let opened: Date
    let at: Date
    let place: Int?
    let provenance: MomentProvenance

    static func messageID(run: String) -> String { prefix + run }
    static func run(inMessageID id: String) -> String? { id.hasPrefix(prefix) ? String(id.dropFirst(prefix.count)) : nil }

    static func dates(of rows: [HistoryChatMessage]) -> [Date] {
        var at = rows.lazy.compactMap(\.recordedDate).first ?? .distantPast
        return rows.map { row in
            at = row.recordedDate ?? at
            return at
        }
    }

    static func all(in rows: [HistoryChatMessage], exchanges: ExchangeRuns, after held: [SettledMoment]) throws -> [SettledMoment] {
        let dates = Self.dates(of: rows)
        var first = [String?](repeating: nil, count: rows.count)
        var indices: [String: [Int]] = [:], following: [String: Int] = [:]
        var nearest: (run: String?, index: Int)?, other: Int?
        for index in rows.indices.reversed() {
            let row = rows[index], run = exchanges.exchange(row)
            if let run, !row.replayShape.isInlineCardPlaceholder {
                if let later = indices[run]?.last {
                    first[later] = nil
                } else {
                    following[run] = nearest?.run == run ? other : nearest?.index
                }
                first[index] = run
                indices[run, default: []].append(index)
            }
            if row.replayShape.role == "user" {
                if nearest?.run != run { other = nearest?.index }
                nearest = (run, index)
            }
        }
        let known = Dictionary(held.map { ($0.run, $0) }) { first, _ in first }
        return try first.compactMap { run in
            guard let run, let group = indices[run] else { return nil }
            let all = group.reversed()
            guard all.allSatisfy({ ["user", "assistant", "tool", "runtime"].contains(rows[$0].replayShape.role) }),
                  let start = all.first(where: { rows[$0].replayShape.role == "user" }) ?? all.first else { return nil }
            let next = following[run]
            let basis = Basis(index: start, marks: all.map { rows[$0].mark }, dates: all.map { dates[$0] },
                              next: next.map { rows[$0].mark }, nextDate: next.map { dates[$0] })
            if let same = known[run], same.basis == basis { return same }
            let held = all.drop { $0 < start }
            let answer = try Self.answer(in: held.map { rows[$0] })
            let said = answer.map { held.prefix($0.count) } ?? held.prefix(held.count)
            let boundary = rows[start].replayShape.role == "user" ? nil : next
            guard let over = answer == nil ? boundary : said.last else { return nil }
            let moment = said.map { rows[$0] }
            var runs: Set<String> = [run]
            for index in all {
                if let original = SessionStrand.run(rows[index]) { runs.insert(original) }
            }
            return SettledMoment(basis: basis, run: run, runs: runs, index: start, rows: moment, closing: answer?.whole,
                                 settled: rows[over].recordedDate, opened: dates[start], at: next.map { min(dates[over], dates[$0]) } ?? dates[over],
                                 place: rows[over].row.place, provenance: MomentProvenance(moment))
        }
    }

    private static func isAnswer(_ row: HistoryChatMessage) -> Bool {
        let shape = row.replayShape
        return shape.role == "assistant" && !shape.isTool && !shape.isInlineCardPlaceholder
    }

    static func answer(in rows: [HistoryChatMessage]) throws -> (count: Int, whole: Bool)? {
        for index in rows.indices.reversed() where isAnswer(rows[index]) {
            guard let shown = try SessionHistoryPromptRenderer.renderable(rows[index]) else { continue }
            return (index + 1, shown.incompleteReplyLabel == nil)
        }
        return nil
    }

    static func work(_ row: HistoryChatMessage) throws -> ChatTranscriptEvidenceRendering.Work {
        try row.row.worked {
            let metadata = try row.passing()?.objectValue?["metadata"]?.objectValue
            return ChatTranscriptEvidenceRendering.Work(content: row.content, metadata: metadata)
        }
    }

    struct Room: Sendable {
        let rows: [HistoryChatMessage]
        let exchanges: ExchangeRuns
        let runs: Set<String>

        func addressed(_ address: String?, in session: String) -> Room {
            guard let address else { return self }
            func label(_ row: HistoryChatMessage) -> HistoryChatMessage {
                row.session == session ? row.addressed(address) : row
            }
            return Room(rows: rows.map(label), exchanges: exchanges, runs: runs)
        }
    }

    private struct Exchange: Hashable {
        let session: String?
        let run: String
    }

    static func room(_ rows: [HistoryChatMessage], settled: Bool = false) throws -> Room {
        let exchanges = ExchangeRuns(rows)
        var runs: Set<String> = [], groups: [Exchange: [Int]] = [:]
        for (index, row) in rows.enumerated() {
            let key = SessionStrand.run(row).map { original in
                let run = exchanges.of(original, in: row.session)
                return Exchange(session: row.session, run: run)
            }
            if let key { groups[key, default: []].append(index) }
        }
        var lines: [Int: HistoryChatMessage] = [:], gone: Set<Int> = []
        for (key, indices) in groups {
            if indices.contains(where: { isAnswer(rows[$0]) }) {
                runs.insert(key.run)
                for index in indices {
                    if let original = SessionStrand.run(rows[index]) { runs.insert(original) }
                }
            }
            guard indices.contains(where: { rows[$0].replayShape.isInvocation }) else { continue }
            var end = indices.count
            if !settled {
                if let answer = try Self.answer(in: indices.map { rows[$0] }) {
                    guard answer.whole else { continue }
                    end = answer.count
                } else if indices.contains(where: { rows[$0].replayShape.role == "user" }) { continue }
            }
            let calls = indices.prefix(end).filter { rows[$0].replayShape.isInvocation }
            guard let first = calls.first else { continue }
            let work = calls.map { rows[$0] }
            let last = rows[indices[end - 1]]
            guard let line = try workLine(work, of: key.run, closing: isAnswer(last) ? last : nil) else { continue }
            lines[first] = rows[first].address.map { line.addressed($0) } ?? line
            gone.formUnion(calls)
        }
        let folded = gone.isEmpty ? rows : rows.indices.compactMap { lines[$0] ?? (gone.contains($0) ? nil : rows[$0]) }
        return Room(rows: folded, exchanges: exchanges, runs: runs)
    }

    private static func workLine(_ calls: [HistoryChatMessage], of run: String, closing: HistoryChatMessage?) throws -> HistoryChatMessage? {
        guard let first = calls.first else { return nil }
        return try first.row.settled(as: workKind, from: calls + [closing].compactMap { $0 }) {
            let work = try ChatTranscriptEvidenceRendering.Work(calls.map(Self.work), closing: closing?.content)
            return standing("[Earlier work] " + (work.settled ?? "Call result unavailable"), as: workKind, of: run, for: first, at: first.timestamp)
        }
    }

    func line(who: String, words: Bool, names: [String: String]) throws -> HistoryChatMessage? {
        guard let last = rows.last else { return nil }
        return try last.row.settled(as: [Self.momentKind, who, words ? "words" : ""].joined(separator: "\u{1F}"), from: rows) {
            let thought = provenance.askers.allSatisfy { $0 == .itself } && last.session == Attention.stream
            let calls = try rows.filter(\.replayShape.isInvocation).map(Self.work)
            let work = ChatTranscriptEvidenceRendering.Work(calls, closing: words && answered ? last.content : nil)
            let asked = words ? try spoken("user", names: names, limit: thought ? Self.wokenWords : Self.askedWords) : nil
            let closing = words ? try spoken("assistant", names: names, limit: Self.closingWords) : nil
            guard closing != nil || !work.leftNothing || !thought && (asked != nil || !words) else { return nil }
            let done = words ? work.settled : work.counts
            let parts = [
                asked.map { (thought ? "it opened with " : "asked ") + "“" + $0 + "”" },
                closing.map { (answered ? "I said “" : "I had got as far as “") + $0 + "”" },
                answered || closing != nil ? nil : "it ended without my closing words",
                done,
            ].compactMap { $0 }
            let settledAt = settled.map(NativeTimestampFormat.fractionalZulu) ?? last.timestamp
            return Self.standing("[Elsewhere] " + who + (parts.isEmpty ? "" : ": " + parts.joined(separator: "; ")),
                                 as: Self.momentKind, of: run, for: last, at: settledAt)
        }
    }

    private func spoken(_ role: String, names: [String: String], limit: Int) throws -> String? {
        let said = try rows.filter { $0.replayShape.role == role && !$0.replayShape.isTool }.compactMap { row -> String? in
            guard let shown = try SessionHistoryPromptRenderer.renderable(row, names: names) else { return nil }
            return role == "user" ? PeerTurnEffectPolicy.contactMessage(in: shown.content) ?? shown.content : shown.content
        }
        guard let words = role == "user" ? said.joined(separator: " ").trimmedNonEmpty : said.last?.trimmedNonEmpty else { return nil }
        return SessionHistoryPromptRenderer.cap(SessionHistoryPromptRenderer.normalize(words), limit)
    }

    private static func standing(_ line: String, as kind: String, of run: String, for row: HistoryChatMessage, at timestamp: String) -> HistoryChatMessage {
        var fields: [String: JSONValue] = ["id": .string(messageID(run: run)), "runId": .string(run), "metadata": .object(["kind": .string(kind)])]
        if let session = row.session { fields["sessionId"] = .string(session) }
        return HistoryChatMessage(role: "tool", content: line, timestamp: timestamp, extras: .object(fields))
    }
}
