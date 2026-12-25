import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `MakeStudio+SaidWords.swift` | What the user said of a piece, with its words: a message sent with a version, an area or a moment held, in Make or in the conversation, leaves its pointer on the piece, and the words are read back from the conversation each time they are asked for, so one deleted there is gone here too; the files a version was made by, to read; and the tries a piece of work keeps that were never shown |

extension MakeStudio {
    public struct Told: Sendable {
        public let said: Said
        public let words: String

        var line: String { said.place + ": \u{201C}" + words + "\u{201D}" }
    }

    private static let toldShown = 12
    private static let toldLimit = 400
    private static let fileLimit = 40_000

    @concurrent func said(_ held: InHand, message: String, in conversation: String, at: String) async {
        do {
            guard let piece = held.madePiece, let version = Int(piece.version) else { return }
            try say(Said(version: version, spot: held.spot, conversation: conversation, message: message, at: at), of: piece.reference)
        } catch { nativeLog("What the user said of a piece in Make was not kept on it: %@", error.localizedDescription) }
    }

    @concurrent public func told(_ meta: Meta, on version: Int? = nil) async -> [Told] {
        let transcripts = NativeAgentEngine.forRoot(dataRoot).transcripts
        var told: [Told] = []
        for said in (meta.said ?? []).filter({ version == nil || $0.version == version }).suffix(Self.toldShown) {
            do {
                guard let words = try await transcripts.laidRow(said.message, in: said.conversation)?.row.searchedWords.trimmedNonEmpty else { continue }
                let safe = ChatSecretRedactor.redactText(words)
                told.append(Told(said: said, words: safe.count > Self.toldLimit ? String(safe.prefix(Self.toldLimit)) + "\u{2026}" : safe))
            } catch { nativeLog("What the user said of a piece in Make could not be read: %@", error.localizedDescription) }
        }
        return told
    }

    func filmsTold() async -> [Film] {
        var films = self.films()
        for index in films.indices {
            if let meta = films[index].unanswered, let told = await self.told(meta).last { films[index].last = told.line }
        }
        return films
    }

    public func madeBy(_ version: Version, of ref: String) -> [String: String] {
        Dictionary((version.kept ?? []).map { kept in
            let text: String
            do {
                let words = try String(contentsOf: file(of: kept, ref, version), encoding: .utf8)
                text = words.count > Self.fileLimit ? String(words.prefix(Self.fileLimit)) + "\u{2026}" : words
            } catch { text = "It could not be read: " + error.localizedDescription }
            return (NativeAppSecretRedactor.redactText(kept.name), NativeAppSecretRedactor.redactText(text))
        }) { first, _ in first }
    }

    func unshown(of item: String) throws -> [String] {
        try (shelfRefs() ?? []).compactMap { ref in
            guard let meta = try? readMeta(ref), meta.versions.isEmpty, meta.reason?.item == item, let last = meta.takes?.last else { return nil }
            return "piece:\(ref)@\(last.n)"
        }
    }
}
