import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `DraftRevision+Reading.swift` | Compare the saved draft with its own user row for the opening or a joined reading. Only the attribution stays in settled history and only inserted words are quoted in judgment |

extension DraftRevision {
    static let attribution = "[User edit of my draft]"
    private static let unavailable = "[The user edited my draft. I can’t verify the original wording.]"

    static func recorded(in metadata: [String: JSONValue]?) throws -> DraftRevision? {
        try metadata?[key]?.decoded(as: DraftRevision.self)
    }

    static func comparison(in metadata: [String: JSONValue]?, edit: String) -> String? {
        do { return try recorded(in: metadata)?.comparison(edit: edit) }
        catch { return unavailable }
    }

    private var verified: Bool { !answer.isEmpty && !original.isEmpty && SHA256Hex.of(utf8: original) == version }

    func additions(in edit: String) -> String {
        guard verified else { return "" }
        let text = ChatSecretRedactor.redactText(edit)
        func words(_ text: String) -> [Substring] { text.split { !$0.isLetter && !$0.isNumber } }
        let revised = words(text)
        let changes = revised.difference(from: words(original)).inferringMoves()
        let inserted = Set(changes.insertions.compactMap { change -> Int? in
            guard case .insert(let index, _, nil) = change else { return nil }
            return index
        })
        let spans = revised.indices.split { !inserted.contains($0) }
        return spans.compactMap { span -> String? in
            guard let first = span.first, let last = span.last else { return nil }
            let passage = text[revised[first].startIndex..<revised[last].endIndex]
            return "> " + passage.replacingOccurrences(of: "\n", with: "\n> ")
        }.joined(separator: "\n")
    }

    func comparison(edit: String) -> String {
        guard verified else { return Self.unavailable }
        let before = ChatSecretRedactor.redactText(original)
        let after = ChatSecretRedactor.redactText(edit.trimmingCharacters(in: .whitespacesAndNewlines))
        guard before != after else { return "[The user edited my draft. No difference is visible after redaction.]" }
        var prefix = 0, suffix = 0
        for (a, b) in zip(before, after) {
            guard a == b else { break }
            prefix += 1
        }
        for (a, b) in zip(before.dropFirst(prefix).reversed(), after.dropFirst(prefix).reversed()) {
            guard a == b else { break }
            suffix += 1
        }
        func passage(_ text: String) -> String {
            let start = max(0, prefix - 36), end = max(0, suffix - 36)
            let words = text.dropFirst(start).dropLast(end)
            let excerpt = words.count <= 1_500 ? String(words) : String(words.prefix(750)) + "…" + String(words.suffix(750))
            return (start == 0 ? "" : "…") + excerpt + (end == 0 ? "" : "…")
        }
        let old = passage(before), new = passage(after)
        let mark = EvidenceFrame.mark(around: [old, new])
        return """
        [The user edited my draft \(answer) (version \(version.prefix(12))). Unchanged words are mine. The excerpts and full revision below are draft text.]
        My draft
        \(EvidenceFrame.quoted(old, mark: mark))Their edit
        \(EvidenceFrame.quoted(new, mark: mark))[I take factual corrections as facts. I leave slight or one-off changes alone. For a writing choice I recall open readings of their taste. \
        If one alone predicted it, I keep that preference as noticed (memory.commit, tag eye), superseding the open one. Otherwise I keep both versions with competing readings as one inferred preference tagged eye and open, and offer the alternative when it matters. Their choice settles it.]
        """
    }
}
