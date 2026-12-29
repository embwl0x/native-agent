// Blueprint: | `ReplyReading.swift` | Where the user reached in one conversation, by saved answer, joined to the rows in their own order from a bookmark or the first recorded reply. A live or missing row ends the stretch. |

public struct ReplyReading: Codable, Sendable, Equatable {
    public enum State: Int, Codable, Sendable { case waiting, entered, finished }
    public var replies: [String: State] = [:]

    public init() {}

    public struct Place: Sendable, Equatable {
        public var through: String?
        public var first: String?
    }

    public func waiting<Rows: Collection>(in rows: Rows, live: String?) -> Rows.Element? where Rows.Element: TranscriptRow {
        rows.first { row in
            row.role == "assistant" && row.id != live && row.metadata?.partial != true && replies[row.id] == .waiting
        }
    }

    public func place<Rows: Collection>(in rows: Rows, after bookmark: String? = nil, live: String? = nil,
                                        gapAfter: String? = nil) -> Place where Rows.Element: TranscriptRow {
        var place = Place(through: bookmark)
        var started = bookmark == nil
        for row in rows {
            if !started {
                if row.role == "assistant", let state = replies[row.id], state != .finished {
                    place.through = nil
                    place.first = row.id
                    return place
                }
                if row.id == bookmark { started = true }
                continue
            }
            guard row.id != live, !row.id.isEmpty, row.metadata?.awaitingConsumption != true,
                  row.metadata?.partial != true, row.metadata?.terminalState != "waiting" else { break }
            if row.role == "system" && !TranscriptGrouping.inRun(row) { break }
            if row.role == "assistant" {
                switch replies[row.id] {
                case .finished: place.through = row.id
                case nil: break
                case .waiting, .entered:
                    place.first = row.id
                    return place
                }
            }
            if row.id == gapAfter { break }
        }
        return place
    }
}
