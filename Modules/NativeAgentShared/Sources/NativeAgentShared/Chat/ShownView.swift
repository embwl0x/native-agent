import Foundation
// Blueprint: | `ShownView.swift` | A view shown in a conversation: `ShownView`, what the row of the show names (the pane, that one showing and its title), `ViewHost`, where a view out of its conversation stands (the desktop, the Work pane, or the HUD's card, where it rests as its line), and `ViewDrawing`, that showing's still as the conversation keeps it (its face at rest, its glass, when it was drawn and when it ended, no end while it is live, and why it could not come back when it is kept closed, never on disk), at most `byteLimit` on disk, and `ViewAsk`, what the place asks of it: to be seen, opened again after a failed return, or let go; or what the user did with its line: `read` or `sentBack` with the exact line seen and, when put back, the tone it came out for |

public enum ViewHost: String, Codable, Sendable { case desktop, work, card }

public enum ViewAsk: Codable, Sendable, Equatable {
    case sight, open, letGo
    case read(ViewLine)
    case sentBack(ViewLine, was: PartFace.Tone)
}

public struct ShownView: Codable, Hashable, Sendable {
    public var pane: String
    public var showing: String
    public var title: String
    public init(pane: String, showing: String, title: String) {
        self.pane = pane
        self.showing = showing
        self.title = title
    }
}

public struct ViewDrawing: Codable, Equatable, Sendable {
    public static let byteLimit = 2 * 1024 * 1024

    public var session: String
    public var view: ShownView
    public var at: Date
    public var ended: Date?
    public var face: PartFace
    public var glass: GlassLook?
    public var fault: String?
    public init(session: String, view: ShownView, at: Date, ended: Date? = nil, face: PartFace, glass: GlassLook? = nil, fault: String? = nil) {
        self.session = session
        self.view = view
        self.at = at
        self.ended = ended
        self.face = face
        self.glass = glass
        self.fault = fault
    }

    public var page: String { PageFaceKey.pane(session, view.pane) }

    public static func missing(_ view: ShownView) -> String {
        "The last drawing of \u{201C}\(view.title)\u{201D} is missing or could not be read."
    }

    public func names(_ view: ShownView, in session: String) -> Bool {
        self.session == session && self.view.showing == view.showing && self.view.pane == view.pane
    }
}
