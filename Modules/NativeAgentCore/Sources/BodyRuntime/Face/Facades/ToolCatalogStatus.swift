// Blueprint: | `ToolCatalogStatus.swift` | Tool availability and status words |

public enum ToolCatalogStatus: String, Sendable {
    case locked, unavailable, blocked, approval, active, available
    case unknown = "status unavailable"
}
