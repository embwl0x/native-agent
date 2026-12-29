import SwiftUI
import AppKit
import NativeAgentShared

// Blueprint: | `SessionDragSourceView.swift` | `SessionDragSource`: AppKit desktop-detach bridge; one shared mouse monitor, installed while a row exists, routes a press to the row under the pointer |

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

let chatSessionDragType = "com.nativeagent.chat-session"

struct SessionDragSource: NSViewRepresentable {
    @Environment(\.chatStage) private var chatStage
    let sessionId: String
    let sessionTitle: String

    func makeNSView(context: Context) -> SessionDragSourceNSView {
        let view = SessionDragSourceNSView()
        view.sessionId = sessionId
        view.sessionTitle = sessionTitle
        return view
    }

    func updateNSView(_ nsView: SessionDragSourceNSView, context: Context) {
        nsView.enabled = chatStage.shown && context.environment.isEnabled && !context.environment.quietOffscreenRead
        nsView.sessionId = sessionId
        nsView.sessionTitle = sessionTitle
    }

    static func dismantleNSView(_ nsView: SessionDragSourceNSView, coordinator: ()) {
        SessionDragRows.leave(nsView)
    }
}

@MainActor
enum SessionDragRows {
    private static let rows = NSHashTable<SessionDragSourceNSView>.weakObjects()
    private static var monitor: Any?
    private static weak var pressed: SessionDragSourceNSView?
    private static var pressStart: NSPoint?

    static func join(_ row: SessionDragSourceNSView) {
        rows.add(row)
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { event in
            route(event)
        }
    }

    static func leave(_ row: SessionDragSourceNSView) {
        rows.remove(row)
        cancel(row)
        guard rows.allObjects.isEmpty, let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
    }

    static func cancel(in window: NSWindow) {
        if pressed?.window === window { pressed = nil; pressStart = nil }
    }

    static func cancel(_ row: SessionDragSourceNSView) {
        if pressed === row { pressed = nil; pressStart = nil }
    }

    private static func route(_ event: NSEvent) -> NSEvent? {
        switch event.type {
        case .leftMouseDown:
            pressed = rows.allObjects.first { row in
                row.accepts(event.locationInWindow, in: event.window)
            }
            pressStart = pressed == nil ? nil : event.locationInWindow
        case .leftMouseDragged:
            guard let row = pressed, let start = pressStart, !row.dragInFlight else { return event }
            guard row.accepts(start, in: event.window) else {
                pressed = nil
                pressStart = nil
                return event
            }
            let dx = event.locationInWindow.x - start.x
            let dy = event.locationInWindow.y - start.y
            if hypot(dx, dy) > 4 {
                pressed = nil
                pressStart = nil
                row.beginDrag(with: event)
                return nil
            }
        case .leftMouseUp:
            pressed = nil
            pressStart = nil
        default:
            break
        }
        return event
    }
}

final class SessionDragSourceNSView: NSView, NSDraggingSource {
    var enabled = false {
        didSet { if !enabled { SessionDragRows.cancel(self) } }
    }
    var sessionId: String = "" {
        didSet { if sessionId != oldValue { SessionDragRows.cancel(self) } }
    }

    fileprivate func accepts(_ point: NSPoint, in target: NSWindow?) -> Bool {
        guard enabled, !dragInFlight, let window, target === window, !isHiddenOrHasHiddenAncestor,
              visibleRect.contains(convert(point, from: nil)) else { return false }
        return ChatCommandSeat.shared.exposed(in: window) != nil
    }
    var sessionTitle: String = ""
    fileprivate var dragInFlight = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { SessionDragRows.leave(self) } else { SessionDragRows.join(self) }
    }

    fileprivate func beginDrag(with event: NSEvent) {
        dragInFlight = true
        let pbItem = NSPasteboardItem()
        let idData = Data(sessionId.utf8)
        pbItem.setData(idData, forType: NSPasteboard.PasteboardType(chatSessionDragType))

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
        guard enabled, let window, ChatCommandSeat.shared.exposed(in: window) != nil else { return }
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
