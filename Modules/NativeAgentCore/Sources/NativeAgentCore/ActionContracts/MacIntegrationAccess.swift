// Blueprint: | `MacIntegrationAccess.swift` | `MacIntegrationAccess`, `MacIntegrationPermissionMode`: a tool's declared integration and axis |

public enum MacIntegrationPermissionMode: String, Sendable, Codable {
    case read
    case write
}

public struct MacIntegrationAccess: Sendable, Equatable {
    public let integration: String
    public let mode: MacIntegrationPermissionMode

    public init(_ integration: String, _ mode: MacIntegrationPermissionMode) {
        self.integration = integration
        self.mode = mode
    }
}
