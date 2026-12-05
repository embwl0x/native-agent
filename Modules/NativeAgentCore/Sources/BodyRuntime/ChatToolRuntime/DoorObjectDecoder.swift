import PersistenceCore
// Blueprint: | `DoorObjectDecoder.swift` | Read declared fields and nested values from a door object |

struct DoorObjectDecoder {
    private var remaining: [String: JSONValue]
    let path: String

    private let schema: JSONValue

    init(_ fields: [String: JSONValue], schema: JSONValue, path: String = "$") {
        remaining = fields
        self.schema = schema
        self.path = path
    }

    func declaredField(_ name: String) throws(DoorDecodeError) -> DoorFieldDescriptor {
        guard let definition = schema.objectValue?["properties"]?.objectValue?[name] else {
            throw DoorDecodeError(path: path + "." + name, accepted: "a declared field")
        }
        let required = schema.objectValue?["required"]?.arrayValue?.contains(.string(name)) == true
        return DoorFieldDescriptor(name, definition, required: required)
    }

    mutating func omit(where predicate: (String, JSONValue) -> Bool) -> [String] {
        let omitted = remaining.filter { predicate($0.key, $0.value) }.keys.sorted()
        for key in omitted { remaining.removeValue(forKey: key) }
        return omitted
    }

    mutating func takeAdditionalFields() -> [String: JSONValue] {
        defer { remaining.removeAll() }
        return remaining
    }

    mutating func value(_ field: DoorFieldDescriptor) throws(DoorDecodeError) -> JSONValue? {
        guard let raw = remaining.removeValue(forKey: field.name) else {
            guard !field.required else { throw error(field, "present") }
            return nil
        }
        if let problem = raw.schemaProblem(schema: field.schema, path: path + "." + field.name) {
            throw DoorDecodeError(path: problem.path, accepted: problem.expected)
        }
        return raw == .null && !field.required ? nil : raw
    }

    private func error(_ field: DoorFieldDescriptor, _ expected: String) -> DoorDecodeError {
        DoorDecodeError(path: path + "." + field.name, accepted: expected)
    }

    private mutating func read<T>(_ field: DoorFieldDescriptor, _ expected: String, _ convert: (JSONValue) -> T?) throws(DoorDecodeError) -> T? {
        guard let raw = try value(field), raw != .null else { return nil }
        guard let typed = convert(raw) else { throw error(field, expected) }
        return typed
    }

    mutating func string(_ field: DoorFieldDescriptor, normalizing: ((String) -> String)? = nil) throws(DoorDecodeError) -> String? {
        if let normalizing, case .string(let text)? = remaining[field.name] {
            remaining[field.name] = .string(normalizing(text))
        }
        return try read(field, "a string", \.stringValue)
    }

    mutating func requiredString(_ field: DoorFieldDescriptor) throws(DoorDecodeError) -> String {
        guard let text = try string(field) else { throw error(field, "a string") }
        return text
    }

    mutating func bool(_ field: DoorFieldDescriptor) throws(DoorDecodeError) -> Bool? {
        try read(field, "a boolean") { if case .bool(let flag) = $0 { flag } else { nil } }
    }

    mutating func int(_ field: DoorFieldDescriptor) throws(DoorDecodeError) -> Int? {
        try read(field, "an integer", \.exactIntegerValue)
    }

    mutating func number(_ field: DoorFieldDescriptor) throws(DoorDecodeError) -> Double? {
        try read(field, "a number", \.finiteDoubleValue)
    }

    private static func list(_ raw: JSONValue) -> [String]? {
        guard case .array(let items) = raw else { return nil }
        let strings = items.compactMap(\.stringValue)
        return strings.count == items.count ? strings : nil
    }

    mutating func strings(_ field: DoorFieldDescriptor) throws(DoorDecodeError) -> [String]? {
        try read(field, "a list of strings", Self.list)
    }

    mutating func requiredStringOrInteger(_ field: DoorFieldDescriptor) throws(DoorDecodeError) -> DoorStringOrInteger {
        guard let result = try stringOrInteger(field) else { throw error(field, "a string or integer") }
        return result
    }

