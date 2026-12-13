import SwiftUI
import AppKit
import NativeAgentShared

// Blueprint: | `SessionDragSourceView.swift` | `SessionDragSource`: AppKit desktop-detach bridge and monitor teardown |

enum SessionDragPresentation {
    static func shouldDetach(
        pressedMouseButtons: Int,
        screenPoint: NSPoint,
        visibleWindowFrames: [NSRect]
    ) -> Bool {
        guard pressedMouseButtons & 0x1 == 0 else { return false }
        return !visibleWindowFrames.contains { $0.insetBy(dx: -1, dy: -1).contains(screenPoint) }
    }
}
import UniformTypeIdentifiers

private let sessionDragUTI = "com.nativeagent.chat-session"

struct SessionDragSource: NSViewRepresentable {
    let sessionId: String
    let sessionTitle: String

    func makeNSView(context: Context) -> SessionDragSourceNSView {
        let view = SessionDragSourceNSView()
        view.sessionId = sessionId
        view.sessionTitle = sessionTitle
        return view
    }

    func updateNSView(_ nsView: SessionDragSourceNSView, context: Context) {
        nsView.sessionId = sessionId
        nsView.sessionTitle = sessionTitle
    }

    static func dismantleNSView(_ nsView: SessionDragSourceNSView, coordinator: ()) {
        nsView.teardownMonitor()
    }
}

final class SessionDragSourceNSView: NSView, NSDraggingSource {
    var sessionId: String = ""
    var sessionTitle: String = ""

    private var eventMonitor: Any?
    private var pressStart: NSPoint?
    private var dragInFlight = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeMonitor()
        guard window != nil else { return }
        installMonitor()
    }

    private func removeMonitor() {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor); self.eventMonitor = nil }
        pressStart = nil
    }

    func teardownMonitor() { removeMonitor() }

    private func installMonitor() {
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            guard let self else { return event }
            switch event.type {
            case .leftMouseDown:
                guard let win = self.window, event.window === win, !self.dragInFlight else { return event }
                let pointInView = self.convert(event.locationInWindow, from: nil)
                self.pressStart = self.bounds.contains(pointInView) ? event.locationInWindow : nil
            case .leftMouseDragged:
                guard let start = self.pressStart, !self.dragInFlight else { return event }
                let dx = event.locationInWindow.x - start.x
                let dy = event.locationInWindow.y - start.y
                if hypot(dx, dy) > 4 {
                    self.pressStart = nil
                    self.dragInFlight = true
                    self.beginDrag(with: event)
                    return nil
                }
            case .leftMouseUp:
                self.pressStart = nil
            default:
                break
            }
            return event
        }
    }

    private func beginDrag(with event: NSEvent) {
        let pbItem = NSPasteboardItem()
        let idData = Data(sessionId.utf8)
        pbItem.setData(idData, forType: NSPasteboard.PasteboardType(sessionDragUTI))

        let dragItem = NSDraggingItem(pasteboardWriter: pbItem)
        let image = makeDragImage()
        let pointInView = convert(event.locationInWindow, from: nil)
        let imageOrigin = NSPoint(x: pointInView.x - image.size.width / 2,
                                  y: pointInView.y - image.size.height / 2)
        dragItem.setDraggingFrame(NSRect(origin: imageOrigin, size: image.size), contents: image)

        let session = beginDraggingSession(with: [dragItem], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = false
    }

    private func makeDragImage() -> NSImage {
        let title = sessionTitle.isEmpty ? "Chat" : sessionTitle
        let attrs: [NSAttributedString.Key: Any] = [
            .font: ShellType.appKit(ShellType.labelSize, weight: .medium),
            .foregroundColor: NSColor.labelColor,
        ]
        let attr = NSAttributedString(string: title, attributes: attrs)
        let textSize = attr.size()
        let pad = NSSize(width: NativeAgentSpacing.lg, height: NativeAgentSpacing.sm)
        let size = NSSize(width: min(240, textSize.width + pad.width * 2),
                          height: textSize.height + pad.height * 2)
        let image = NSImage(size: size)
        image.lockFocus()
        let rect = NSRect(origin: .zero, size: size)
        let path = NSBezierPath(roundedRect: rect, xRadius: ShellRadius.control, yRadius: ShellRadius.control)
        NSColor.controlBackgroundColor.withAlphaComponent(0.95).setFill()
        path.fill()
        NSColor.separatorColor.setStroke()
        path.lineWidth = 1
        path.stroke()
        let clip = size.width - pad.width * 2
        let drawRect = NSRect(x: pad.width,
                              y: (size.height - textSize.height) / 2,
                              width: clip,
                              height: textSize.height)
        attr.draw(with: drawRect, options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin])
        image.unlockFocus()
        return image
    }


    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession,
                         endedAt screenPoint: NSPoint,
                         operation: NSDragOperation) {
        dragInFlight = false
        let visibleFrames = NSApp.windows.compactMap { window -> NSRect? in
            guard window.isVisible, window.frame.width > 1, window.frame.height > 1 else { return nil }
            return window.frame
        }
        guard SessionDragPresentation.shouldDetach(
            pressedMouseButtons: NSEvent.pressedMouseButtons,
            screenPoint: screenPoint,
            visibleWindowFrames: visibleFrames
        ) else { return }
        let sid = sessionId
        Task { @MainActor in
            await DetachedChatWindowController.shared.open(sessionId: sid, origin: screenPoint)
        }
    }

}
