import Foundation
// Blueprint: | `PaneDrawRequest.swift` | The agent's ask to see its own pane or kept page: the face and levers to draw, which pane of the conversation it is and the host it is out to (none in its conversation), the surface whose look it takes (its conversation, the HUD or the Work pane), its width (`PaneRoom.widths`), how far down the whole of it to begin (`from`, none for a first look), the pane's own glass look and the turn that asks, so the window can say the user closed the Work pane in it |

public struct PaneDrawRequest: Codable, Sendable, Equatable {
    public static let conversation = "conversation"
    public static let surfaces = [conversation, "hud", "window"]

    public var face: PartFace
    public var levers: [PartFace.Section]
    public var title: String
    public var session: String?
    public var pane: String?
    public var host: ViewHost?
    public var page: String?
    public var surface: String?
    public var width: Double?
    public var glass: GlassLook?
    public var turn: String?
    public var from: Double?
    public init(face: PartFace, levers: [PartFace.Section], title: String, session: String?, pane: String?, host: ViewHost? = nil, page: String?, surface: String?,
                width: Double?, glass: GlassLook? = nil, turn: String? = nil, from: Double? = nil) {
        self.face = face
        self.levers = levers
        self.title = title
        self.session = session
        self.pane = pane
        self.host = host
        self.page = page
        self.surface = surface
        self.width = width
        self.glass = glass
        self.turn = turn
        self.from = from
    }
}
