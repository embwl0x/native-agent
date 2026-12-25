import AppKit
import NativeAgentShared
import SwiftUI
// Blueprint: | `FileDrag.swift` | `FileDrag`: a drag that asks for its file when it starts and leaves the hand with a real one once it is there and the button is still down, so the Finder and the chat both take it; and `FileGrip`, what is pressed and dragged that way over a picture drawn by SwiftUI |

@MainActor
final class FileDrag: NSObject, NSDraggingSource {
    typealias File = @MainActor () async throws -> URL?

    private var asking: Task<Void, Never>?
    private var latest: NSEvent?

    func moved(_ event: NSEvent, from view: NSView, frame: NSRect, picture: NSImage?, file: @escaping File) {
        latest = event
        guard asking == nil else { return }
        asking = Task { [weak self, weak view] in
            let url = try? await file()
            guard let self, !Task.isCancelled, let url, let view, let latest, NSEvent.pressedMouseButtons & 1 == 1 else { return }
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            item.setDraggingFrame(frame, contents: picture ?? NSWorkspace.shared.icon(forFile: url.path))
            view.beginDraggingSession(with: [item], event: latest, source: self)
        }
    }

    func end() {
        asking?.cancel()
        (asking, latest) = (nil, nil)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) { end() }
}

struct FileGrip: NSViewRepresentable {
    let picture: () -> NSImage?
    let file: FileDrag.File
    let press: () -> Void

    func makeNSView(context: Context) -> Grip { Grip() }
    func updateNSView(_ view: Grip, context: Context) { (view.picture, view.file, view.press) = (picture, file, press) }
    static func dismantleNSView(_ view: Grip, coordinator: ()) { view.drag.end() }

    final class Grip: NSView {
        fileprivate var picture: () -> NSImage? = { nil }
        fileprivate var file: FileDrag.File = { nil }
        fileprivate var press: () -> Void = {}
        fileprivate let drag = FileDrag()
        private var pressed: NSPoint?

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            let event = NSApp.currentEvent
            let asksMenu = event?.type == .rightMouseDown || event?.type == .leftMouseDown && event?.modifierFlags.contains(.control) == true
            return asksMenu ? nil : super.hitTest(point)
        }

        override func mouseDown(with event: NSEvent) { pressed = event.locationInWindow }

        override func mouseDragged(with event: NSEvent) {
            guard let pressed, hypot(event.locationInWindow.x - pressed.x, event.locationInWindow.y - pressed.y) > 4 else { return }
            drag.moved(event, from: self, frame: bounds, picture: picture(), file: file)
        }

        override func mouseUp(with event: NSEvent) {
            drag.end()
            let moved = pressed.map { hypot(event.locationInWindow.x - $0.x, event.locationInWindow.y - $0.y) > 4 } ?? true
            pressed = nil
            if !moved, bounds.contains(convert(event.locationInWindow, from: nil)) { press() }
        }
    }
}
