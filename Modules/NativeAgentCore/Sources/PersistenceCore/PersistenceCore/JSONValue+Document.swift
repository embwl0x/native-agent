import Foundation
// Blueprint: | `JSONValue+Document.swift` | Decode exact stored documents and describe differences |


extension JSONValue {
    public struct ShapeError: Error, CustomStringConvertible {
        public let description: String
        public init(description: String) { self.description = description }
    }

    package func decoded<T: Decodable>(as type: T.Type) throws -> T {
        try JSONValueDecoder(value: self, path: [], reads: nil).decode(type)
    }

    /// Check every named field so misspellings cannot silently disappear during decoding.
    public func decodedExactly<T: Decodable>(as type: T.Type) throws(ShapeError) -> T {
        let reads = JSONKeyReads()
        let result: T
        do { result = try JSONValueDecoder(value: self, path: [], reads: reads).decode(type) }
        catch { throw ShapeError(description: Self.describe(error)) }
        if let path = reads.firstUnread { throw ShapeError(description: "it has no field \(path)") }
        return result
    }

    public static func describe(_ error: Error) -> String {
        guard let error = error as? DecodingError else { return error.localizedDescription }
        func path(_ context: DecodingError.Context, _ key: CodingKey? = nil) -> String {
            (context.codingPath + (key.map { [$0] } ?? [])).map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }.joined(separator: ".")
        }
        switch error {
        case .keyNotFound(let key, let context): return "missing " + path(context, key)
        case .typeMismatch(_, let context), .valueNotFound(_, let context): return path(context) + " has the wrong type"
        case .dataCorrupted(let context): return context.codingPath.isEmpty ? "not JSON" : path(context) + ": " + context.debugDescription
        @unknown default: return error.localizedDescription
        }
    }

    public var digest: String {
        get throws {
            String(try serializedSHA256().prefix(16))
        }
    }

    public static func differences(_ old: JSONValue, _ new: JSONValue, path: String = "") -> [String] {
        guard case .object(let before) = old, case .object(let after) = new else { return old == new ? [] : [String(path.dropLast())] }
        return Set(before.keys).union(after.keys).sorted().flatMap { differences(before[$0] ?? .null, after[$0] ?? .null, path: path + $0 + ".") }
    }
}

private enum JSONField: CodingKey, Hashable, Comparable {
    case name(String), index(Int)

    init(stringValue: String) { self = .name(stringValue) }
    init(intValue: Int) { self = .index(intValue) }
    var stringValue: String {
        switch self {
        case .name(let key): key
        case .index(let index): "Index \(index)"
        }
    }
    var intValue: Int? {
        if case .index(let index) = self { index } else { nil }
    }
}

private final class JSONKeyReads {
    var remaining: [[JSONField]: Set<String>] = [:]

    var firstUnread: String? {
        let paths = remaining.compactMap { path, keys in keys.min().map { path + [.name($0)] } }
        guard let path = paths.min(by: { $0.lexicographicallyPrecedes($1) }) else { return nil }
        return path.enumerated().map { offset, component in
            switch component {
            case .name(let name): (offset == 0 ? "" : ".") + name
            case .index(let index): "[\(index)]"
            }
        }.joined()
    }
}

private struct JSONValueDecoder: Decoder, SingleValueDecodingContainer {
    let value: JSONValue
    let path: [JSONField]
    let reads: JSONKeyReads?

    var codingPath: [any CodingKey] { path }
    var userInfo: [CodingUserInfoKey: Any] { [:] }

    func child(_ field: JSONField, _ value: JSONValue) -> Self {
        Self(value: value, path: path + [field], reads: reads)
    }

    func mismatch(_ type: Any.Type) -> DecodingError {
        let context = DecodingError.Context(codingPath: codingPath, debugDescription: "Expected \(type)")
        return decodeNil() ? .valueNotFound(type, context) : .typeMismatch(type, context)
    }

    func container<Key: CodingKey>(keyedBy type: Key.Type) throws -> KeyedDecodingContainer<Key> {
        guard case .object(let fields) = value else { throw mismatch([String: JSONValue].self) }
        if let reads, reads.remaining[path] == nil { reads.remaining[path] = Set(fields.keys) }
        return KeyedDecodingContainer(JSONKeyedValues<Key>(decoder: self, fields: fields))
    }

    func unkeyedContainer() throws -> any UnkeyedDecodingContainer {
        guard case .array(let elements) = value else { throw mismatch([JSONValue].self) }
        return JSONArrayValues(decoder: self, elements: elements)
    }

    func singleValueContainer() -> any SingleValueDecodingContainer { self }
    func decodeNil() -> Bool { if case .null = value { true } else { false } }

    func decode(_ type: Bool.Type) throws -> Bool {
        guard case .bool(let flag) = value else { throw mismatch(type) }
        return flag
    }

    func decode(_ type: String.Type) throws -> String {
        guard case .string(let text) = value else { throw mismatch(type) }
        return text
    }

    private var invalidNumber: DecodingError {
        .dataCorrupted(.init(codingPath: [], debugDescription: "Unrepresentable JSON number"))
    }

    func decode(_ type: Double.Type) throws -> Double {
        switch value {
        case .int(let number): return Double(number)
        case .double(let number):
            guard number.isFinite else { throw invalidNumber }
            return number
        default: throw mismatch(type)
        }
    }

    func decode(_ type: Float.Type) throws -> Float {
        switch value {
        case .int(let number): return Float(number)
        case .double(let number):
            guard let result = Float(String(number)), result.isFinite, result != 0 || number == 0 else { throw invalidNumber }
            return result
        default: throw mismatch(type)
        }
    }

