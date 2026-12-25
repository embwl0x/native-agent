import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import Synchronization
// Blueprint: | `AppToolExecutor+HeldDesign.swift` | A fixed face's keyed blocks as sections, doubled letters in table row fields, and the designs a turn holds without showing them (`HeldDesigns`, one turn part `TurnDispatchClosure.withTurn` makes for its own turn id and clears when that turn settles; the newest eight, each by a short name): one a dry pane.show drew, and a fixed face a pane.show refused as bad_face, each with the title, face or code, reads, keys, until, glass and reset that call gave and never a read's answer; pane.show {tried} puts the named one under what the call gives, and {repair: {at, value}} or a list of them (at a path as a fault names it, value null removing a key or item that is there) mends its fixed face, or the newest held for that pane when none is named, both at the door, before the script credential check, then through the ordinary show; a repair that cannot reach its path changes nothing held, a mended face refused again is held in its place, and a design that draws lets that pane's refused one go; and what a shown design draws differently from when it was tried (`differing`) |

extension AppToolExecutor {
    final class HeldDesigns: NativeAgentCore.TurnPart, Sendable {
        struct Design: Sendable {
            let name: String
            let key: String
            let composition: [String: JSONValue]
            let looked: ConversationPanes.Looked?
        }

        static let unset: HeldDesigns? = nil
        static let most = 8
        let turn: String
        private let designs = Mutex<(count: Int, held: [Design])>((0, []))

        init(turn: String) { self.turn = turn }

        func hold(_ key: String, _ composition: [String: JSONValue], looked: ConversationPanes.Looked?) -> String {
            designs.withLock { state in
                let same = state.held.first { $0.key == key && $0.composition == composition }
                if same == nil { state.count += 1 }
                let name = same?.name ?? "try\(state.count)"
                state.held.removeAll { $0.name == name || $0.key == key && $0.looked == nil }
                state.held = Array((state.held + [Design(name: name, key: key, composition: composition, looked: looked)]).suffix(Self.most))
                return name
            }
        }

        func mendable(_ key: String) -> Design? { designs.withLock { $0.held.last { $0.key == key && $0.composition["face"] != nil } } }
        func held(in session: String) -> [Design] {
            designs.withLock { $0.held.filter { PageFaceKey.paneParts($0.key)?.session == session } }
        }
        func shown(_ key: String) { designs.withLock { $0.held.removeAll { $0.key == key && $0.looked == nil } } }
        func clear() { designs.withLock { $0.held = [] } }
    }

    private typealias Step = PartFace.PathStep

    private struct Unreached: Error {
        let words: String
    }

    private static let heldComposition: Set<String> = ["title", "of", "reads", "keys", "until", "glass", "reset"]

    static let repairTeaching = "repair is {at, value} or a list of them: at is a path into the held face as a fault names it "
        + "(face.sections[0].rows[1]), value what goes there, null removing what is there."

