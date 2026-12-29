import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `PartFace+Keys.swift` | Packet-owned calls and links bound to the drawing outside its stem levers |

extension PartFace {
    public struct Keys: Sendable, Equatable {
        public struct KeyAction: Sendable, Equatable {
            public let role: Action.Role
            public let doors: [String]?
            public let call: Call?
            public let open: String?
            public let unavailable: String?
        }
        public struct Key: Sendable, Equatable {
            public let open: String?
            public let actions: [String: KeyAction]
            public let set: Call?
            public let read: Call?
            public let submit: [String: Call]
        }
        public let rows: [String: Key]

        public init(packet: JSONValue) throws {
            func bad(_ detail: String) -> PartCallError {
                PartCallError(code: "bad_packet", message: "A page packet's keys map each row key to {open?, actions?: [{id, role?, doors?, "
                    + "call?: {action, args?}, open?, unavailable?}], set?: {action, args?}, read?: {action, args?}, submit?: {id:{action,args?}}}: " + detail)
            }
            func call(_ value: JSONValue, _ what: String) throws -> Call {
                guard case .object(let fields) = value, Set(fields.keys).isSubset(of: ["action", "args"]),
                      case .string(let action)? = fields["action"], !action.trimmingCharacters(in: .whitespaces).isEmpty else {
                    throw bad("\(what) is not {action, args?}.")
                }
                guard action != Ask.action, action != About.action else { throw bad("\(what) calls \(action), which only the user's own tap or pointing makes.") }
                guard let args = fields["args"] else { return Call(action) }
                guard case .object(let named) = args else { throw bad("\(what).args is not an object.") }
                return Call(action, named.mapValues(PartFace.Value.init))
            }
            guard case .object(let fields) = packet else { throw bad("the packet is not an object.") }
            guard let declared = fields["keys"] else { rows = [:]; return }
            guard case .object(let keys) = declared else { throw bad("keys is not an object.") }
            var rows: [String: Key] = [:]
            for (key, value) in keys {
                guard !key.isEmpty, case .object(let entry) = value, Set(entry.keys).isSubset(of: ["open", "actions", "set", "read", "submit"]) else {
                    throw bad("\(key) is not one.")
                }
                var open: String?
                if let link = entry["open"] {
                    guard case .string(let text) = link, PartFace.isLink(text) else { throw bad("\(key).open is not a link a row may hold.") }
                    open = text
                }
                var actions: [String: KeyAction] = [:]
                if let list = entry["actions"] {
                    guard case .array(let items) = list else { throw bad("\(key).actions is not a list.") }
                    for item in items {
                        guard case .object(let action) = item, Set(action.keys).isSubset(of: ["id", "role", "doors", "call", "open", "unavailable"]),
                              case .string(let id)? = action["id"], !id.isEmpty, id != Ask.action else {
                            throw bad("\(key).actions holds {id, role?, doors?, call?, open?, unavailable?} only, and no action is named \(Ask.action).")
                        }
                        var doors: [String]?
                        if let named = action["doors"] {
                            let list = named.arrayValue ?? []
                            let names = list.compactMap(\.stringValue)
                            guard !names.isEmpty, names.count == list.count else {
                                throw bad("\(key).\(id).doors is a nonempty list of door names.")
                            }
                            doors = names
                        }
                        let made = try action["call"].map { try call($0, "\(key).\(id).call") }
                        var place: String?
                        if let link = action["open"] {
                            guard case .string(let text) = link, PartFace.isLink(text) else { throw bad("\(key).\(id).open is not a link.") }
                            place = text
                        }
                        guard (made == nil) != (place == nil) else { throw bad("\(key).\(id) has exactly one of call and open.") }
                        actions[id] = KeyAction(role: action["role"]?.stringValue.flatMap(Action.Role.init(rawValue:)) ?? .plain,
                            doors: doors, call: made, open: place, unavailable: try action["unavailable"].map { value in
                                guard case .string(let reason) = value, !reason.isEmpty else { throw bad("\(key).\(id).unavailable needs a reason.") }
                                return reason
                            })
                    }
                }
                let set = try entry["set"].map { try call($0, "\(key).set") }
                var submit: [String: Call] = [:]
                if let declared = entry["submit"] {
                    guard case .object(let calls) = declared else { throw bad("\(key).submit is not an object.") }
                    for (id, value) in calls {
                        guard !id.isEmpty else { throw bad("\(key).submit has an empty id.") }
                        submit[id] = try call(value, "\(key).submit.\(id)")
                    }
                }
                rows[key] = Key(open: open, actions: actions, set: set, read: try entry["read"].map { try call($0, "\(key).read") }, submit: submit)
            }
            self.rows = rows
        }
    }

