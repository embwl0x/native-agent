import Foundation
// Blueprint: | `SceneReport.swift` | Renderer scene presence and geometry report |

public struct SceneReport: Codable, Sendable, Equatable {
    public var connection: UUID
    public var id: UUID
    public var destination: FaceDestination?
    public var composerSession: String?
    public var selectedSession: String?
    public var mounted: Bool
    public init(connection: UUID, id: UUID, destination: FaceDestination?,
                composerSession: String?, selectedSession: String?, mounted: Bool) {
        self.connection = connection
        self.id = id
        self.destination = destination
        self.composerSession = composerSession
        self.selectedSession = selectedSession
        self.mounted = mounted
    }
}
