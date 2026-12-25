import Foundation
import NativeAgentShared
import SenseCore
// Blueprint: | `TodayReadout+Seen.swift` | What the user saw on the card or a finished piece shown in Today leaves the news: the matters behind each row they saw, and an agent's ending; a row that has changed since they saw it stays |

extension TodayReadout {
    func sawPiece(_ key: String, at moment: Date) async throws {
        guard let engine, let piece = shownPiece(key) else { return }
        try await ForPerson.at(engine.dataRoot).sawPiece(piece, at: moment)
    }

    public func saw(_ rows: [PartFace.Row]) async throws {
        guard let engine, let standing = await engine.pages.snapshots["today"]?.drawnFace?.news.flatMap(\.allRows) else { return }
        let seen = rows.filter { standing.contains($0) }.map(\.id), matters = seen.flatMap { told[$0] ?? [] }
        let endings = seen.filter { $0.hasPrefix("ending:") }
        if !endings.isEmpty {
            seenEndings.formUnion(endings)
            changed(.feed(.endings))
        }
        for key in seen where key.hasPrefix(KnownWord.piecePrefix) { try await sawPiece(key, at: Date()) }
        for id in matters { try await ForPerson.at(engine.dataRoot).know(id, by: .seen) }
    }
}
