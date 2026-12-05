import PersistenceCore
import NativeAgentShared
// Blueprint: | `JSONValue+PartCall.swift` | JSON normalization for authored part calls |

extension JSONValue {
    public init(_ value: PartFace.Value) {
        switch value {
        case .null: self = .null
        case .bool(let value): self = .bool(value)
        case .int(let value): self = .int(value)
        case .double(let value): self = .double(value)
        case .string(let value): self = .string(value)
        case .array(let values): self = .array(values.map(JSONValue.init))
        case .object(let fields): self = .object(fields.mapValues(JSONValue.init))
        }
    }
}
