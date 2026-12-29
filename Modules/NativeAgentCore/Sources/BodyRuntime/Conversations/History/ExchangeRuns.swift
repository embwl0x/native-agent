import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ExchangeRuns.swift` | Bind each room's saved rows to their exchange, following delivered additions and replacements |

struct ExchangeRuns: Sendable {
    private var rooms: [String?: ExchangeLineage] = [:]

    init(_ rows: some Sequence<HistoryChatMessage>) {
        for row in rows where row.role == "assistant" || row.role == "user" {
            guard row.row.savedSession == nil || row.row.savedSession == row.session,
                  let run = SessionStrand.run(row), !row.row.line.isWorkCopy else { continue }
            rooms[row.session, default: ExchangeLineage()].admit(run: run, role: row.role, metadata: row.facts)
        }
    }

    func of(_ run: String, in session: String?) -> String {
        rooms[session]?.exchange(run) ?? run
    }

    func exchange(_ row: HistoryChatMessage) -> String? {
        SessionStrand.run(row).map { of($0, in: row.session) }
    }

    func turn(_ row: HistoryChatMessage) -> String? {
        guard let run = SessionStrand.run(row), !row.row.line.isWorkCopy,
              row.row.savedSession != nil, row.row.savedSession == row.session else { return nil }
        return rooms[row.session]?.turn(run: run, role: row.role, metadata: row.facts)
    }
}

extension ExchangeRuns {
    struct Retry {
        let answer: Int
        let questions: [Int]
    }

    struct Row {
        let role: String
        let run: String?
        let facts: [String: JSONValue]

        init(role: String, run: String?, facts: [String: JSONValue]) {
            self.role = role
            self.run = run
            self.facts = facts
        }

        init(_ row: HistoryChatMessage, in session: String) {
            let here = row.row.savedSession == nil || row.row.savedSession == session
            self.init(role: row.role, run: here && !row.row.line.isWorkCopy ? SessionStrand.run(row) : nil, facts: row.facts)
        }
    }

    static func retry(count: Int, row: (Int) -> Row?) -> Retry? {
        var lineage = ExchangeLineage()
        var answer: Int?
        var exchange: String?
        var questions: [Int] = []
        for index in (0..<count).reversed() {
            guard let entry = row(index), entry.role == "assistant" || entry.role == "user" else { continue }
            guard let run = entry.run, !run.isEmpty, entry.facts["awaitingConsumption"] != .bool(true) else { return nil }
            lineage.admit(run: run, role: entry.role, metadata: entry.facts)
            if answer == nil {
                guard entry.role == "assistant" else { return nil }
                answer = index
                exchange = lineage.exchange(run)
                continue
            }
            guard lineage.exchange(run) == exchange else { return nil }
            if entry.role == "assistant", questions.isEmpty { continue }
            guard entry.role == "user" else { return nil }
            questions.append(index)
            let receipt = ExchangeLineage.Receipt(entry.facts)
            if entry.facts[ExchangeLineage.Receipt.key] != nil, receipt == nil { return nil }
            if run == exchange {
                guard let answer, receipt == nil || receipt?.run == run else { return nil }
                return Retry(answer: answer, questions: questions.reversed())
            }
            guard receipt != nil else { return nil }
        }
        return nil
    }

    static func retry(_ rows: [HistoryChatMessage], in session: String, through count: Int? = nil) -> Retry? {
        retry(count: count ?? rows.count) { Row(rows[$0], in: session) }
    }
}
