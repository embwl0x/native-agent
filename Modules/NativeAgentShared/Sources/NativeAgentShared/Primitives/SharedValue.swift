// Blueprint: | `SharedValue.swift` | `SharedValue`: a large value kept once and shared, so handing on what holds it hands on one reference; it is saved, sent and compared as the value itself |

public final class SharedValue<Value: Codable & Sendable & Equatable>: Codable, Sendable, Equatable {
    public let value: Value

    public init(_ value: Value) { self.value = value }
    public init(from decoder: any Decoder) throws { value = try Value(from: decoder) }
    public func encode(to encoder: any Encoder) throws { try value.encode(to: encoder) }

    public static func == (lhs: SharedValue, rhs: SharedValue) -> Bool { lhs === rhs || lhs.value == rhs.value }
}
