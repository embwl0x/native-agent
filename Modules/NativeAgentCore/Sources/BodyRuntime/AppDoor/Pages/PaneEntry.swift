import NativeAgentShared
import PersistenceCore
// Blueprint: | `PaneEntry.swift` | `PaneEntry`: one pane of the agent's as every pane action takes and answers it; `PaneSpace`, `PaneSpot`, `PaneGlass`: the room its windows stand in, said by pane.show, pane.hide, pane.room (`PaneRooms`) and hud.set (`HUDSet`) |

struct PaneEntry: DoorThing {
    static let kind = "pane"
    static let identity = "pane"

    var pane: String?
    var revision: String?
    var drew: Bool?
    var broke: Broke?
    var presentation: String?
    var paneState: String?
    var title: String?
    var fault: String?
    var frame: PaneSpot?
    var held: String?
    var settled: Bool?
    var settings: Settings?
    var shows: Piece?
    var heldAs: String?
    var sinceTried: SinceTried?
    var tried: Bool?
    var requested: JSONValue?
    var drawings: [Drawing]?
    var image: Bool?
    var imagePixels: Bool?
    var name: String?
    var page: String?
    var surface: String?
    var width: Double?
    var pixelWidth: Int?
    var pixelHeight: Int?
    var onScreen: Bool?
    var drawnFrom: Double?
    var drawnTo: Double?
    var drawnOf: Double?
    var drawnHasMore: Bool?
    var declaration: JSONValue?
    var declarationMasked: Bool?
    var declarationNote: String?
    var views: [View]?
    var viewsUnread: String?
    var closedAt: String?
    var glass: PaneGlass?
    var room: PaneSpace?

    init(_ pane: String = "") { self.pane = pane.isEmpty ? nil : pane }

    struct Drawing: Codable, Sendable {
        let width: Double?
        let surface: String?
        let name: String?
        let nextCall: JSONValue?
        let error: String?
    }

    struct Broke: Codable, Sendable {
        let cause: String
        let mend: String
    }

    struct Settings: Codable, Sendable {
        let stand: [String]
        let fresh: [String: String]
    }

    struct Piece: Codable, Sendable {
        let confirmed: Bool
        let ref: String?
        let version: Int?
        let newest: Int?
        let pickedByUser: Bool?
    }

    struct SinceTried: Codable, Sendable {
        let tried: String
        let changed: [String]
        let draws: Draws
    }

    struct Draws: Codable, Sendable {
        let moved: [String]
        let new: [String]
        let gone: [String]
        let refused: [String: String]
        let admitted: [String]
        let head: Bool
    }

    struct View: Codable, Sendable {
        let key: String
        let shown: String
        var failure: String?
        var medium: String?
        var url: String?
        var title: String?
        var text: String?
    }
}

struct PaneSpot: Codable, Sendable {
    let name: String
    let x: Double
    let y: Double
    let width: Double
    let height: Double
    let display: String
    let onScreen: Bool
    let sessionID: String?
    let glass: PaneGlass?
    let issue: String?
}

struct PaneSpace: Codable, Sendable {
    let surface: String
    let displays: [PaneSpot]
    let hud: [PaneSpot]
    let panes: [PaneSpot]
    let front: [PaneSpot]?
}

struct PaneRooms: DoorAnswer {
    var panes: [PaneEntry]
    var closed: [PaneEntry]
    var room: PaneSpace
    var glass: PaneGlass
    var restoreNotes: [String]?
}

struct HUDSet: DoorAnswer {
    var chat: String?
    var locked: Bool?
    var glass: PaneGlass?
    var room: PaneSpace?
}

struct PaneGlass: Codable, Sendable {
    let asked: Asked?
    let drawn: Drawn
    let source: String?

    struct Asked: Codable, Sendable {
        let tint: String?
        let clearness: Double?
    }

    struct Drawn: Codable, Sendable {
        let tint: String
        let clearness: Double
        let contrast: Double
        let secondaryContrast: Double
        let edge: Double
        let edgedContrast: Double
        let edgedSecondaryContrast: Double
        let edgeCarries: Bool
        let solid: Bool
        let solidContrast: Double
    }

    init(_ look: GlassLook?, solid: Bool = false, source: String? = nil) {
        let drawn = (look ?? GlassLook()).drawn
        let tenth = { (value: Double) in (value * 10).rounded(.down) / 10 }
        let hundredth = { (value: Double) in (value * 100).rounded() / 100 }
        asked = look.map { Asked(tint: $0.tint, clearness: $0.clearness) }
        self.drawn = Drawn(tint: drawn.hex, clearness: hundredth(drawn.clearness), contrast: tenth(drawn.primary),
                           secondaryContrast: tenth(drawn.secondary), edge: hundredth(drawn.edge), edgedContrast: tenth(drawn.edgedPrimary),
                           edgedSecondaryContrast: tenth(drawn.edgedSecondary), edgeCarries: drawn.edgeCarries, solid: solid,
                           solidContrast: tenth(drawn.solidPrimary))
        self.source = source
    }
}
