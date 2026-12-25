import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `TableRefusals.swift` | `TableRefusals`: the words the user wrote on the table whose write failed, kept for every window that draws it, over the card they were written on, whatever was changed on that card since kept with them, until they are laid, the table is found to hold them or the user lets them go: a move or a colour is never sent with them, a try reads the table's own words first (`next`), and a removal is checked against what the card says there; `TableRefusalsNotice`: each with why it failed, Try again and a way back |

@MainActor @Observable final class TableRefusals {
    static let shared = TableRefusals()

    struct Refused: Identifiable {
        var edit: TableElementEdit
        var opening: String?
        var why: String
        var tried: Set<String>
        var since: [String: PartFace.Value] = [:]
        var trying = false
        var id: String { edit.id }
        var words: String { edit.fields["text"]?.stringValue ?? "" }
        var adds: Bool { edit.fields["type"] != nil }

        func with(_ later: TableElementEdit) -> TableElementEdit {
            TableElementEdit(.put, edit.id, edit.fields.merging(later.fields) { _, new in new })
        }

        func checked(_ asked: TableElementEdit, holdsTask: Bool) -> TableElementEdit {
            let saved = adds || trying ? words : opening
            guard !holdsTask, asked.verb == .remove || asked.opening == words else { return asked }
            return TableElementEdit(asked.verb, asked.id, asked.fields, opening: saved)
        }

        func next(_ asked: TableElementEdit, opening: String?, over saved: String?) -> (edit: TableElementEdit, opening: String?)? {
            if asked.verb == .remove {
                guard let saved else { return nil }
                guard asked.opening != nil, tried.contains(saved) else { return (asked, nil) }
                return (TableElementEdit(.remove, asked.id, opening: saved), nil)
            }
            guard let saved else { return (asked, opening) }
            var fields = adds ? since : asked.fields
            fields["text"] = asked.fields["text"]?.stringValue == saved ? nil : asked.fields["text"]
            guard !fields.isEmpty else { return nil }
            let against = tried.contains(saved) ? saved : opening ?? words
            return (TableElementEdit(.put, asked.id, fields), fields["text"] == nil ? nil : against)
        }
    }

    private(set) var held: [Refused] = []

    func refused(_ id: String) -> Refused? { held.first { $0.id == id } }

    func keep(_ edit: TableElementEdit, opening: String?, why: String) {
        let words = edit.fields["text"]?.stringValue ?? ""
        guard let index = held.firstIndex(where: { $0.id == edit.id }) else {
            return held.append(Refused(edit: edit, opening: opening, why: why, tried: [words]))
        }
        held[index].edit = held[index].with(edit)
        held[index].tried.insert(words)
        (held[index].why, held[index].trying) = (why, false)
    }

    func join(_ later: TableElementEdit) {
        guard let index = held.firstIndex(where: { $0.id == later.id }) else { return }
        held[index].edit = held[index].with(later)
        held[index].since.merge(later.fields) { _, new in new }
    }

    func sends(_ edit: TableElementEdit) {
        guard let index = held.firstIndex(where: { $0.id == edit.id }) else { return }
        held[index].edit = edit
        held[index].trying = true
    }

    func laid(_ words: String, on id: String) {
        guard let index = held.firstIndex(where: { $0.id == id }) else { return }
        guard held[index].words != words else { held.remove(at: index); return }
        held[index].edit = TableElementEdit(.put, id, ["text": .string(held[index].words)])
        (held[index].opening, held[index].since) = (words, [:])
    }

    func letGo(_ id: String) { held.removeAll { $0.id == id } }

    func arrive(_ table: BoardDocument) {
        guard !held.isEmpty else { return }
        held.removeAll { refused in
            refused.since.isEmpty && table.element(refused.id).map { ($0.string("text") ?? "") == refused.words } == true
        }
    }

    func lay(on table: inout BoardDocument, except removed: Set<String>) {
        for refused in held where !removed.contains(refused.id) {
            if let index = table.elements.firstIndex(where: { $0.id == refused.id }) {
                table.elements[index].fields.merge(refused.since.merging(["text": .string(refused.words)]) { _, words in words }) { _, new in new }
            } else if refused.adds {
                table.elements.append(BoardDocument.Element(refused.edit.fields.merging(["id": .string(refused.id)]) { _, id in id }))
            }
        }
    }
}

struct TableRefusalsNotice: View {
    let again: (TableElementEdit) -> Void

    var body: some View {
        ForEach(TableRefusals.shared.held) { refused in
            MakeNoticeLine(words: [refused.trying ? "Trying again…" : "That wasn't saved. " + refused.why, "Yours: \u{201C}" + refused.words + "\u{201D}"]) {
                if !refused.trying {
                    Button("Try again") { again(refused.edit) }
                    Button(refused.adds ? "Discard yours" : "Put the saved one back") { TableRefusals.shared.letGo(refused.id) }
                }
            }
        }
    }
}