    mutating func numberLiteral(_ field: DoorFieldDescriptor) throws(DoorDecodeError) -> DoorNumberLiteral? {
        try read(field, "a number") { raw in
            switch raw {
            case .int(let value): .int(value)
            case .double(let value): .double(value)
            default: nil
            }
        }
    }

    mutating func stringOrInteger(_ field: DoorFieldDescriptor) throws(DoorDecodeError) -> DoorStringOrInteger? {
        try read(field, "a string or integer") { raw in
            switch raw {
            case .string(let value): .string(value)
            case .int(let value): .integer(.int(value))
            case .double(let value) where value.isFinite && value == value.rounded(): .integer(.double(value))
            default: nil
            }
        }
    }

    mutating func stringOrObject(_ field: DoorFieldDescriptor) throws(DoorDecodeError) -> DoorStringOrObject? {
        try read(field, "a string or object") { raw in
            switch raw {
            case .string(let value): .string(value)
            case .object(let value): .object(value)
            default: nil
            }
        }
    }

    mutating func stringOrBool(_ field: DoorFieldDescriptor) throws(DoorDecodeError) -> DoorStringOrBool? {
        try read(field, "a string or boolean") { raw in
            switch raw {
            case .string(let value): .string(value)
            case .bool(let value): .bool(value)
            default: nil
            }
        }
    }

    mutating func stringOrList(_ field: DoorFieldDescriptor) throws(DoorDecodeError) -> DoorStringOrList? {
        try read(field, "a string or list of strings") { raw in
            switch raw {
            case .string(let value): .string(value)
            case .array: Self.list(raw).map(DoorStringOrList.list)
            default: nil
            }
        }
    }

    mutating func objectValue(_ field: DoorFieldDescriptor) throws(DoorDecodeError) -> [String: JSONValue]? {
        try read(field, "an object", \.objectValue)
    }

    mutating func objectValues(_ field: DoorFieldDescriptor) throws(DoorDecodeError) -> [[String: JSONValue]]? {
        try read(field, "a list of objects") {
            guard let items = $0.arrayValue else { return nil }
            let objects = items.compactMap(\.objectValue)
            return objects.count == items.count ? objects : nil
        }
    }

    mutating func stringMap(_ field: DoorFieldDescriptor) throws(DoorDecodeError) -> [String: String]? {
        guard let values = try objectValue(field) else { return nil }
        let strings = values.compactMapValues(\.stringValue)
        guard strings.count == values.count else { throw error(field, "an object of strings") }
        return strings
    }

    mutating func emptyObject(_ field: DoorFieldDescriptor) throws(DoorDecodeError) -> Bool {
        guard let fields = try objectValue(field) else { return false }
        guard fields.isEmpty else { throw error(field, "an empty object") }
        return true
    }

    mutating func object<T: DoorObjectSchema>(_ field: DoorFieldDescriptor, as: T.Type) throws(DoorDecodeError) -> T? {
        guard let fields = try objectValue(field) else { return nil }
        var child = DoorObjectDecoder(fields, schema: field.schema, path: path + "." + field.name)
        let result = try T(door: &child)
        try child.rejectUnknownKeys()
        return result
    }

    mutating func objects<T>(_ field: DoorFieldDescriptor, decode: (inout DoorObjectDecoder) throws(DoorDecodeError) -> T) throws(DoorDecodeError) -> [T]? {
        guard let items = try objectValues(field) else { return nil }
        var results: [T] = []
        for (index, fields) in items.enumerated() {
            var child = DoorObjectDecoder(fields, schema: field.schema.objectValue?["items"] ?? .object([:]), path: "\(path).\(field.name)[\(index)]")
            results.append(try decode(&child))
            try child.rejectUnknownKeys()
        }
        return results
    }

    mutating func objects<T: DoorObjectSchema>(_ field: DoorFieldDescriptor, as type: T.Type) throws(DoorDecodeError) -> [T]? {
        try objects(field, decode: T.init(door:))
    }

    func rejectUnknownKeys() throws(DoorDecodeError) {
        if let key = remaining.keys.min() {
            throw DoorDecodeError(path: path + "." + key, accepted: "a declared argument")
        }
    }
}
