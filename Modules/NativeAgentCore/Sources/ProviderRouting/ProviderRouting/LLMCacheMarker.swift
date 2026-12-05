import PersistenceCore
// Blueprint: | `LLMCacheMarker.swift` | Provider prompt cache marker facts |

/// Cache marker positions and TTLs from the finished request body, never prompt bytes. Anthropic renders tools → system → messages; longer TTLs must
/// precede shorter ones.
public struct LLMCacheMarker: Sendable, Equatable {
    public let position: String
    /// `"1h"` for extended TTL; `"5m"` names the wire's absent-`ttl` default.
    public let ttl: String

    public init(position: String, ttl: String) {
        self.position = position
        self.ttl = ttl
    }

    var json: JSONValue {
        .object(["position": .string(position), "ttl": .string(ttl)])
    }
}