    public func bound(to keys: Keys, levers: [Section], keyLevers: [Section] = []) throws -> PartFace {
        let leverRows = Set(levers.flatMap(\.allRows).map(\.id) + levers.compactMap(\.block).map(\.key))
        let keyedRows = keyLevers.flatMap(\.allRows).map { ($0.id, Set(($0.actions ?? []).map(\.id))) }
        let keyedForms = keyLevers.compactMap(\.block).map { ($0.key, Set(($0.submit ?? []).map(\.id))) }
        let keyed = Dictionary(keyedRows + keyedForms, uniquingKeysWith: { $0.union($1) })
        if let key = keys.rows.keys.sorted().first(where: { leverRows.contains($0) }) {
            throw PartCallError(code: "bad_packet", message: "The packet declares \(key), a lever's key; levers are drawn by the stem only.")
        }
        for (key, entry) in keys.rows.sorted(by: { $0.key < $1.key }) {
            let held = (keyed[key] ?? []).intersection(Set(entry.actions.keys))
            guard held.isEmpty else {
                throw PartCallError(code: "bad_packet", message: "The packet declares \(key)'s " + held.sorted().joined(separator: ", ")
                    + ", which its key lever holds; the stem draws it.")
            }
        }
        for row in allRows {
            guard !leverRows.contains(row.id) else {
                throw PartCallError(code: "bad_face", message: "Row \(row.id) takes a lever's id; the stem draws that lever itself.")
            }
            guard row.open != nil || row.actions?.isEmpty == false || row.control != nil || row.expands == true else { continue }
            guard let key = keys.rows[row.id] else {
                throw PartCallError(code: "bad_face", message: "Row \(row.id) leads or acts, but its page's packet declares no key \(row.id).")
            }
            if let open = row.open, open != key.open {
                throw PartCallError(code: "bad_face", message: "Row \(row.id) leads to \(open); its key leads to \(key.open ?? "nothing").")
            }
            for action in row.actions ?? [] {
                guard keyed[row.id]?.contains(action.id) != true else {
                    throw PartCallError(code: "bad_face", message: "Row \(row.id) offers \(action.id), the user's lever on that key; the stem draws it.")
                }
                guard let declared = key.actions[action.id] else {
                    throw PartCallError(code: "bad_face", message: "Row \(row.id) offers \(action.id), which its key does not declare.")
                }
                guard declared.role != .destructive || action.role == .destructive else {
                    throw PartCallError(code: "bad_face", message: "Row \(row.id) offers \(action.id) without the destructive role its key declares.")
                }
            }
            guard row.control == nil || key.set != nil else {
                throw PartCallError(code: "bad_face", message: "Row \(row.id) holds a control its key does not declare (set).")
            }
            guard row.expands != true || key.read != nil else {
                throw PartCallError(code: "bad_face", message: "Expanding row \(row.id) has no packet-owned read.")
            }
        }
        for section in sections where section.more != nil {
            guard !leverRows.contains(section.id), keys.rows[section.id]?.read != nil else {
                throw PartCallError(code: "bad_face", message: "Collection \(section.id) has no packet-owned read outside the user's levers.")
            }
        }
        for block in sections.compactMap(\.block) {
            guard !leverRows.contains(block.key) else {
                throw PartCallError(code: "bad_face", message: "Document \(block.key) takes a lever's key.")
            }
            if block.kind == "document", block.text == nil, keys.rows[block.key]?.read == nil {
                throw PartCallError(code: "bad_face", message: "Document \(block.key) has no inline text and its packet declares no read.")
            }
            if block.kind == "form" {
                for submit in block.submit ?? [] {
                    guard keys.rows[block.key]?.submit[submit.id] != nil, keyed[block.key]?.contains(submit.id) != true else {
                        throw PartCallError(code: "bad_face",
                            message: "Form \(block.key)'s submit \(submit.id) has no packet-owned call outside the user's levers.")
                    }
                    if block.protected == true {
                        guard let call = keys.rows[block.key]?.submit[submit.id], call.action == block.receiver, call.args.isEmpty else {
                            throw PartCallError(code: "bad_face", message: "A keyring submit calls its exact keyring:<name> receiver without arguments.")
                        }
                    }
                }
            }
        }
        var bound = self
        bound.sections = sections.map { section in
            var bound = section
            if let block = section.block {
                var held = block
                held.read = keys.rows[block.key]?.read
                if block.kind == "form" {
                    held.submit = block.submit?.map { submit in
                        Action(id: submit.id, label: submit.label, role: submit.role, doors: block.doors,
                               call: keys.rows[block.key]?.submit[submit.id], unavailable: submit.unavailable)
                    }
                }
                bound.block = held
            }
            if var more = section.more {
                more.read = keys.rows[section.id]?.read
                bound.more = more
            }
            func bind(_ row: Row) -> Row {
                var bound = row
                bound.rows = row.rows?.map(bind)
                guard let key = keys.rows[row.id] else { return bound }
                let actions = row.actions?.map { action -> Action in
                    let declared = key.actions[action.id]
                    return Action(id: action.id, label: action.label, role: action.role, doors: declared?.doors, call: declared?.call,
                        open: declared?.open, unavailable: declared?.unavailable ?? action.unavailable, aside: action.aside)
                }
                let control = row.control.map { control in
                    var bound = control
                    bound.call = key.set
                    return bound
                }
                bound.actions = actions
                bound.control = control
                bound.read = key.read
                return bound
            }
            bound.rows = section.rows.map(bind)
            return bound
        }
        return try bound.checkingGrips().bindingAsks().bindingHandles()
    }
}
