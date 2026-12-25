// Blueprint: | `FaceRefreshScope.swift` | Scope for a renderer feed refresh |

public enum FaceRefreshScope: Codable, Sendable, Hashable {
    case all
    case page(String)
    case panel(String)
    case settings
}
