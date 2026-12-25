import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ConversationPanes+Declaration.swift` | A pane's declaration read back as a value: what pane.show last accepted for it (view, id, the title the agent gave, what it is a view of, face or code, reads and keys as given, until, its own glass, and the place and size the agent last gave a pane kept until closed), masked as the turn's trace masks arguments, with the showing it belongs to (`revision`) for an open pane; a closed pane kept until closed answers from its ask, marked closed, one that could not come back with its cause, and one kept until closed that has not come back since launch answers marked waiting; an id no pane or ask holds is no pane |

extension ConversationPanes {
    struct Declared: Sendable {
        let id: String
        let title: String
        let state: String
        let declaration: JSONValue
        let masked: Bool
        let revision: String?
        let closed: Date?
        let fault: String?
        let pane: Pane?
    }

    func declared(session: String, id given: String) async throws -> Declared {
        let id = given.trimmingCharacters(in: .whitespacesAndNewlines)
        if id.isEmpty || current(session, id) != nil {
            let pane = try await pick(session, id)
            let read = Self.declaration(pane)
            return Declared(id: pane.id, title: pane.title, state: "open", declaration: read.value, masked: read.masked,
                            revision: pane.showing.id, closed: nil, fault: nil, pane: pane)
        }
        let claims = await pages.catalog?.claims
        guard let kept = keptPanes().first(where: { $0.key == PageFaceKey.pane(session, id) && claims?[$0.id] == nil }) else {
            throw Self.absent(id)
        }
        let read = Self.declaration(kept)
        return Declared(id: kept.id, title: kept.title ?? kept.id, state: kept.closed == nil ? "waiting" : "closed",
                        declaration: read.value, masked: read.masked, revision: nil, closed: kept.closed, fault: kept.fault, pane: nil)
    }

    static func declaration(_ pane: Pane) -> (value: JSONValue, masked: Bool) {
        let (face, code): (JSONValue?, String?) = switch pane.face {
        case .fixed: (whole(pane), nil)
        case .code(let code): (nil, code)
        case .subject: (nil, nil)
        }
        return declaration(id: pane.id, title: pane.named, face: face, code: code, of: pane.subject?.given, reads: pane.given, keys: pane.keys,
                           until: pane.until, glass: pane.glass, watch: pane.watch, placed: nil)
    }

    static func declaration(_ kept: Kept) -> (value: JSONValue, masked: Bool) {
        declaration(id: kept.id, title: kept.title, face: kept.face, code: kept.code, of: kept.of, reads: kept.reads, keys: kept.keys,
                    until: kept.stays, glass: kept.glass, watch: kept.watch == true, placed: kept)
    }

    private static func declaration(id: String, title: String?, face: JSONValue?, code: String?, of: JSONValue?, reads: JSONValue?, keys: JSONValue?,
                                    until: Until, glass: GlassLook?, watch: Bool, placed ask: Kept?) -> (value: JSONValue, masked: Bool) {
        var fields: [String: JSONValue] = ["view": .string("face"), "id": .string(id)]
        fields["title"] = title.map(JSONValue.string)
        fields["of"] = of
        fields["face"] = face.flatMap { $0 == .null ? nil : $0 }
        fields["code"] = code.map(JSONValue.string)
        fields["reads"] = reads.flatMap { $0 == .null ? nil : $0 }
        fields["keys"] = keys.flatMap { $0 == .null ? nil : $0 }
        fields["until"] = .string(until.said)
        if let glass {
            var look: [String: JSONValue] = [:]
            look["tint"] = glass.tint.map(JSONValue.string)
            look["clearness"] = glass.clearness.map(JSONValue.double)
            fields["glass"] = .object(look)
        }
        fields["place"] = watch ? .string(PaneRoom.card) : ask?.place.map(JSONValue.string)
        let frame: [(String, Double?)] = [("x", ask?.x), ("y", ask?.y), ("width", ask?.width), ("height", ask?.height)]
        for (name, value) in frame { fields[name] = value.map(JSONValue.double) }
        let given = JSONValue.object(fields), shown = TurnTraceRedactor.redactValue(given)
        return (shown, shown != given)
    }
}
