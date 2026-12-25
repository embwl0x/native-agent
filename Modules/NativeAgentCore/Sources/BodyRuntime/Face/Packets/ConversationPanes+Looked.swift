import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ConversationPanes+Looked.swift` | What a drawing of a pane was, told by fingerprint and holding none of its data (`Looked`: its title and line, each section after its binds, and each source refused with its reason), and in words and fields what a later drawing does differently from it |

extension ConversationPanes {
    struct Looked: Sendable, Equatable {
        let head: String
        let sections: [String: String]
        let refused: [String: String]

        func differs(from looked: Looked) -> (words: [String], draws: PaneEntry.Draws) {
            let moved = sections.filter { name, print in looked.sections[name].map { $0 != print } == true }.keys.sorted()
            let new = sections.keys.filter { looked.sections[$0] == nil }.sorted(), gone = looked.sections.keys.filter { sections[$0] == nil }.sorted()
            let shut = refused.filter { looked.refused[$0.key] == nil }, opened = looked.refused.keys.filter { refused[$0] == nil }.sorted()
            let named = { (ids: [String]) in ids.joined(separator: ", ") }
            let words = [
                head == looked.head ? "" : "its title or line reads differently",
                moved.isEmpty ? "" : "drawn with other values: " + named(moved),
                new.isEmpty ? "" : "new: " + named(new),
                gone.isEmpty ? "" : "gone: " + named(gone),
                shut.isEmpty ? "" : "no longer shown: " + shut.sorted { $0.key < $1.key }.map { $0.key + " (" + $0.value + ")" }.joined(separator: ", "),
                opened.isEmpty ? "" : "shown now where it was refused: " + named(opened),
            ].filter { !$0.isEmpty }
            return (words, .init(moved: moved, new: new, gone: gone, refused: Dictionary(uniqueKeysWithValues: shut.map { ($0.key, $0.value) }),
                                 admitted: opened, head: head != looked.head))
        }
    }

    static func looked(_ pane: Pane) -> Looked? {
        guard let face = try? PartFace.decode(pane.packet.objectValue?["face"] ?? .null),
              let keys = try? PartFace.Keys(packet: keyed(pane.packet, action: setter)),
              let bound = try? face.bound(to: keys, levers: []).binding(reads: pane.faceReads) else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let sections = bound.sections.map { section in (section.id, (try? encoder.encode(section)).map(SHA256Hex.of) ?? "") }
        return Looked(head: SHA256Hex.of(Data((pane.title + "\n" + (bound.line ?? "") + (bound.tone.map { "\n" + $0.rawValue } ?? "")).utf8)), sections: Dictionary(sections) { $1 },
                      refused: (pane.published?.drawnSources ?? [:]).compactMapValues(\.refused))
    }
}
