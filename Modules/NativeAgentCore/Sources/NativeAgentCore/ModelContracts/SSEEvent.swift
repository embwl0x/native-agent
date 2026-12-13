// Blueprint: | `SSEEvent.swift` | Framed server-sent event |

public struct SSEEvent: Sendable, Equatable {
    public let event: String?
    public let data: String

    public init(event: String?, data: String) {
        self.event = event
        self.data = data
    }
}
