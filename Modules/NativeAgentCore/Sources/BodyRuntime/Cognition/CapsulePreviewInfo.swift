// Blueprint: | `CapsulePreviewInfo.swift` | Identify the cognitive capsule preview's source |

public struct CapsulePreviewInfo: Sendable {
    public enum Source: Sendable { case liveInjected, synthetic }
    public var source: Source
    public var userMessage: String?
}
