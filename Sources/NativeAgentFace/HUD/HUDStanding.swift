import AppKit
import ColorSync
import NativeAgentShared
// Blueprint: | `HUDStanding.swift` | `HUDStanding`: what the user would want back of one pane: its spot (`HUDSpot`: the frame they like, the edges it is snapped to, the display by its own identity and that display's usable room when it was chosen), its glass, whether its size was given, whether it is folded, and its orb's own spot until the pane is next moved whole. The frame on screen is worked out from it and the displays there are now (`placed`): exactly the frame while the display's room is unchanged, else its snapped edges and the same share of the free space on every other axis, a height that is not the liked one kept from the edge it rests on, all of it fitted; a display that is away borrows the pane to the first display and nothing is written back; a record from before displays had an identity goes by its display number, else to the display its frame lies on (`home`) |

struct HUDSpot: Codable, Equatable {
    var frame: CGRect
    var edges: [NSRectEdge.RawValue]
    var display: UInt32?
    var screen: String?
    var room: CGRect?

    @MainActor init(_ frame: NSRect, edges: Set<NSRectEdge>? = nil, on screen: NSScreen?) {
        self.frame = frame
        self.edges = Self.stored(edges ?? HUDMotion.flushEdges(frame, in: screen?.visibleFrame ?? frame))
        self.screen = screen?.identity
        room = screen?.visibleFrame
    }

    private static func stored(_ edges: Set<NSRectEdge>) -> [NSRectEdge.RawValue] { edges.map(\.rawValue).sorted() }

    var edgeSet: Set<NSRectEdge> { Set(edges.compactMap(NSRectEdge.init(rawValue:))) }
    var low: Bool { edges.contains(NSRectEdge.minY.rawValue) && !edges.contains(NSRectEdge.maxY.rawValue) }

    @MainActor var home: NSScreen? {
        if let screen { return NSScreen.screens.first { $0.identity == screen } }
        if let display, let own = NSScreen.screens.first(where: { $0.displayID == display }) { return own }
        return HUDController.screen(containing: WindowFrame.onScreen(frame))
    }

    @MainActor var visible: NSRect? { (home ?? NSScreen.screens.first)?.visibleFrame }

    @MainActor func placed(_ size: NSSize? = nil, up: Bool? = nil, on other: NSScreen? = nil) -> NSRect {
        guard let visible = other?.visibleFrame ?? visible else { return frame }
        return within(visible, size: size, up: up)
    }

    private func within(_ visible: NSRect, size: NSSize?, up: Bool?) -> NSRect {
        let edges = edgeSet
        let least = NSSize(width: min(frame.width, visible.width), height: min(frame.height, visible.height))
        var at = NSRect(origin: frame.origin, size: least)
        if let room, room != visible {
            at.origin.x = visible.minX + (Self.share(frame.minX - room.minX, of: room.width - frame.width) * (visible.width - least.width)).rounded()
            at.origin.y = visible.minY + (Self.share(frame.minY - room.minY, of: room.height - frame.height) * (visible.height - least.height)).rounded()
        }
        if edges.contains(.minX) { at.origin.x = visible.minX } else if edges.contains(.maxX) { at.origin.x = visible.maxX - least.width }
        if edges.contains(.maxY) { at.origin.y = visible.maxY - least.height } else if edges.contains(.minY) { at.origin.y = visible.minY }
        if let size {
            let asked = NSSize(width: min(size.width, visible.width), height: min(size.height, visible.height))
            at = NSRect(x: edges.contains(.maxX) && !edges.contains(.minX) ? at.maxX - asked.width : at.minX,
                        y: up ?? low ? at.minY : at.maxY - asked.height, width: asked.width, height: asked.height)
        }
        return WindowFrame.fit(at, in: visible)
    }

    private static func share(_ offset: CGFloat, of free: CGFloat) -> CGFloat {
        free > 0 ? min(max(offset / free, 0), 1) : 0
    }

    @MainActor func folded(from size: NSSize) -> HUDSpot {
        guard let room = room ?? visible else { return self }
        let at = within(room, size: size, up: nil), orb = HUDPanel.orb
        var spot = self
        spot.room = room
        spot.frame = NSRect(x: at.midX < room.midX ? at.minX : at.maxX - orb.width, y: at.midY < room.midY ? at.minY : at.maxY - orb.height,
                            width: orb.width, height: orb.height)
        spot.edges = Self.stored(HUDMotion.flushEdges(spot.frame, in: room))
        return spot
    }

    @MainActor func following(_ orb: HUDSpot) -> HUDSpot {
        let room = orb.room ?? orb.frame
        var spot = orb
        spot.frame = NSRect(x: orb.frame.midX < room.midX ? orb.frame.minX : orb.frame.maxX - frame.width,
                            y: orb.frame.midY < room.midY ? orb.frame.minY : orb.frame.maxY - frame.height, width: frame.width, height: frame.height)
        return spot
    }
}

struct HUDStanding: Equatable {
    var spot: HUDSpot
    var glass: GlassLook?
    var sized: Bool?
    var orb: HUDSpot?
    var folded: Bool?

    @MainActor mutating func fold(from size: NSSize) {
        orb = orb ?? spot.folded(from: size)
        folded = true
    }
}

extension HUDStanding: Codable {
    private enum CodingKeys: String, CodingKey { case glass, sized, orb, folded }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self.init(spot: try HUDSpot(from: decoder), glass: try fields.decodeIfPresent(GlassLook.self, forKey: .glass),
                  sized: try fields.decodeIfPresent(Bool.self, forKey: .sized), orb: try fields.decodeIfPresent(HUDSpot.self, forKey: .orb),
                  folded: try fields.decodeIfPresent(Bool.self, forKey: .folded))
    }

    func encode(to encoder: any Encoder) throws {
        try spot.encode(to: encoder)
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encodeIfPresent(glass, forKey: .glass)
        try fields.encodeIfPresent(sized, forKey: .sized)
        try fields.encodeIfPresent(orb, forKey: .orb)
        try fields.encodeIfPresent(folded, forKey: .folded)
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? { deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID }

    var identity: String? {
        guard let displayID, let named = unsafe CGDisplayCreateUUIDFromDisplayID(displayID) else { return nil }
        let uuid = unsafe named.takeRetainedValue()
        return CFUUIDCreateString(nil, uuid) as String
    }
}