    private func decimal() throws -> Decimal {
        switch value {
        case .int(let number): return Decimal(number)
        case .double(let number):
            guard number.isFinite, let result = Decimal(string: String(number), locale: Locale(identifier: "en_US_POSIX")),
                  !result.isNaN else { throw invalidNumber }
            return result
        default: throw mismatch(Decimal.self)
        }
    }

    private func integer<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
        let number: T?
        switch value {
        case .int(let value): number = T(exactly: value)
        case .double(let value) where value.magnitude >= 0x1p53:
            number = try T(decimal().description)
        case .double(let value): number = T(exactly: value)
        default: throw mismatch(type)
        }
        guard let number else { throw invalidNumber }
        return number
    }
    func decode(_ type: Int.Type) throws -> Int { try integer(type) }
    func decode(_ type: Int8.Type) throws -> Int8 { try integer(type) }
    func decode(_ type: Int16.Type) throws -> Int16 { try integer(type) }
    func decode(_ type: Int32.Type) throws -> Int32 { try integer(type) }
    func decode(_ type: Int64.Type) throws -> Int64 { try integer(type) }
    func decode(_ type: Int128.Type) throws -> Int128 { try integer(type) }
    func decode(_ type: UInt.Type) throws -> UInt { try integer(type) }
    func decode(_ type: UInt8.Type) throws -> UInt8 { try integer(type) }
    func decode(_ type: UInt16.Type) throws -> UInt16 { try integer(type) }
    func decode(_ type: UInt32.Type) throws -> UInt32 { try integer(type) }
    func decode(_ type: UInt64.Type) throws -> UInt64 { try integer(type) }
    func decode(_ type: UInt128.Type) throws -> UInt128 { try integer(type) }

    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        if type == Data.self {
            guard let data = Data(base64Encoded: try decode(String.self)) else {
                throw DecodingError.dataCorruptedError(in: self, debugDescription: "Encountered Data is not valid Base64.")
            }
            return data as! T
        }
        if type == URL.self {
            guard let url = URL(string: try decode(String.self)) else {
                throw DecodingError.dataCorruptedError(in: self, debugDescription: "Invalid URL string.")
            }
            return url as! T
        }
        if type == Decimal.self { return try decimal() as! T }
        return try T(from: self)
    }
}

private struct JSONKeyedValues<Key: CodingKey>: KeyedDecodingContainerProtocol {
    let decoder: JSONValueDecoder
    let fields: [String: JSONValue]
    var codingPath: [any CodingKey] { decoder.codingPath }
    var allKeys: [Key] { fields.keys.compactMap(Key.init(stringValue:)) }

    private func consume(_ key: some CodingKey) -> JSONValue? {
        decoder.reads?.remaining[decoder.path]?.remove(key.stringValue)
        return fields[key.stringValue]
    }

    private func child(_ key: Key) throws -> JSONValueDecoder {
        guard let value = consume(key) else {
            throw DecodingError.keyNotFound(key, .init(codingPath: codingPath, debugDescription: "Missing \(key.stringValue)"))
        }
        return decoder.child(.name(key.stringValue), value)
    }

    func contains(_ key: Key) -> Bool { consume(key) != nil }
    func decodeNil(forKey key: Key) throws -> Bool { try child(key).decodeNil() }
    func decode<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T { try child(key).decode(type) }
    func decodeIfPresent<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T? {
        guard let value = consume(key), value != .null else { return nil }
        return try decoder.child(.name(key.stringValue), value).decode(type)
    }
    func nestedContainer<K: CodingKey>(keyedBy type: K.Type, forKey key: Key) throws -> KeyedDecodingContainer<K> {
        try child(key).container(keyedBy: type)
    }
    func nestedUnkeyedContainer(forKey key: Key) throws -> any UnkeyedDecodingContainer { try child(key).unkeyedContainer() }
    func superDecoder() -> any Decoder { parent(JSONField.name("super")) }
    func superDecoder(forKey key: Key) -> any Decoder { parent(key) }
    private func parent(_ key: some CodingKey) -> JSONValueDecoder {
        decoder.child(.name(key.stringValue), consume(key) ?? .null)
    }
}

private struct JSONArrayValues: UnkeyedDecodingContainer {
    let decoder: JSONValueDecoder
    let elements: [JSONValue]
    var currentIndex = 0
    var codingPath: [any CodingKey] { decoder.codingPath }
    var count: Int? { elements.count }
    var isAtEnd: Bool { currentIndex == elements.count }

    private func next() throws -> JSONValueDecoder {
        let index = JSONField.index(currentIndex)
        guard !isAtEnd else {
            throw DecodingError.valueNotFound(JSONValue.self, .init(codingPath: codingPath + [index], debugDescription: "Unkeyed container is at end"))
        }
        return decoder.child(index, elements[currentIndex])
    }

    mutating func decodeNil() throws -> Bool {
        guard try next().decodeNil() else { return false }
        currentIndex += 1
        return true
    }

    mutating func decode<T: Decodable>(_ type: T.Type) throws -> T {
        let value = try next().decode(type)
        currentIndex += 1
        return value
    }

    mutating func nestedContainer<K: CodingKey>(keyedBy type: K.Type) throws -> KeyedDecodingContainer<K> {
        let container = try next().container(keyedBy: type)
        currentIndex += 1
        return container
    }

    mutating func nestedUnkeyedContainer() throws -> any UnkeyedDecodingContainer {
        let container = try next().unkeyedContainer()
        currentIndex += 1
        return container
    }

    mutating func superDecoder() throws -> any Decoder {
        let child = try next()
        currentIndex += 1
        return child
    }
}
