import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ConversationPanes+Ask.swift` | A pane's asks: held (dimmed, a tap refused) while a turn runs in its conversation and every pane of it published again when that changes, the pane a tap's page names, the current control values a tap carries, and the words that say what on the pane asks |

extension ConversationPanes {
    func answering(_ sessions: Set<String>) async {
        let changed = held.values.filter { busy.contains($0.session) != sessions.contains($0.session) }.map(\.showing)
        busy = sessions
        for showing in changed { await publish(showing) }
    }

    func shown(_ pane: Pane) throws -> PartFace {
        let drawn = try Self.drawn(pane)
        guard pane.showing.state.live else { return Self.still(drawn) }
        return busy.contains(pane.session) ? drawn.holdingAsks(PartFace.Ask.answering) : drawn
    }

    func asking(_ page: String) -> (pane: String, title: String, controls: [String: JSONValue])? {
        guard let pane = held[page] else { return nil }
        return (pane.id, pane.title, Self.values(try? Self.drawn(pane)))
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

    func containsMark(_ name: String, page: String, showing: String) async -> Bool? {
        guard let pane = PageFaceKey.paneParts(page) else { return nil }
        let face: PartFace?
        if let current = held[page], current.showing.id == showing {
            face = current.published
        } else {
            let view = ShownView(pane: pane.id, showing: showing, title: "")
            face = await drawings(session: pane.session, views: [view])[showing]?.face
        }
        guard let face else { return nil }
        return face.sections.contains { section in
            section.block?.canvas?.flat.contains { item in
                item.about == name || item.named?.contains { $0.about == name } == true
            } == true
        }
    }

    func title(of page: String) -> String? { held[page]?.title }

    static func pointing(_ pane: Pane) -> String? {
        pane.showing.state.live ? pane.pointed.map { pointing(at: $0, id: pane.id, title: pane.title) } : nil
    }

    static func pointing(at name: String?, id: String, title: String?, last: String? = nil) -> String {
        NativeAgentEngine.naming("The user is pointing at \(name == nil ? "a pane" : "one thing in a pane")\(title == nil ? ", closed since" : ""):",
                                 [("name", name), ("pane", title ?? last), ("pane id", id)])
    }

    static func aboutWords(_ face: PartFace) -> String? {
        let abouts = face.abouts
        guard !abouts.isEmpty else { return nil }
        let alone = abouts.filter { $0.value == 1 }.keys.sorted()
        return "The user can point at " + abouts.keys.sorted().map { "\u{201C}" + $0 + "\u{201D}" }.joined(separator: ", ")
            + (alone.isEmpty ? "." : "; nothing else shares " + alone.map { "\u{201C}" + $0 + "\u{201D}" }.joined(separator: ", ")
                + ", so pointing there brings out only that one thing.")
    }

    static func askWords(_ face: PartFace) -> String? {
        let asks = face.asked
        guard !asks.isEmpty else { return nil }
        return "What on it asks you, the user's tap on it starting a turn here that tells you which, its tell and the controls' values "
            + "(the pane stays as it is; while a turn runs in this conversation, this one included, they are held and dimmed): "
            + asks.map { $0.place + " \u{201C}" + $0.label + "\u{201D}" }.joined(separator: ", ") + "."
    }
}
