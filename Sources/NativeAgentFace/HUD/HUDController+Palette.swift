import AppKit
import NativeAgentShared
// Blueprint: | `HUDController+Palette.swift` | One HUD search, centred on the typing pane's screen, holding the previous place until navigation and returning focus on dismissal |

extension HUDController {
    private static let paletteDrop: CGFloat = 0.2
    @MainActor private static var paletteHeard: [Any] = []
    @MainActor private static weak var paletteReturn: NSWindow?

    var paletteOpen: Bool {
        guard let panel = panels[.palette] else { return false }
        return panel.isVisible && !HUDMotion.leaving(panel)
    }

    func hearPalette() {
        guard Self.paletteHeard.isEmpty else { return }
        let center = NotificationCenter.default
        let asked = center.addObserver(of: nil, for: OpenCommandPaletteRequest.self) { request in
            HUDController.shared.openPalette(deskOnly: request.deskOnly)
        }
        let resigned = center.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: .main) { notice in
            guard let window = notice.object as? NSWindow else { return }
            MainActor.assumeIsolated {
                guard let panel = window as? HUDPanel, panel.pane == .palette else { return }
                HUDController.shared.closePalette()
            }
        }
        Self.paletteHeard = [asked, resigned]
    }

    private func openPalette(deskOnly: Bool) {
        guard isOn else { return }
        if paletteOpen, let palette {
            palette.deskOnly = deskOnly
            panels[.palette]?.makeKey()
            return
        }
        let key = NSApp.keyWindow as? HUDPanel
        Self.paletteReturn = key?.pane == .palette ? nil : key
        palette = CommandPaletteModel(deskOnly: deskOnly)
        endGrace()
        show(.palette)
        panels[.palette]?.makeKey()
        RendererProtection.shared.publish()
    }

    func preparePaletteLanding(_ target: FacePaletteTarget) {
        if case .archived = target { return }
        if isOn, placesOpen { closePlaces() }
    }

    func closePalette() {
        guard paletteOpen, let panel = panels[.palette] else { return }
        let held = panel.isKeyWindow
        let returning = Self.paletteReturn as? HUDPanel
        Self.paletteReturn = nil
        close(.palette)
        judgePlaces()
        if held {
            let next = [returning, panels[.chat]].compactMap { $0 }.first { $0.isVisible && !HUDMotion.leaving($0) && !$0.lift.away }
            next?.makeKey()
        }
        RendererProtection.shared.publish()
    }

    func paletteLands(on pane: HUDPane) {
        guard paletteOpen, panels[.palette]?.isKeyWindow == true, let landing = panels[pane] else { return }
        Self.paletteReturn = landing
    }

    func pressedPalette(at point: NSPoint) {
        guard paletteOpen, let panel = panels[.palette], !HUDTouch.solid(panel).contains(point) else { return }
        closePalette()
    }

    func paletteFrame(_ size: NSSize) -> NSRect {
        let point = NSEvent.mouseLocation
        let screen = (NSApp.keyWindow as? HUDPanel)?.screen
            ?? NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let top = visible.maxY - visible.height * Self.paletteDrop + HUDPanel.margin
        return WindowFrame.fit(NSRect(x: visible.midX - size.width / 2, y: top - size.height,
                                                       width: size.width, height: size.height), in: visible)
    }
}
