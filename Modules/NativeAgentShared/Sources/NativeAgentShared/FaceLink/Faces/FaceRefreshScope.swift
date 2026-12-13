// Blueprint: | `FaceRefreshScope.swift` | Scope for a renderer feed refresh |

public enum FaceRefreshScope: Codable, Sendable, Equatable {
    case all
    case page(String)
    case session(String)
    case panel(String)
    case settings
}
