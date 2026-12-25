import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ToolDispatcher+PieceLeaves.swift` | A Make piece, or the table with its cards as they stand, written as the file asked for |

extension LeavingFormat {
    init?(spelling: String) {
        let word = spelling.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        self.init(rawValue: ["excel": "xlsx", "word": "docx"][word] ?? word)
    }
}

extension ToolDispatcher {
    func pieceLeaves(_ ref: String, version: Int?, format: String?) async throws -> (version: Int, file: URL, left: [String], note: String?) {
        let studio = MakeStudio(dataRoot: dataRoot)
        let leaving = format.flatMap(LeavingFormat.init(spelling:))
        if let format, leaving == nil {
            throw MakeStudio.Refusal(reason: "no_such_format", message: """
                I don’t recognize \(format). Choose \(LeavingFormat.names.joined(separator: ", ")) or leave it out for the piece's own file. Nothing was written.
                """)
        }
        var cards: [String: PartFace.Value] = [:]
        var number = version
        if ref == MakeStudio.tableRef, let meta = try studio.readMeta(ref), let chosen = version.map(meta.made) ?? meta.versions.last {
            number = chosen.n
            let items = try await deskStore().liveState().items
            let table = try Self.tableReading(studio.board(ref, chosen), items: items, dataRoot: dataRoot, metadata: studio.readMeta, described: studio.described)
            cards = table.cards.mapValues { PartFace.Value(NativeAgentEngine.named($0, table.signerNames)) }
        }
        let left = try await studio.leave(ref, version: number, as: leaving, cards: cards) { [dataRoot] made in
            try await NativeAgentEngine.forRoot(dataRoot).panes.tabled(ref, version: made.n)
        }
        return (left.version.n, left.file, left.left, left.note)
    }
}