    func heldDesignCall(_ input: [String: JSONValue], session given: String, turn: Turn)
        -> Result<(args: [String: JSONValue], design: HeldDesigns.Design), GateRefusal> {
        let session = given.isEmpty ? turn.session ?? "" : given
        let id = JSONValue.trimmedStringOrEmpty(input["id"]), name = JSONValue.trimmedStringOrEmpty(input["tried"])
        func refused(_ code: String, _ message: String, path: String = "args.repair")
            -> Result<(args: [String: JSONValue], design: HeldDesigns.Design), GateRefusal> {
            var extra: [String: JSONValue] = ["target": .string("pane"), "verb": .string("show"), "effects": .string("none"),
                                              "argument_path": .string(path)]
            if !id.isEmpty { extra["pane"] = .string(id) }
            return .failure(GateRefusal(answer: Self.interactionFailure(code, message + " Nothing was shown.", extra: extra)))
        }
        let mends = input["repair"] != nil
        guard JSONValue.trimmedStringOrEmpty(input["view"]) == "face", input["close"]?.boolValue != true, !name.isEmpty || mends && !id.isEmpty else {
            return mends ? refused("bad_repair", "repair goes with pane.show view:\"face\" and the id of the pane whose face was refused, or tried, "
                                       + "the name its design is held by.")
                : refused("bad_tried", "tried goes with pane.show view:\"face\" and names a design this turn holds, as a dry show's held_as gives it.",
                          path: "args.tried")
        }
        let design: HeldDesigns.Design
        if !name.isEmpty {
            let available = turn.heldDesigns?.held(in: session) ?? []
            guard let named = available.first(where: { $0.name == name }) else {
                let held = available.map(\.name)
                return refused("no_held_design", "This turn holds no design \(name)" + (held.isEmpty ? "" : "; it holds " + held.joined(separator: ", "))
                    + ". A dry show holds what it drew until the turn ends. Pass face or code to show one whole.", path: "args.tried")
            }
            design = named
        } else {
            guard let mendable = turn.heldDesigns?.mendable(PageFaceKey.pane(session, id)) else {
                return refused("no_held_face", "No face of a pane \(id) is held in this turn: one is held when a dry show of it draws, or a "
                    + "show of it is refused as bad_face, in this turn. Pass face or code to show it whole.")
            }
            design = mendable
        }
        var call = input
        call["repair"] = nil
        if mends {
            guard input["face"] == nil, input["code"] == nil else {
                return refused("bad_repair", "repair mends the held face; pass repair or a whole face or code, not both.")
            }
            guard let face = design.composition["face"] else {
                return refused("bad_repair", "\(design.name) is code, which repair does not mend; pass the code whole beside tried.")
            }
            switch Self.mended(face, by: input["repair"] ?? .null) {
            case .success(let mended): call["face"] = mended
            case .failure(let fault): return refused("bad_repair", fault.failure.message, path: fault.path ?? "args.repair")
            }
        }
        for (name, value) in design.composition where call[name] == nil {
            if ["face", "code"].contains(name), call["face"] != nil || call["code"] != nil { continue }
            call[name] = value
        }
        if id.isEmpty { call["id"] = PageFaceKey.paneParts(design.key).map { JSONValue.string($0.id) } }
        return .success((call, design))
    }

    private static func mended(_ held: JSONValue, by asked: JSONValue) -> Result<JSONValue, ConversationPanes.Refused> {
        func refused(_ message: String, _ path: String) -> Result<JSONValue, ConversationPanes.Refused> {
            .failure(.init(failure: PartCallError(code: "bad_repair", message: message), path: path))
        }
        var face = held
        let repairs = asked.arrayValue ?? [asked]
        guard !repairs.isEmpty else { return refused(repairTeaching, "args.repair") }
        for (index, repair) in repairs.enumerated() {
            let place = asked.arrayValue == nil ? "args.repair" : "args.repair[\(index)]"
            guard let fields = repair.objectValue, let at = fields["at"]?.stringValue, let value = fields["value"],
                  Set(fields.keys) == ["at", "value"] else { return refused(repairTeaching, place) }
            guard let steps = faceSteps(at) else { return refused("\(at) is no path into the face: " + repairTeaching, place + ".at") }
            guard !steps.isEmpty || value != .null else {
                return refused("The face itself cannot be removed; give the face that goes there.", place + ".value")
            }
            do { face = try mend(face, at: steps[...], to: value, said: "face") } catch let unreached as Unreached {
                return refused(unreached.words + " The held face is as it was.", place + ".at")
            } catch { return refused(error.localizedDescription, place + ".at") }
        }
        return .success(face)
    }

