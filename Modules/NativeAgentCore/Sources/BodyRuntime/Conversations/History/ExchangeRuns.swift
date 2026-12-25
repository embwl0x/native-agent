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
