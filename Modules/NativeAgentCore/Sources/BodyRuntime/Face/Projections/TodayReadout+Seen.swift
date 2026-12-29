import Foundation
import NativeAgentShared
import SenseCore
// Blueprint: | `TodayReadout+Seen.swift` | Only the matter shown in each seen row, an agent's ending or a finished piece leaves the news. A row that changed since it was seen stays |

extension TodayReadout {
    func sawChanges(_ receipts: [String: Date]) async throws {
        guard let engine, let news = await engine.pages.snapshots["today"]?.drawnFace?.news else {
            throw PartCallError(code: "today_unavailable", message: "I couldn't check the changes you saw on your phone.")
        }
        let seen = news.flatMap(\.allRows).compactMap { row -> (PartFace.Row, Date)? in
            guard let key = row.todayReceipt, let at = receipts[key] else { return nil }
            return (row, at)
        }
        try await record(seen, notes: ForPerson.at(engine.dataRoot))
    }

    public func saw(_ rows: [PartFace.Row]) async throws {
        guard let engine, let standing = await engine.pages.snapshots["today"]?.drawnFace?.news.flatMap(\.allRows) else { return }
        let seen = rows.filter { standing.contains($0) }.map { ($0, Date()) }
        try await record(seen, notes: ForPerson.at(engine.dataRoot))
    }

    private func record(_ seen: [(PartFace.Row, Date)], notes: ForPerson) async throws {
        let shown = seen.map { row, at in (row, at, shownPiece(row.id), endingNotes[row.id], told[row.id]) }
        var failure: (any Error)?
        for (row, at, piece, ending, id) in shown {
            do {
                if let piece {
                    try await notes.sawPiece(piece, at: at)
                } else if let ending {
                    try await notes.file(ending, doors: [], notice: .inbox)
                    try await notes.sawChange(ending.id, at: at)
                    changed(.feed(.endings))
                } else if let id {
                    if row.isTodayChange { try await notes.sawChange(id, at: at) }
                    else { try await notes.know(id, by: .seen, at: at) }
                }
            } catch { failure = error }
        }
        if let failure { throw failure }
    }
}