    static func fixedFace(_ value: JSONValue) -> JSONValue {
        guard var face = value.objectValue else { return value }
        if face["sections"] == nil, let blocks = face["blocks"]?.arrayValue, !blocks.isEmpty,
           blocks.allSatisfy({ $0.objectValue?["key"]?.stringValue?.isEmpty == false }) {
            face["blocks"] = nil
            face["sections"] = .array(blocks.map { value in
                var block = value.objectValue ?? [:]
                if block.count == 2, block["text"] != nil { block["kind"] = .string("document") }
                return .object(["id": block["key"] ?? .null, "block": .object(block)])
            })
        }
        guard var sections = face["sections"]?.arrayValue else { return .object(face) }
        for index in sections.indices {
            guard var section = sections[index].objectValue, var block = section["block"]?.objectValue,
                  block["kind"] == .string("table"), var table = block["table"]?.objectValue,
                  var rows = table["rows"]?.arrayValue else { continue }
            var changed = false
            for i in rows.indices {
                guard var row = rows[i].objectValue else { continue }
                let stray = row.keys.filter { !PartFace.StatusTable.rowFields.contains($0) }
                guard stray.count == 1, let key = stray.first else { continue }
                let matches = PartFace.StatusTable.binds.filter { field in
                    field.indices.contains { at in key == String(field[..<at]) + String(field[at]) + String(field[at...]) }
                }
                guard matches.count == 1, let field = matches.first, row[field] == nil, row["bind"]?.objectValue?[field] == nil else { continue }
                let corrected = row.removeValue(forKey: key)
                row[field] = corrected
                rows[i] = .object(row)
                changed = true
            }
            guard changed else { continue }
            table["rows"] = .array(rows)
            block["table"] = .object(table)
            section["block"] = .object(block)
            sections[index] = .object(section)
        }
        face["sections"] = .array(sections)
        return .object(face)
    }

    private static func composition(_ input: [String: JSONValue]) -> [String: JSONValue] {
        input.filter { (heldComposition.contains($0.key) || $0.key == "face" || $0.key == "code") && $0.value != .null }
    }

    func holdTried(input: [String: JSONValue], session: String, id: String, looked: ConversationPanes.Looked?, turn: Turn,
                   entry: inout PaneEntry) -> String {
        guard let looked, let designs = turn.heldDesigns else { return "" }
        let name = designs.hold(PageFaceKey.pane(session, id), Self.composition(input), looked: looked)
        entry.heldAs = name
        return "\nShow this turn with pane.show {view:\"face\", tried:\"\(name)\"}."
    }

    func holdRefusedFace(_ refused: ConversationPanes.Refused, input: [String: JSONValue], session: String, id: String,
                         turn: Turn, fields: inout [String: JSONValue]) -> String {
        let failure = refused.failure
        guard failure.code == "bad_face", input["face"] != nil, input["code"] == nil, !id.isEmpty,
              let designs = turn.heldDesigns else { return failure.message }
        let name = designs.hold(PageFaceKey.pane(session, id), Self.composition(input), looked: nil)
        let dry = input["dry"]?.boolValue == true
        let listed = refused.repairs
        let single: JSONValue = .object(["at": .string("face"), "value": .string("<what belongs there>")])
        var args: [String: JSONValue] = ["view": .string("face"), "tried": .string(name),
                                         "repair": listed.count > 1 ? .array(listed) : (listed.first ?? single)]
        if dry { args["dry"] = .bool(true) }
        fields["face_held"] = .bool(true)
        fields["held_as"] = .string(name)
        fields["try_instead"] = .array([.object([
            "action": .string("pane.show"),
            "proposed_call": .object(["action": .string("pane.show"), "args": .object(args)]),
            "instruction": .string("Replace placeholders. Use null to remove a field. I keep the rest this turn."
                + (dry ? " Omit dry to show it." : "")),
        ])])
        return failure.message + "\nI held \(name) this turn for repair. Nothing was shown."
    }

