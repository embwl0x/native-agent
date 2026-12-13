import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import Synchronization
// Blueprint: | `AppToolExecutor+UnfinishedFace.swift` | A fixed face a pane.show refused as bad_face, held on its turn by the pane's id with the title, reads, keys, until and glass that call gave (`UnfinishedFaces`, a turn part `TurnDispatchClosure.withTurn` makes for its own turn id and clears when that turn settles); the refusal names the repair call (dry when the refused call was dry), and the same pane.show with repair {at, value} or a list of them (at a path as a fault names it, value null removing a key or item that is there) mends that held face at the door, before the script credential check, and shows it through the ordinary show, nothing published until it draws; a repair that cannot reach its path changes nothing held, a mended face refused again is held in its place, a repair with no held face says so, and a show of a face or code under that id that succeeds lets the held face go |

extension AppToolExecutor {
    final class UnfinishedFaces: NativeAgentCore.TurnPart, Sendable {
        static let unset: UnfinishedFaces? = nil
        let turn: String
        private let faces = Mutex<[String: [String: JSONValue]]>([:])

        init(turn: String) { self.turn = turn }

        func hold(_ key: String, _ call: [String: JSONValue]) { faces.withLock { $0[key] = call } }
        func held(_ key: String) -> [String: JSONValue]? { faces.withLock { $0[key] } }
        func release(_ key: String) { faces.withLock { $0[key] = nil } }
        func clear() { faces.withLock { $0 = [:] } }
    }

    private enum Step {
        case key(String)
        case index(Int)
    }

    private struct Unreached: Error {
        let words: String
    }

    private static let heldComposition: Set<String> = ["title", "reads", "keys", "until", "glass"]

    static let repairTeaching = "repair is {at, value} or a list of them: at is a path into the held face as a fault names it "
        + "(face.sections[0].rows[1]), value what goes there, null removing what is there."

    func mendedFaceCall(_ input: [String: JSONValue], session: String, turn: Turn) -> Result<[String: JSONValue], GateRefusal> {
        let id = JSONValue.trimmedStringOrEmpty(input["id"])
        func refused(_ code: String, _ message: String, path: String = "args.repair") -> Result<[String: JSONValue], GateRefusal> {
            var extra: [String: JSONValue] = ["target": .string("pane"), "verb": .string("show"), "effects": .string("none"),
                                              "argument_path": .string(path)]
            if !id.isEmpty { extra["pane"] = .string(id) }
            return .failure(GateRefusal(answer: Self.interactionFailure(code, message + " Nothing was shown.", extra: extra)))
        }
        guard JSONValue.trimmedStringOrEmpty(input["view"]) == "face", input["close"]?.boolValue != true, !id.isEmpty else {
            return refused("bad_repair", "repair goes with pane.show view:\"face\" and the id of the pane whose face was refused.")
        }
        guard input["face"] == nil, input["code"] == nil else {
            return refused("bad_repair", "repair mends the face held from a refused show; pass repair or a whole face or code, not both.")
        }
        let key = PageFaceKey.pane(session.isEmpty ? turn.session ?? "" : session, id)
        guard let held = turn.unfinishedFaces?.held(key), var face = held["face"] else {
            return refused("no_held_face", "No face of a pane \(id) is held in this turn: one is held when a pane.show of it is refused "
                + "as bad_face in this turn, until a show of it succeeds. Pass face or code to show it whole.")
        }
        let repairs: [JSONValue] = input["repair"]?.arrayValue ?? [input["repair"] ?? .null]
        guard !repairs.isEmpty else { return refused("bad_repair", Self.repairTeaching) }
        for (index, repair) in repairs.enumerated() {
            let place = input["repair"]?.arrayValue == nil ? "args.repair" : "args.repair[\(index)]"
            guard let fields = repair.objectValue, let at = fields["at"]?.stringValue, let value = fields["value"],
                  Set(fields.keys) == ["at", "value"] else {
                return refused("bad_repair", Self.repairTeaching, path: place)
            }
            guard let steps = Self.faceSteps(at) else {
                return refused("bad_repair", "\(at) is no path into the face: " + Self.repairTeaching, path: place + ".at")
            }
            guard !steps.isEmpty || value != .null else {
                return refused("bad_repair", "The face itself cannot be removed; give the face that goes there.", path: place + ".value")
            }
            do { face = try Self.mend(face, at: steps[...], to: value, said: "face") } catch let unreached as Unreached {
                return refused("bad_repair", unreached.words + " The held face is as it was.", path: place + ".at")
            } catch {
                return refused("bad_repair", error.localizedDescription, path: place + ".at")
            }
        }
        var call = input
        call["repair"] = nil
        for (name, value) in held where Self.heldComposition.contains(name) && call[name] == nil { call[name] = value }
        call["face"] = face
        return .success(call)
    }

