import Observation
// Blueprint: | `ChatStreamingTailBox.swift` | Live streaming tail and its settled content |

@MainActor
@Observable
public final class ChatStreamingTailBox {
    public init() {}
    public var content: String?
}
