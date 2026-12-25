import Foundation
// Blueprint: | `ZoneThing+Reading.swift` | A body is read field by field by its own type: a field that is missing or of another shape is left empty, a list keeps its positions, and only what is no JSON object at all cannot be read |

extension ZoneThing {
    public func read<Body: Decodable>(_ type: Body.Type = Body.self) throws -> Body { try Self.read(type, body) }

    static func read<Body: Decodable>(_ type: Body.Type, _ text: String) throws -> Body {
        let decoder = JSONDecoder()
        decoder.userInfo[ChatMessageMetadata.partly] = true
        return try decoder.decode(type, from: Data(text.utf8))
    }
}

extension KeyedDecodingContainer {
    func known<Value: Decodable>(_ key: Key, as type: Value.Type = Value.self) -> Value? { try? decode(type, forKey: key) }

    func list<Value: Decodable>(_ key: Key, of type: Value.Type) -> [Value?]? {
        known(key, as: [ZoneEntry<Value>].self)?.map(\.value)
    }
}

private struct ZoneEntry<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws { value = try? decoder.singleValueContainer().decode(Value.self) }
}
