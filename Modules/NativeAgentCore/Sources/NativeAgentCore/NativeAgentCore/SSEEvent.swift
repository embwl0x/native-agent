// Blueprint: | `SSEEvent.swift` | Framed server-sent event |

public struct SSEEvent: Sendable, Equatable {
    /// The last `event:` field seen for this event, or nil if the event had none. Resets between events — a data-only frame following a named one does NOT
    /// inherit the previous name.
    public let event: String?
    /// The `data:` payload; multiple `data:` lines join with "\n" per spec.
    public let data: String

    public init(event: String?, data: String) {
        self.event = event
        self.data = data
    }
}
