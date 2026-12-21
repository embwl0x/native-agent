import Foundation
// Blueprint: | `FaceDemand.swift` | Typed on-demand renderer reading |

public enum FaceDemand: Codable, Sendable, Equatable {
    case key(FaceKey)
    case pageAhead(String)
    case composer(session: String)
    case palette(view: UUID, query: String)
    case sessionSearch(view: UUID, query: String)
    case deskPalette(view: UUID, query: String)
    case agentScreen(room: String, scope: String?)
}