    static func differing(_ shown: ConversationPanes.Looked?, design: HeldDesigns.Design, input: [String: JSONValue],
                          entry: inout PaneEntry) -> String {
        guard let shown, let looked = design.looked else { return "" }
        let name = design.name
        let now = composition(input)
        let changed = Set(now.keys).union(design.composition.keys).filter { now[$0] != design.composition[$0] }.sorted()
        let moved = shown.differs(from: looked)
        entry.sinceTried = .init(tried: name, changed: changed, draws: moved.draws)
        guard !changed.isEmpty || !moved.words.isEmpty else { return "\nIt is \(name) exactly as you looked at it." }
        let given = changed.isEmpty ? [] : ["this call changed its " + changed.joined(separator: ", ")]
        return "\nSince you looked at \(name): \((given + moved.words).joined(separator: "; "))."
    }

    private static func faceSteps(_ at: String) -> [Step]? {
        var rest = Substring(at.trimmingCharacters(in: .whitespacesAndNewlines))
        if rest.hasPrefix("args.") { rest = rest.dropFirst("args.".count) }
        guard rest.hasPrefix("face") else { return nil }
        rest = rest.dropFirst("face".count)
        var steps: [Step] = []
        while let first = rest.first {
            if first == "." {
                let name = rest.dropFirst().prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
                guard !name.isEmpty else { return nil }
                steps.append(.key(String(name)))
                rest = rest.dropFirst(1 + name.count)
                continue
            }
            guard first == "[" else { return nil }
            rest = rest.dropFirst()
            if rest.first == "\"" {
                var end = rest.index(after: rest.startIndex)
                var escaped = false
                while end < rest.endIndex, escaped || rest[end] != "\"" {
                    escaped = !escaped && rest[end] == "\\"
                    end = rest.index(after: end)
                }
                guard end < rest.endIndex, let key = try? JSONDecoder().decode(String.self, from: Data(rest[...end].utf8)) else { return nil }
                steps.append(.key(key))
                rest = rest[rest.index(after: end)...]
            } else {
                let digits = rest.prefix { $0.isASCII && $0.isNumber }
                guard !digits.isEmpty, let index = Int(digits) else { return nil }
                steps.append(.index(index))
                rest = rest.dropFirst(digits.count)
            }
            guard rest.first == "]" else { return nil }
            rest = rest.dropFirst()
        }
        return steps
    }

    private static func mend(_ node: JSONValue, at steps: ArraySlice<Step>, to value: JSONValue, said: String) throws -> JSONValue {
        guard let step = steps.first else { return value }
        let rest = steps.dropFirst()
        let place = said + step.said
        switch (step, node) {
        case (.key(let key), .object(var fields)):
            if rest.isEmpty, value == .null {
                guard fields.removeValue(forKey: key) != nil else { throw Unreached(words: "\(place) is not in the held face, so there is nothing to remove.") }
            } else if rest.isEmpty {
                fields[key] = value
            } else {
                guard let child = fields[key] else { throw Unreached(words: "\(place) is not in the held face.") }
                fields[key] = try mend(child, at: rest, to: value, said: place)
            }
            return .object(fields)
        case (.index(let index), .array(var items)):
            if rest.isEmpty, value == .null, items.indices.contains(index) {
                items.remove(at: index)
            } else if rest.isEmpty, value != .null, index == items.count {
                items.append(value)
            } else {
                guard items.indices.contains(index) else {
                    throw Unreached(words: "\(said) holds \(items.count) in the held face, so \(place) is not there.")
                }
                items[index] = try rest.isEmpty ? value : mend(items[index], at: rest, to: value, said: place)
            }
            return .array(items)
        case (.index, _):
            throw Unreached(words: "\(said) is no list in the held face, so \(place) is not there.")
        case (.key, _):
            throw Unreached(words: "\(said) is no object in the held face, so \(place) is not there.")
        }
    }
}

extension Turn {
    var heldDesigns: AppToolExecutor.HeldDesigns? {
        get { self[AppToolExecutor.HeldDesigns.self].flatMap { $0.turn == id ? $0 : nil } }
        set { self[AppToolExecutor.HeldDesigns.self] = newValue }
    }
}
