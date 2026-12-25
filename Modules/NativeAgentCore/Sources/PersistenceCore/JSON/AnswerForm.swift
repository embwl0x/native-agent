import Foundation
import Synchronization
// Blueprint: | `AnswerForm.swift` | `AnswerForm`: an answer's declared fields as the agent reads them, a kind spelled out once and named after; an action that answers one of several things says each |

public indirect enum AnswerForm: Sendable, Equatable {
    case text, integer, number, flag, open
    case list(AnswerForm)
    case map(AnswerForm)
    case fields(kind: String?, [Field])
    case either([AnswerForm])

    public struct Field: Sendable, Equatable {
        public let name: String
        public let form: AnswerForm
        public let optional: Bool

        public init(name: String, form: AnswerForm, optional: Bool) {
            self.name = name
            self.form = form
            self.optional = optional
        }
    }

    private static let read = Mutex<[ObjectIdentifier: AnswerForm]>([:])

    public static func of(_ type: any DoorAnswer.Type) throws -> AnswerForm {
        let key = ObjectIdentifier(type)
        if let known = read.withLock({ $0[key] }) { return known }
        let form = try AnswerRecorder.form(type)
        read.withLock { $0[key] = form }
        return form
    }

    public var names: [String] {
        switch self {
        case .fields(_, let fields): fields.map(\.name)
        case .either(let forms): forms.flatMap(\.names)
        default: []
        }
    }

    public var isOpen: Bool {
        switch self {
        case .open: true
        case .either(let forms): forms.contains(where: \.isOpen)
        default: false
        }
    }

    public func reading(_ path: some Sequence<String>) -> Bool {
        var form = self
        let path = Array(path)
        for (index, name) in path.enumerated() {
            switch form {
            case .open: return true
            case .either(let forms): return forms.contains { $0.reading(path[index...]) }
            case .map(let value): form = value
            case .fields(_, let fields):
                guard let field = fields.first(where: { $0.name == name }) else { return false }
                form = field.form
            default: return true
            }
        }
        return true
    }

    public func spelled(limit: Int = .max) -> String {
        var told: Set<String> = []
        return spelled(limit: limit, told: &told)
    }

    private func spelled(limit: Int, told: inout Set<String>) -> String {
        switch self {
        case .text: return "str"
        case .integer: return "int"
        case .number: return "num"
        case .flag: return "bool"
        case .open: return "any"
        case .list(let row): return "[" + row.spelled(limit: limit, told: &told) + "]"
        case .map(let value): return "{*:" + value.spelled(limit: limit, told: &told) + "}"
        case .either(let forms):
            return forms.map { $0.spelled(limit: limit == .max ? limit : (limit - 3 * (forms.count - 1)) / forms.count, told: &told) }
                .joined(separator: " | ")
        case .fields(let kind, let fields):
            if let kind, !told.insert(kind).inserted { return kind }
            var line = kind ?? ""
            line += "{"
            for (index, field) in fields.enumerated() {
                let form = field.form == .text ? "" : ":" + field.form.spelled(limit: limit, told: &told)
                let part = (index == 0 ? "" : ", ") + field.name + (field.optional ? "?" : "") + form
                guard index == 0 || line.count + part.count + 1 <= limit else { return line + ", …}" }
                line += part
            }
            return line + "}"
        }
    }

    public static func parsed(_ spelling: JSONValue, kinds: (String) -> AnswerForm?) -> AnswerForm? {
        switch spelling {
        case .string("str"): return .text
        case .string("int"): return .integer
        case .string("num"): return .number
        case .string("bool"): return .flag
        case .string("any"): return .open
        case .string(let kind): return kinds(kind)
        case .array(let rows):
            guard rows.count == 1, let row = rows.first else { return nil }
            return parsed(row, kinds: kinds).map(AnswerForm.list)
        case .object(let named):
            var fields: [Field] = []
            for (name, value) in named.sorted(by: { $0.key < $1.key }) {
                let optional = name.hasSuffix("?")
                let bare = optional ? String(name.dropLast()) : name
                guard !bare.isEmpty, let form = parsed(value, kinds: kinds) else { return nil }
                fields.append(Field(name: bare, form: form, optional: optional))
            }
            return .fields(kind: nil, fields)
        default: return nil
        }
    }

    public func problem(_ value: JSONValue, at path: String = "") -> String? {
        func wrong(_ word: String) -> String { (path.isEmpty ? "the answer" : path) + " is not " + word }
        switch (self, value) {
        case (.open, _), (.text, .string), (.integer, .int), (.number, .int), (.number, .double), (.flag, .bool): return nil
        case (.text, _): return wrong("text")
        case (.integer, _): return value.exactIntegerValue == nil ? wrong("a whole number") : nil
        case (.number, _): return wrong("a number")
        case (.flag, _): return wrong("true or false")
        case (.list(let row), .array(let rows)):
            return rows.enumerated().lazy.compactMap { row.problem($0.element, at: path + "[\($0.offset)]") }.first
        case (.list, _): return wrong("a list")
        case (.either(let forms), _):
            let problems = forms.map { $0.problem(value, at: path) }
            return problems.contains(nil) ? nil : problems.lazy.compactMap { $0 }.first
        case (.map(let form), .object(let named)):
            return named.sorted { $0.key < $1.key }.lazy.compactMap { form.problem($0.value, at: Self.joined(path, $0.key)) }.first
        case (.fields(let kind, let fields), .object(let named)):
            for field in fields {
                guard let value = named[field.name], value != .null else {
                    if field.optional { continue }
                    return (path.isEmpty ? "the answer" : path) + " has no \(field.name)"
                }
                if let problem = field.form.problem(value, at: Self.joined(path, field.name)) { return problem }
            }
            guard kind == nil, let stray = named.keys.sorted().first(where: { key in !fields.contains { $0.name == key } }) else { return nil }
            return (path.isEmpty ? "the answer" : path) + " also has \(stray), which returns does not name"
        case (.map, _), (.fields, _): return wrong("an object")
        }
    }

    private static func joined(_ path: String, _ name: String) -> String { path.isEmpty ? name : path + "." + name }
}
