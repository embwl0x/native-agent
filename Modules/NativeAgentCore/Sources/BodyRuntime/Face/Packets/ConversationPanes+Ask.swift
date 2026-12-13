import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ConversationPanes+Ask.swift` | A pane's asks: held (dimmed, a tap refused) while a turn runs in its conversation and every pane of it published again when that changes, the pane a tap's page names, the current control values a tap carries, and the words that say what on the pane asks |

extension ConversationPanes {
    func answering(_ sessions: Set<String>) async {
        let changed = held.values.filter { busy.contains($0.session) != sessions.contains($0.session) }.map(\.key)
        busy = sessions
        for key in changed { await publish(key) }
    }

    func shown(_ pane: Pane) throws -> PartFace {
        let drawn = try Self.drawn(pane)
        return busy.contains(pane.session) ? drawn.holdingAsks(PartFace.Ask.answering) : drawn
    }

    func asking(_ page: String) -> (pane: String, controls: [String: JSONValue])? {
        guard let pane = held[page] else { return nil }
        return (pane.id, Self.values(try? Self.drawn(pane)))
    }

    static func values(_ face: PartFace?) -> [String: JSONValue] {
        var values: [String: JSONValue] = [:]
        for section in face?.sections ?? [] {
            for row in section.allRows where row.id != leverRow {
                if let control = row.control { values[row.id] = value(control) }
            }
            if let block = section.block, block.kind == "form", block.protected != true {
                var fields: [String: JSONValue] = [:]
                for field in block.fields ?? [] where field.kind != "secret" { fields[field.id] = field.value.map { JSONValue($0) } ?? .null }
                values[block.key] = .object(fields)
            }
        }
        return values
    }

    private static func value(_ control: PartFace.Control) -> JSONValue {
        if let on = control.on { return .bool(on) }
        if control.options != nil { return control.selected.map(JSONValue.string) ?? .null }
        if let text = control.text { return .string(text) }
        if let number = control.number { return .double(number.value) }
        return control.date.map(JSONValue.string) ?? .null
    }

    static func askWords(_ face: PartFace) -> String? {
        let asks = face.asked
        guard !asks.isEmpty else { return nil }
        return "What on it asks you, the user's tap on it starting a turn here that tells you which, its tell and the controls' values "
            + "(the pane stays as it is; while a turn runs in this conversation, this one included, they are held and dimmed): "
            + asks.map { $0.place + " \u{201C}" + $0.label + "\u{201D}" }.joined(separator: ", ") + "."
    }
}
