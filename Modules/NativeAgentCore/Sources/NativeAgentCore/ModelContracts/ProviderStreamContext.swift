// Blueprint: | `ProviderStreamContext.swift` | Trace-only provider stream capture |

public enum ProviderStreamContext {
    @TaskLocal public static var diagnosticEvent: (@Sendable (SSEEvent) -> Void)?
}
