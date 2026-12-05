import PersistenceCore
import NativeAgentShared
// Blueprint: | `PartFace+Value.swift` | Face value projection from authored content |

extension PartFace.Value {
    public init(_ json: JSONValue) {
        switch json {
        case .null: self = .null
        case .bool(let value): self = .bool(value)
        case .int(let value): self = .int(value)
        case .double(let value): self = .double(value)
        case .string(let value): self = .string(value)
        case .array(let values): self = .array(values.map(PartFace.Value.init))
        case .object(let fields): self = .object(fields.mapValues(PartFace.Value.init))
        }
    }
}
