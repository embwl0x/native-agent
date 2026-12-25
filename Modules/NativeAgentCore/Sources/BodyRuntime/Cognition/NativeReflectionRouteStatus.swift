// Blueprint: | `NativeReflectionRouteStatus.swift` | Report the configured reflection route's readiness |

public struct NativeReflectionRouteStatus: Sendable, Equatable {
    public let model: String
    public let providerReady: Bool
    public let modelAdmitted: Bool
    public let detail: String
    public var modelName: String? = nil

    public var isReady: Bool { providerReady && modelAdmitted }
}
