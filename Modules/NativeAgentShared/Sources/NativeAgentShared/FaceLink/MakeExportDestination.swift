// Blueprint: | `MakeExportDestination.swift` | Typed destination for a Make export |

public enum MakeExportDestination: Codable, Sendable, Equatable {
    case project(session: String)
    case chosen(directory: ResourceGrant, name: String)
}
