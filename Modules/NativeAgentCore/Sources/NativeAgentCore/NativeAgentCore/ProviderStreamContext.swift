// Blueprint: | `ProviderStreamContext.swift` | Trace-only provider stream capture |

/// Raw event capture is trace-only; no routing or decision reads it.
public enum ProviderStreamContext {
    @TaskLocal public static var diagnosticEvent: (@Sendable (SSEEvent) -> Void)?
}
