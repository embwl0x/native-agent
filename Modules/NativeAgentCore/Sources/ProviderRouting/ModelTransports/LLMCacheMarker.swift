import PersistenceCore
// Blueprint: | `LLMCacheMarker.swift` | Provider prompt cache marker facts |

public struct LLMCacheMarker: Sendable, Equatable {
    public let position: String
    public let ttl: String

    public init(position: String, ttl: String) {
        self.position = position
        self.ttl = ttl
    }

    var json: JSONValue {
        .object(["position": .string(position), "ttl": .string(ttl)])
    }
}
