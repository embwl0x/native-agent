import Foundation
import NativeAgentCore
// Blueprint: | `ContextSelector+Closeness.swift` | Which chosen memories stand close to each other, and the item a memory takes: its whole body, the passage that matched, or a short telling under the one it is close to |

extension ContextSelector {
    static func statement(of atom: ContextAtomDraft) -> String {
        guard atom.freshness.startsAt != nil || atom.freshness.expiresAt != nil,
              atom.body.first == "[", let end = atom.body.firstIndex(of: "\n"), atom.body[..<end].last == "]" else { return atom.body }
        return String(atom.body[atom.body.index(after: end)...])
    }

    static func close(_ left: ContextStoredAtom, _ right: ContextStoredAtom, mark: Double?) -> Bool {
        guard let mark, let own = left.draft.embedding, let other = right.draft.embedding,
              own.modelFingerprint == other.modelFingerprint else { return false }
        return VectorMath.cosine(own.values, other.values) >= mark
    }

    func plannedMemory(_ atom: ContextStoredAtom, passage: Int?, closeTo: ContextAtomID?, generationID: Int64,
                       remainingCharacters: Int) -> ContextPacketItem? {
        let statement = Self.statement(of: atom.draft)
        var part: String?
        if let passage, let passages = atom.draft.passages, passages.indices.contains(passage) {
            part = "… " + passages[passage].text + " …"
        } else if closeTo != nil, statement.count > memoryRecallPreviewCap {
            part = MemoryTextClip.sentenceClip(statement, cap: memoryRecallPreviewCap)
        }
        guard let part else {
            var whole = plannedItems(for: SelectionUnit(stableKey: "atom:\(atom.draft.id.rawValue)", atoms: [atom]), generationID: generationID,
                                     remainingCharacters: remainingCharacters)?.first
            whole?.closeTo = closeTo
            return whole
        }
        let text = String(atom.draft.body.dropLast(statement.count)) + part
        guard text.count <= remainingCharacters else { return nil }
        var item = ContextPacketItem(atom: atom, generationID: generationID, text: text, representation: .passage, mandatory: false)
        item.closeTo = closeTo
        return item
    }
}
