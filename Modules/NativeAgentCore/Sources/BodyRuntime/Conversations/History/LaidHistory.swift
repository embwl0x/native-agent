import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `LaidHistory.swift` | `LaidHistory`: the rows a conversation's turns replay, laid in order with what follows from each: its rendering, the widths before it, where exchanges begin and what was said at the user's doors. A turn's rows are laid on the ones that stood before them, so only what differs is laid anew. It is made at the first key or by the first turn |

struct LaidHistory: Sendable {
    let names: [String: String]
    private(set) var speech = Speech()
    private(set) var rows: [HistoryChatMessage] = []
    private(set) var rendered: [SessionHistoryPromptRenderer.Renderable] = []
    private(set) var widths = [0]
    private(set) var starts = ExchangeStarts()
    private(set) var heldBytes = 0

    init(names: [String: String]) {
        self.names = names
    }

    init(_ rows: [HistoryChatMessage], names: [String: String], after held: LaidHistory? = nil) throws {
        let held = held?.names == names ? held : nil
        let same = zip(held?.rows ?? [], rows).prefix { $0.sameReading(as: $1) }.count
        if let held, same == held.rows.count {
            self = held
            try admit(rows[same...])
            return
        }
        self.init(names: names)
        try admit(rows[...])
    }

    func holds(_ rows: [HistoryChatMessage], names: [String: String]) -> Bool {
        rows.count == self.rows.count && names == self.names && zip(rows, self.rows).allSatisfy { $0.sameReading(as: $1) }
    }

    mutating func settle() {
        heldBytes = TranscriptFile.heldBytes + (widths.last ?? 0) + speech.heldBytes
    }

    private mutating func admit(_ fresh: ArraySlice<HistoryChatMessage>) throws {
        let exchanges = ExchangeRuns(fresh)
        for row in fresh {
            rows.append(row)
            let rendering = try SessionHistoryPromptRenderer.renderable(row, names: names)
            speech.admit(row, shown: rendering, among: rendered)
            guard let shown = rendering else { continue }
            rendered.append(shown)
            widths.append(widths[widths.count - 1] + shown.width)
            let run = shown.boundaryRunID.map { exchanges.of($0, in: row.session) }
            starts.admit(shown.isMoment ? ("user", false, run) : (shown.role, shown.isTool, run), in: row.session)
        }
    }
}

enum LaidHistories {
    private static let standing = Standing<LaidHistory>(maximumWeight: 32 * 1024 * 1024) { $0.heldBytes }

    static func letGo(_ session: String, dataRoot: URL) {
        standing.letGo(key(session, dataRoot))
    }

    static func rest(sparing sessions: Set<String>) -> Int {
        standing.rest { sessions.contains(String($0.prefix { $0 != "\u{1F}" })) }
    }

    private static func key(_ session: String, _ dataRoot: URL) -> String { session + "\u{1F}" + dataRoot.standardizedFileURL.path }

    static func now(_ rows: [HistoryChatMessage], in session: String, dataRoot: URL) async throws -> LaidHistory {
        guard !rows.isEmpty else {
            letGo(session, dataRoot: dataRoot)
            return LaidHistory(names: [:])
        }
        let names = SessionHistoryPromptRenderer.names(for: rows, dataRoot: dataRoot)
        let laid = try await standing.now(key(session, dataRoot), isNow: { $0.holds(rows, names: names) }) { held, _ in
            var laid = try LaidHistory(rows, names: names, after: held)
            laid.settle()
            return laid
        }
        return laid.value ?? LaidHistory(names: names)
    }

    static func stand(_ session: String, reader: SessionHistoryReader) async throws -> LaidHistory? {
        guard ConversationsAtRest.mayWarm else { return nil }
        guard let own = try await SessionStrand.transcript(session, reader: reader).value?.replay.messages else { return nil }
        let strand = try SessionStrand.atUsersDoor(session, dataRoot: reader.dataRoot)
        let woven = try await strand?.woven(own: own, current: nil, reader: reader)
        let rows = try woven?.rows ?? SettledMoment.room(own).rows
        return try await now(rows, in: session, dataRoot: reader.dataRoot)
    }
}
