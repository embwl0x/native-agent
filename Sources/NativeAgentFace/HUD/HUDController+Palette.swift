import AppKit
import NativeAgentShared
// Blueprint: | `HUDController+Palette.swift` | The command palette in HUD view: while the HUD is up it alone answers the palette request (the Desk shown in its page pane answers with its own instead, as the window's Desk does), opening the shell's one `CommandPaletteView` as a pane on the HUD's glass, centred on the display of the pane the user types in (else the pointer's) a fifth of the way down and growing downward, the places closed first so a choice opens as the page, not a peek, and taking keyboard focus; Escape or a finished choice (its `isPresented`), a press anywhere outside its glass, or its window resigning key closes it through the HUD's leaving motion, and keyboard focus goes back to the pane that had it when the palette still held focus, or to Chat when the choice opened Chat |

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
        let asked = center.addObserver(of: nil, for: OpenCommandPaletteRequest.self) { _ in
            HUDController.shared.askedForPalette()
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

    private func askedForPalette() {
        guard isOn, !deskAnswers else { return }
        openPalette()
    }

    private var deskAnswers: Bool {
        guard DeskWindowPresentation.shared.hasMountedEditor, case .place(.item(let item))? = shown,
              let page = panels[.page], page.isVisible, !HUDMotion.leaving(page) else { return false }
        return (SidebarItem.shellHome(for: item)?.parent ?? item) == .desk
    }

    func openPalette() {
        guard isOn else { return }
        if let key = NSApp.keyWindow as? HUDPanel, key.pane != .palette { Self.paletteReturn = key }
        if placesOpen { closePlaces() }
        show(.palette)
        panels[.palette]?.makeKey()
        RendererProtection.shared.publish()
    }

    func closePalette() {
        guard paletteOpen, let panel = panels[.palette] else { return }
        let held = panel.isKeyWindow
        let returning = Self.paletteReturn as? HUDPanel
        Self.paletteReturn = nil
        close(.palette)
        if held {
            let next = [returning, panels[.chat]].compactMap { $0 }.first { $0.isVisible && !HUDMotion.leaving($0) }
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
        return DetachedChatFramePlacement.clamp(NSRect(x: visible.midX - size.width / 2, y: top - size.height,
                                                       width: size.width, height: size.height), within: visible)
    }
}
