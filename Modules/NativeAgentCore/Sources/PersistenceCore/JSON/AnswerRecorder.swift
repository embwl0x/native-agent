import Foundation
// Blueprint: | `AnswerRecorder.swift` | Reads an answer struct's own decoding for its field names, types and which may be missing |

enum AnswerRecorder {
    fileprivate static let deepest = 8

    static func form(_ type: any DoorAnswer.Type) throws -> AnswerForm {
        func read<Answer: DoorAnswer>(_ type: Answer.Type) throws -> AnswerForm { try recorded(type, depth: 0).form }
        return try read(type)
    }

    fileprivate static func recorded<Value: Decodable>(_ type: Value.Type, depth: Int) throws -> (form: AnswerForm, value: Value) {
        if type == String.self, let value = "" as? Value { return (.text, value) }
        if type == Bool.self, let value = false as? Value { return (.flag, value) }
        if type == OpenAnswer.self, let value = OpenAnswer() as? Value { return (.open, value) }
        if type == JSONValue.self, let value = JSONValue.null as? Value { return (.open, value) }
        if let whole = type as? any BinaryInteger.Type, let value = zero(whole) as? Value { return (.integer, value) }
        if let real = type as? any BinaryFloatingPoint.Type, let value = zero(real) as? Value { return (.number, value) }
        if let choice = type as? any AnswerChoice.Type, let value = try choice.first(depth: depth) as? Value {
            return (.either(try choice.forms(depth: depth)), value)
        }
        let notes = AnswerNotes()
        let value = try Value(from: AnswerNoter(notes: notes, depth: depth))
        let form: AnswerForm = if let row = notes.row { .list(row) }
            else if notes.open, let field = notes.fields.first { .map(field.form) }
            else { .fields(kind: (type as? any DoorThing.Type)?.kind, notes.fields) }
        return (form, value)
    }

    private static func zero<Whole: BinaryInteger>(_ type: Whole.Type) -> Whole { 0 }
    private static func zero<Real: BinaryFloatingPoint>(_ type: Real.Type) -> Real { 0 }
}

private protocol AnswerChoice {
    static func forms(depth: Int) throws -> [AnswerForm]
    static func first(depth: Int) throws -> Self
}

extension Either: AnswerChoice {
    fileprivate static func forms(depth: Int) throws -> [AnswerForm] {
        try [AnswerRecorder.recorded(One.self, depth: depth).form, AnswerRecorder.recorded(Other.self, depth: depth).form].flatMap {
            if case .either(let forms) = $0 { forms } else { [$0] }
        }
    }

    fileprivate static func first(depth: Int) throws -> Self { .one(try AnswerRecorder.recorded(One.self, depth: depth).value) }
}

private final class AnswerNotes {
    var fields: [AnswerForm.Field] = []
    var optional: Set<String> = []
    var row: AnswerForm?
    var open = false
}

private struct AnswerNoter: Decoder {
    let notes: AnswerNotes
    let depth: Int
    var codingPath: [any CodingKey] { [] }
    var userInfo: [CodingUserInfoKey: Any] { [:] }

    func container<Key: CodingKey>(keyedBy type: Key.Type) throws -> KeyedDecodingContainer<Key> {
        KeyedDecodingContainer(AnswerFieldNotes<Key>(notes: notes, depth: depth))
    }

    func unkeyedContainer() throws -> any UnkeyedDecodingContainer {
        notes.row = .open
        return AnswerRowNotes(notes: notes, depth: depth)
    }

    func singleValueContainer() throws -> any SingleValueDecodingContainer {
        throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "An answer's fields are text, numbers, flags, lists and structs"))
    }
}

private struct AnswerFieldNotes<Key: CodingKey>: KeyedDecodingContainerProtocol {
    let notes: AnswerNotes
    let depth: Int
    var codingPath: [any CodingKey] { [] }
    var allKeys: [Key] {
        notes.open = true
        return Key(stringValue: "*").map { [$0] } ?? []
    }

    func contains(_ key: Key) -> Bool {
        notes.optional.insert(key.stringValue)
        return depth < AnswerRecorder.deepest
    }

    func decodeNil(forKey key: Key) throws -> Bool { false }

    func decode<Value: Decodable>(_ type: Value.Type, forKey key: Key) throws -> Value {
        let (form, value) = try AnswerRecorder.recorded(type, depth: depth + 1)
        notes.fields.append(.init(name: AnswerName(key.stringValue).stringValue, form: form, optional: notes.optional.contains(key.stringValue)))
        return value
    }

    private func nested() -> DecodingError {
        .dataCorrupted(.init(codingPath: [], debugDescription: "An answer declares its fields as properties"))
    }

    func nestedContainer<Inner: CodingKey>(keyedBy type: Inner.Type, forKey key: Key) throws -> KeyedDecodingContainer<Inner> { throw nested() }
    func nestedUnkeyedContainer(forKey key: Key) throws -> any UnkeyedDecodingContainer { throw nested() }
    func superDecoder() throws -> any Decoder { throw nested() }
    func superDecoder(forKey key: Key) throws -> any Decoder { throw nested() }
}

private struct AnswerRowNotes: UnkeyedDecodingContainer {
    let notes: AnswerNotes
    let depth: Int
    var currentIndex = 0
    var codingPath: [any CodingKey] { [] }
    var count: Int? { nil }
    var isAtEnd: Bool { currentIndex > 0 || depth >= AnswerRecorder.deepest }

    mutating func decodeNil() throws -> Bool { false }

    mutating func decode<Value: Decodable>(_ type: Value.Type) throws -> Value {
        let (form, value) = try AnswerRecorder.recorded(type, depth: depth + 1)
        notes.row = form
        currentIndex += 1
        return value
    }

    private func nested() -> DecodingError {
        .dataCorrupted(.init(codingPath: [], debugDescription: "An answer's rows are values"))
    }

    mutating func nestedContainer<Inner: CodingKey>(keyedBy type: Inner.Type) throws -> KeyedDecodingContainer<Inner> { throw nested() }
    mutating func nestedUnkeyedContainer() throws -> any UnkeyedDecodingContainer { throw nested() }
    mutating func superDecoder() throws -> any Decoder { throw nested() }
}
