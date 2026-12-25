import Foundation
// Blueprint: | `PaneRoom.swift` | The agent's pane windows as the window process places them: what the agent asks of one (open it, close it or all of a conversation's, a named place, a point, a size, the presentation revision a show published, whether it comes back quietly, the host it is out to, which alone gives it a window, and the pages a close puts back in their conversations, whose windows keep their frames) with the accepted values, and the room it answers with: each display's visible frame, the HUD's own panes, the agent's panes (each with its own glass look, when it has one, and what keeps it from drawing, when something does) and the frontmost app's windows (app name and frame; nil when unreadable), in points from the main display's top-left, y down, with the HUD's glass as the window resolved it, whether Reduce Transparency draws it solid, why a show's height is not settled when it is not, which part of a place and size asked was held and why when one was, the last place and size it accepted for the pane (`accepted`), and where the window presents each pane asked about (the shown pane, or every pane a room read names, each with the host it is out to, `Standing`; `Presentation`, from the presentation the window has mounted: visible, drawing, in its conversation out of sight, in a conversation not open, held, held for another conversation, waiting for Advanced, closed by the user, closed, folded to an orb, covered or unable to draw, in the window's words) |

public struct PaneRoom: Codable, Sendable, Equatable {
    public static let widths: ClosedRange<Double> = 160...8000
    public static let heights: ClosedRange<Double> = 100...8000
    public static let positions: ClosedRange<Double> = -20000...20000
    public static let card = "card"
    public static let places = ["center", "left", "right", "top", "bottom", "top_left", "top_right", "bottom_left", "bottom_right"]

    public struct Standing: Codable, Sendable, Equatable {
        public var id: String
        public var host: ViewHost?
        public init(id: String, host: ViewHost?) {
            self.id = id
            self.host = host
        }
    }

    public struct Ask: Codable, Sendable, Equatable {
        public var session: String
        public var id: String
        public var turn: String?
        public var close: Bool
        public var place: String?
        public var x: Double?
        public var y: Double?
        public var width: Double?
        public var height: Double?
        public var revision: String?
        public var quiet: Bool?
        public var panes: [Standing]?
        public var host: ViewHost?
        public var returned: [String]?
        public init(session: String, id: String, turn: String?, close: Bool, place: String?, x: Double?, y: Double?, width: Double?,
                    height: Double?, revision: String? = nil, quiet: Bool? = nil, panes: [Standing]? = nil,
                    host: ViewHost? = nil, returned: [String]? = nil) {
            self.session = session
            self.id = id
            self.turn = turn
            self.close = close
            self.place = place
            self.x = x
            self.y = y
            self.width = width
            self.height = height
            self.revision = revision
            self.quiet = quiet
            self.panes = panes
            self.host = host
            self.returned = returned
        }

        public var moves: Bool { place != nil || x != nil || y != nil || width != nil || height != nil }
    }

    public struct Spot: Codable, Sendable, Equatable {
        public var name: String
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double
        public var display: String
        public var onScreen: Bool
        public var conversation: String?
        public var glass: GlassLook?
        public var issue: String?
        public init(name: String, x: Double, y: Double, width: Double, height: Double, display: String, onScreen: Bool,
                    conversation: String? = nil, glass: GlassLook? = nil, issue: String? = nil) {
            self.name = name
            self.x = x
            self.y = y
            self.width = width
            self.height = height
            self.display = display
            self.onScreen = onScreen
            self.conversation = conversation
            self.glass = glass
            self.issue = issue
        }
    }

    public struct Presentation: Codable, Sendable, Equatable {
        public static let visible = "visible"
        public static let inConversation = "in_conversation"
        public var pane: String
        public var state: String
        public var words: String
        public init(pane: String, state: String, words: String) {
            self.pane = pane
            self.state = state
            self.words = words
        }
    }

    public var surface: String
    public var displays: [Spot]
    public var hud: [Spot]
    public var panes: [Spot]
    public var front: [Spot]?
    public var glass: GlassLook?
    public var solid: Bool?
    public var unsettled: String?
    public var held: String?
    public var accepted: Ask?
    public var presentations: [Presentation]?
    public init(surface: String, displays: [Spot], hud: [Spot], panes: [Spot], front: [Spot]?, glass: GlassLook? = nil, solid: Bool? = nil,
                unsettled: String? = nil, held: String? = nil, accepted: Ask? = nil, presentations: [Presentation]? = nil) {
        self.surface = surface
        self.displays = displays
        self.hud = hud
        self.panes = panes
        self.front = front
        self.glass = glass
        self.solid = solid
        self.unsettled = unsettled
        self.held = held
        self.accepted = accepted
        self.presentations = presentations
    }
}
