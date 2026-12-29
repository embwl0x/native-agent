// Blueprint: | `HUDController+Placing.swift` | Where a HUD pane with no standing goes: its default place or beside the card (Work then to the free spot nearest there, `drawn`), inside the display it is on; the sizes a pane opens at; which way a pane that sizes itself grows, and its window kept on that edge as its content resizes; and what fits a frame to a display |

import AppKit
import NativeAgentShared

extension HUDController {
    func place(_ panel: HUDPanel, at handoff: NSRect? = nil) {
        if folded(panel) {
            let whole = panel.pane == .chat ? key(.chat) == Self.smallChat ? smallFrame() : fullFrame()
                : standing(panel.pane)?.spot.placed(HUDPanel.resizable(panel.pane) ? nil : panel.frame.size)
            if let whole { panel.setFrame(whole, display: false) }
            settleOrbs(folding: panel)
        } else {
            panel.given = nil
            let frame = handoff ?? drawn(panel)
            if standing(panel.pane) == nil { panel.given = HUDSpot(frame, on: Self.screen(containing: frame)) }
            if panel.frame != frame { panel.setFrame(frame, display: false) }
        }
        frames[panel.pane] = panel.frame
    }

    static func edges(of frame: NSRect) -> Set<NSRectEdge> {
        screen(containing: frame).map { HUDMotion.flushEdges(frame, in: $0.visibleFrame) } ?? []
    }

    func defaultFrame(_ pane: HUDPane, size: NSSize) -> NSRect {
        let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let inset = Self.inset, margin = HUDPanel.margin
        func origin(width: CGFloat, leading: Bool) -> CGFloat {
            leading == TranscriptDirection.rightToLeft ? visible.maxX - inset + margin - width : visible.minX + inset - margin
        }
        switch pane {
        case .presence:
            return WindowFrame.fit(NSRect(x: origin(width: size.width, leading: true), y: visible.maxY - 170 + margin - size.height, width: size.width, height: size.height), in: visible)
        case .chat:
            let width = HUDPanel.chatGlass.width + 2 * margin
            let height = min(HUDPanel.chatGlass.height, max(360, visible.height - 64 - inset)) + 2 * margin
            return WindowFrame.fit(NSRect(x: origin(width: width, leading: false), y: visible.minY + inset - margin, width: width, height: height),
                            in: visible)
        case .page, .own, .work: return besidePresence(size)
        case .palette: return paletteFrame(size)
        }
    }

    func fullFrame() -> NSRect { standings[HUDPane.chat.key]?.spot.placed() ?? defaultFrame(.chat, size: .zero) }

    func besidePresence(_ size: NSSize) -> NSRect {
        guard let presence = panels[.presence].map({ resting($0) }), let visible = Self.screen(containing: presence)?.visibleFrame else {
            let visible = pageVisible()
            let origin = NSPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2)
            return WindowFrame.fit(NSRect(origin: origin, size: size), in: visible)
        }
        let margin = HUDPanel.margin
        let x = presence.midX < visible.midX ? presence.maxX - margin : presence.minX + margin - size.width
        return WindowFrame.fit(NSRect(x: x, y: presence.maxY - size.height, width: size.width, height: size.height), in: visible)
    }

    func pageVisible() -> NSRect {
        let open = panels[.page].flatMap { Self.screen(containing: $0.paneFrame) }
        return (open ?? panels[.presence].flatMap { Self.screen(containing: $0.frame) } ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    }

    func pageSize() -> NSSize {
        let visible = pageVisible()
        let margin = 2 * HUDPanel.margin
        let size = standings[HUDPane.page.key]?.spot.frame.size
            ?? NSSize(width: min(620, visible.width - 2 * Self.inset) + margin, height: min(720, visible.height - 2 * Self.inset) + margin)
        let least = HUDPanel.minSize(.page)
        return NSSize(width: min(max(size.width, least.width + margin), visible.width),
                      height: min(max(size.height, least.height + margin), visible.height))
    }

    func ownSize(_ key: String) -> NSSize {
        let visible = pageVisible()
        let margin = 2 * HUDPanel.margin
        let size = standings[key]?.spot.frame.size ?? NSSize(width: 420 + margin, height: 520 + margin)
        return NSSize(width: min(size.width, visible.width), height: min(size.height, visible.height))
    }

    @discardableResult
    func growth(_ pane: HUDPane, frame: NSRect, edges: Set<NSRectEdge>, in visible: NSRect) -> Bool {
        let up: Bool
        if edges.contains(.minY) { up = true }
        else if edges.contains(.maxY) { up = false }
        else if growsUp.contains(pane) { up = frame.minY < visible.midY }
        else { up = frame.maxY < visible.midY }
        if up != growsUp.contains(pane) {
            if up { growsUp.insert(pane) } else { growsUp.remove(pane) }
        }
        return up
    }

    func contentResized(_ panel: HUDPanel) {
        let now = panel.frame
        let pane = panel.pane
        if pane == .presence || pane == .page { placesMoved() }
        guard isOn, !HUDPanel.resizable(pane), let old = frames[pane], old.size != now.size,
              let visible = Self.screen(containing: old)?.visibleFrame else {
            frames[pane] = now
            return
        }
        let x = Self.edges(of: old).contains(.maxX) ? old.maxX - now.width : old.minX
        let y = growsUp.contains(pane) ? old.minY : old.maxY - now.height
        let frame = WindowFrame.fit(NSRect(x: x, y: y, width: now.width, height: now.height), in: visible)
        frames[pane] = frame
        if frame != now { panel.setFrame(frame, display: true) }
    }

    static func screen(containing frame: NSRect) -> NSScreen? {
        func overlap(_ screen: NSScreen) -> CGFloat {
            let shared = frame.intersection(screen.frame)
            return shared.isNull ? 0 : shared.width * shared.height
        }
        return NSScreen.screens.max { overlap($0) < overlap($1) }.flatMap { overlap($0) > 0 ? $0 : nil } ?? NSScreen.main
    }
}