    func holdUnfinishedFace(_ failure: PartCallError, path: String?, input: [String: JSONValue], session: String, id: String,
                            turn: Turn, fields: inout [String: JSONValue]) -> String {
        guard failure.code == "bad_face", let face = input["face"], input["code"] == nil, !id.isEmpty,
              let faces = turn.unfinishedFaces else { return failure.message }
        var call = input.filter { Self.heldComposition.contains($0.key) }
        call["face"] = face
        faces.hold(PageFaceKey.pane(session, id), call)
        let named = path ?? "args.face"
        let at = named.hasPrefix("args.") ? String(named.dropFirst("args.".count)) : named
        let dry = input["dry"]?.boolValue == true
        let listed: [JSONValue] = failure.message.split(separator: "\n").compactMap { line -> JSONValue? in
            guard let dot = line.firstIndex(of: "."), Int(line[..<dot]) != nil else { return nil }
            let rest = line[line.index(after: dot)...].drop(while: { $0 == " " })
            guard let end = rest.firstIndex(where: { $0 == " " || $0 == ":" }), rest.hasPrefix("face") else { return nil }
            return .object(["at": .string(String(rest[..<end])),
                            "value": line.hasSuffix("is not a field here.") ? .null : .string("<what belongs there>")])
        }
        let single: JSONValue = .object(["at": .string(at), "value": .string("<what belongs there>")])
        var args: [String: JSONValue] = ["view": .string("face"), "id": .string(id),
                                         "repair": listed.count > 1 ? .array(listed) : (listed.first ?? single)]
        if dry { args["dry"] = .bool(true) }
        fields["face_held"] = .bool(true)
        fields["try_instead"] = .array([.object([
            "action": .string("pane.show"),
            "proposed_call": .object(["action": .string("pane.show"), "args": .object(args)]),
            "instruction": .string("Put what belongs at each path in place of its placeholder; a null value removes what is there. The rest of the held face stays as given. "
                + (dry ? "dry:true tries the mended face without showing it; showing it is a later call without dry. " : "")
                + "Nothing was shown."),
        ])])
        return failure.message + "\nThis face is held until this turn ends: pane.show {view:\"face\", id:\"\(id)\", repair:{at, value}"
            + (dry ? ", dry:true}" : "}") + " mends it in place and " + (dry ? "tries it again without showing it" : "shows it")
            + ", with the title, reads, keys, until and glass this call gave. " + Self.repairTeaching
            + " A list of them mends several faults in one call."
    }

    func releaseUnfinishedFace(session: String, id: String, turn: Turn) {
        turn.unfinishedFaces?.release(PageFaceKey.pane(session, id))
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

    private static func spelled(_ step: Step) -> String {
        switch step {
        case .index(let index): return "[\(index)]"
        case .key(let key) where !key.isEmpty && key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }):
            return "." + key
        case .key(let key):
            var said = "["
            JSONValue.encodeString(key, into: &said)
            return said + "]"
        }
    }

    private static func mend(_ node: JSONValue, at steps: ArraySlice<Step>, to value: JSONValue, said: String) throws -> JSONValue {
        guard let step = steps.first else { return value }
        let rest = steps.dropFirst()
        let place = said + spelled(step)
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
    var unfinishedFaces: AppToolExecutor.UnfinishedFaces? {
        get { self[AppToolExecutor.UnfinishedFaces.self].flatMap { $0.turn == id ? $0 : nil } }
        set { self[AppToolExecutor.UnfinishedFaces.self] = newValue }
    }
}
