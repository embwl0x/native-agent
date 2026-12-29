#if os(macOS)
import AppKit
import SwiftUI
// Blueprint: | `FaceEscape.swift` | What Escape does in a window, decided in one place (`FaceEscapes.press`), nearest first: a thing being dragged goes back, an open find closes, then the field typed in has it, a character being composed or an open list (`FaceEscapeUser`), then what is held is let go; one key monitor for every window; what is held or open says so by a `FaceEscape` in its window, heeded where its holder `listens`; a window that has more for Escape to do (`FaceEscapeWindow`, a HUD pane, which folds last) hears the key itself and asks here first |

@MainActor public protocol FaceEscapeUser: NSView {
    func closesList() -> Bool
}

@MainActor public protocol FaceEscapeWindow: NSWindow {}

@MainActor public enum FaceEscapes {
    public enum Press { case taken, typed, free }

    private static let users = NSHashTable<NSView>.weakObjects()
    private static let listeners = NSHashTable<FaceEscape.Listener>.weakObjects()
    private static var monitor: Any?

    public static func join(_ user: any FaceEscapeUser) {
        users.add(user)
        listen()
    }

    public static func press(in window: NSWindow) -> Press {
        let holders = listeners.allObjects.filter { $0.hears(in: window) }.compactMap(\.holder)
        if holders.contains(where: { $0.putBack() }) || holders.contains(where: { $0.closes() }) { return .taken }
        if (window.firstResponder as? NSTextView)?.hasMarkedText() == true { return .typed }
        if users.allObjects.contains(where: { unsafe $0.window === window && ($0 as? any FaceEscapeUser)?.closesList() == true }) { return .taken }
        return holders.contains { $0.letGo() } ? .taken : .free
    }

    fileprivate static func add(_ listener: FaceEscape.Listener) {
        listeners.add(listener)
        listen()
    }

    fileprivate static func remove(_ listener: FaceEscape.Listener) { listeners.remove(listener) }

    private static func listen() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53, event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
                  let window = event.window, !(window is any FaceEscapeWindow) else { return event }
            return press(in: window) == .taken ? nil : event
        }
    }
}

public struct FaceEscape: NSViewRepresentable {
    let holder: any FaceEscapeHolder
    let listens: @MainActor (NSWindow) -> Bool

    public init(holder: any FaceEscapeHolder, listens: @escaping @MainActor (NSWindow) -> Bool = { _ in true }) {
        self.holder = holder
        self.listens = listens
    }

    public func makeNSView(context: Context) -> Listener { Listener() }
    public func updateNSView(_ listener: Listener, context: Context) {
        listener.holder = holder
        listener.listens = listens
    }
    public static func dismantleNSView(_ listener: Listener, coordinator: ()) { FaceEscapes.remove(listener) }

    public final class Listener: NSView {
        fileprivate weak var holder: (any FaceEscapeHolder)?
        fileprivate var listens: @MainActor (NSWindow) -> Bool = { _ in true }

        public override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if unsafe window == nil { FaceEscapes.remove(self) } else { FaceEscapes.add(self) }
        }

        fileprivate func hears(in window: NSWindow) -> Bool {
            unsafe self.window === window && !isHiddenOrHasHiddenAncestor && listens(window)
        }
    }
}
#endif
