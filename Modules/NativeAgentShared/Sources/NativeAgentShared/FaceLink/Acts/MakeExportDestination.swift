// Blueprint: | `MakeExportDestination.swift` | Where a Make piece is saved: the conversation's project folder, a place the user picked, or only the question which folder the project has |

public enum MakeExportDestination: Codable, Sendable, Equatable {
    case place(session: String)
    case project(session: String)
    case chosen(directory: ResourceGrant, name: String)
}
