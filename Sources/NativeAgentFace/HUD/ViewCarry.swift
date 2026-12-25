import AppKit
import NativeAgentShared
// Blueprint: | `ViewCarry.swift` | `ViewCarry`: one drag of a view by its title from its conversation onto the desktop, from the lift to its one end: its window opens under the pointer as a carrier, drawing the view at rest and taking no input until the body says the view is out to the desktop (`HUDOwnPane`), moved by `HUDDrag`; it holds that window and the showing it was lifted from, and ends once, on its own gesture's end, the button found up (before its window opened too), Escape, its conversation changing, the HUD closing, or its window or the view leaving; let go over the chat, or stopped by any of the others but those two, it goes back; a take-out the body refuses closes the carrier it holds, never a window a view stands in |

@MainActor
final class ViewCarry {
    private enum End { case dropped(NSPoint), back, gone }

    private static var current: ViewCarry?

    private let page: String
    private let parts: (session: String, id: String)
    private let showing: String?
    private let levers: ViewLevers
    private let appModel: AppModel
    private let start = NSEvent.mouseLocation
    private weak var panel: HUDPanel?
    private var drag: HUDDrag?
    private var end: End?
    private var out = false

    static func lift(_ page: String, at grip: CGPoint, levers: ViewLevers, appModel: AppModel) {
        guard HUDController.shared.isOn, !HUDMotion.locked, current == nil, let parts = PageFaceKey.paneParts(page) else { return }
        let carry = ViewCarry(page, parts: parts, levers: levers, appModel: appModel)
        current = carry
        Task { await carry.run(from: grip) }
    }

    static func follow() {
        guard let carry = current else { return }
        if carry.appModel.activeChatSessionId != carry.parts.session { return carry.finish(.back) }
        if carry.shown != carry.showing { return carry.finish(.gone) }
        guard NSEvent.pressedMouseButtons & 1 != 0 else { return release(carry.page) }
        _ = carry.drag?.moved(to: NSEvent.mouseLocation)
    }

    static func release(_ page: String) {
        guard let carry = current, carry.page == page else { return }
        carry.finish(overChat ? .back : .dropped(NSEvent.mouseLocation))
    }

    static func parted(_ panel: HUDPanel) {
        guard let carry = current, carry.panel === panel else { return }
        carry.finish(.gone)
    }

    @discardableResult
    static func cancel() -> Bool {
        guard let carry = current, carry.end == nil else { return false }
        carry.finish(.back)
        return true
    }

    private init(_ page: String, parts: (session: String, id: String), levers: ViewLevers, appModel: AppModel) {
        self.page = page
        self.parts = parts
        self.levers = levers
        self.appModel = appModel
        showing = appModel.face.slot(.page(page)).value(as: PartFaceSnapshot.self)?.version
    }

    private var stands: PartFaceSnapshot? { appModel.face.slot(.page(page)).value(as: PartFaceSnapshot.self) }
    private var shown: String? { stands?.version }

    private func finish(_ end: End) {
        guard self.end == nil else { return }
        self.end = end
        if case .dropped = end { _ = drag?.release() } else { drag?.cancel() }
        drag = nil
        Self.current = nil
        settle()
    }

    private func settle() {
        if out, case .back? = end { ViewTakeOut.putBack(page, levers: levers, appModel: appModel) }
    }

    private func run(from grip: CGPoint) async {
        let hud = HUDController.shared
        let taking = Task { await ViewTakeOut.act(levers.out, on: page, levers: levers, appModel: appModel) }
        var ask = ViewTakeOut.ask(parts)
        ask.x = Double(start.x - grip.x - HUDPaneBar.inset)
        ask.y = Double(HUDController.primaryTop - start.y - grip.y - NativeAgentSpacing.md)
        ask.width = PaneLook.column.map { min(max(Double($0), PaneRoom.widths.lowerBound), PaneRoom.widths.upperBound) }
        _ = await hud.framePane(ask)
        panel = hud.visiblePanels.first { $0.pane == .own(page) }
        if end == nil, let panel {
            drag = HUDDrag(carrying: panel)
            Self.follow()
        } else if case .dropped(let point)? = end, shown == showing, let x = ask.x, let y = ask.y {
            (ask.x, ask.y) = (x + Double(point.x - start.x), y - Double(point.y - start.y))
            _ = await hud.framePane(ask)
        }
        guard await taking.value else {
            finish(.gone)
            if let panel, stands?.host != .desktop, panel.isVisible, panel.opening == nil { hud.hidePane(page, from: panel.feel) }
            return
        }
        WorkPaneState.shared.hold(parts.id, in: parts.session)
        out = true
        settle()
    }

    private static var overChat: Bool {
        let chat = HUDController.shared.visiblePanels.first { $0.pane == .chat }
        return chat?.paneFrame.insetBy(dx: HUDPanel.margin, dy: HUDPanel.margin).contains(NSEvent.mouseLocation) == true
    }
}
