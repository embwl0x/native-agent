import Foundation
import NativeAgentShared
import NativeAgentCore
import DeskCore
import PersistenceCore
import SenseCore
// Blueprint: | `AppAction+Understanding.swift` | Recognize goals, record subjects and wait causes before the door checks their ordinary form |

extension AppAction {
    static func understand(_ id: String, _ args: inout [String: JSONValue]) -> [String] {
        var changes: [String] = []
        switch id {
        case "queue.add", "queue.update", "desk.wait":
            if id == "desk.wait", args["on"] == nil, let cause = args.removeValue(forKey: "wait_for") {
                args["on"] = cause
                changes.append("read wait_for as on")
            }
            if id != "desk.wait", let text = args["aim"]?.nonblankString {
                args["aim"] = .object(["met": .string(text)])
                changes.append("read aim as aim.met")
            }
            if id != "desk.wait", let until = args["until"], var aim = args["aim"]?.objectValue, aim["met"] == nil,
               let goal = try? AppToolExecutor.endingAim(until, now: Date()) {
                aim["met"] = .string(goal.met)
                args["aim"] = .object(aim)
                changes.append("read the goal in until")
            }
        case "record.read":
            for key in ["about", "subject"] {
                if let value = args[key], let subject = RecordQuestion.subject(value), subject != value {
                    args[key] = subject
                    changes.append("read \(key) by its address")
                }
            }
        default: break
        }
        return changes
    }
}

extension RecordQuestion {
    struct Subjects: Sendable {
        var subject: String?
        var about: String?
        var prefix: String?
        var named: [ExperienceStore.SubjectNames] = []

        init(_ input: [String: JSONValue], root: URL) async throws {
            subject = input["subject"]?.stringValue
            about = input["about"]?.stringValue
            prefix = input["subject_prefix"]?.stringValue
            var state: DeskState?
            for key in ["subject", "about", "subject_prefix"] {
                guard let name = input[key]?.nonblankString else { continue }
                let id = DeskState.reference(name)
                let starts = key == "subject_prefix"
                guard id.hasPrefix("desk_") || DeskStore.isNumber(id) && (id != name || !starts)
                    || starts && (name.hasPrefix("desk.") || name.hasPrefix("page:desk/")) else { continue }
                if state == nil { state = try await DeskStore(dataRoot: root).liveState() }
                var names: Set<String> = [name]
                for item in state?.items ?? [] {
                    let aliases = [item.handle, "desk." + item.alias, "page:desk/" + item.handle,
                                   "page:desk/desk." + item.alias, "page:desk/" + item.alias]
                    let match = starts ? aliases.contains { $0.hasPrefix(name) } : id == item.handle || id == item.alias
                    if match { names.formUnion(aliases) }
                }
                if !starts {
                    let address = id.hasPrefix("desk_") ? id : "desk." + id
                    names.formUnion([address, "page:desk/" + address, "page:desk/" + id])
                }
                if starts { prefix = nil }
                else if key == "subject" { subject = nil }
                else { about = nil }
                named.append(try .init(names, prefix: starts ? name : nil))
            }
        }
    }

    static func subject(_ value: JSONValue) -> JSONValue? {
        if let values = value.arrayValue {
            guard values.allSatisfy({ $0.arrayValue == nil }) else { return nil }
            let names = values.compactMap(subject)
            guard !names.isEmpty, names.count == values.count, names.allSatisfy({ $0.stringValue != nil }) else { return nil }
            return names.count == 1 ? names[0] : .array(names)
        }
        if let fields = value.objectValue {
            if let handle = fields[DeskEntry.identity]?.nonblankString, handle.hasPrefix("desk_"),
               let id = fields["id"]?.nonblankString, id.hasPrefix("desk."), DeskStore.isNumber(DeskState.reference(id)),
               ["subject", "path", "ref", "thing"].allSatisfy({ fields[$0] == nil }) { return .string(handle) }
            var words = ["subject", "id", "path", "ref", "handle"].compactMap { fields[$0]?.nonblankString }
            if let thing = DeskThing(value) { words.append(thing.name) }
            guard Set(words).count == 1, let word = words.first else { return nil }
            return .string(word)
        }
        return value.nonblankString.map(JSONValue.string)
    }
}

extension DeskWaitReading {
    static func cause(_ value: JSONValue) -> JSONValue? {
        if let job = value.nonblankString, AgentJob.isID(job) { return DeskWaitRow(kind: .result, about: job).map { .object(["row": $0.json]) } }
        guard let fields = value.objectValue else { return nil }
        if fields.count == 1, let nested = fields["wait_for"], nested.objectValue != nil { return nested }
        if fields.count == 2, fields["kind"] != nil, fields["subject"] != nil {
            return .object(["happening": value])
        }
        let wrapped = fields.count == 1 ? fields["row"]?.objectValue : nil
        var row = wrapped ?? fields
        if row.count == 1, row["kind"] == nil, row["type"] == nil, let pair = row.first {
            let kind: DeskWaitRow.Kind
            let key: String
            switch pair.key {
            case "job": (kind, key) = (.result, "about")
            case "exchange", "conversation": (kind, key) = (.message, "about")
            case "agent", "contact", "who": (kind, key) = (.message, "who")
            case "card": (kind, key) = (.answer, "about")
            case "action": (kind, key) = (.act, "about")
            default: return nil
            }
            guard let address = ThingArgument.id(pair.value)?.trimmedNonEmpty else { return nil }
            row = ["kind": .string(kind.rawValue), key: .string(address)]
        }
        if row["kind"] == nil { row["kind"] = row.removeValue(forKey: "type") }
        guard let name = row["kind"]?.trimmedString?.lowercased() else { return nil }
        let kind = name == "reply" ? "message" : name
        guard DeskWaitRow.Kind(rawValue: kind) != nil else { return nil }
        row["kind"] = .string(kind)
        for key in ["contact", "agent", "from"] where row["who"] == nil && row[key] != nil {
            row["who"] = row.removeValue(forKey: key)
        }
        for key in ["exchange", "conversation", "job", "card", "action", "id"] where row["about"] == nil && row[key] != nil {
            row["about"] = row.removeValue(forKey: key)
        }
        return .object(["row": .object(row)])
    }
}
