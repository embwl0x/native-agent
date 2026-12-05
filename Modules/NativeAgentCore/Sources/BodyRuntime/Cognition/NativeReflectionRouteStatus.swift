// Blueprint: | `NativeReflectionRouteStatus.swift` | Report the configured reflection route's readiness |

public struct NativeReflectionRouteStatus: Sendable, Equatable {
    public let model: String
    public let providerReady: Bool
    public let modelKnown: Bool?
    public let detail: String

    public var isReady: Bool { providerReady && modelKnown != false }
}
