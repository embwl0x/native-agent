import CoreGraphics
import SwiftUI
#if os(macOS)
import AppKit
import Foundation
#endif
// Blueprint: | `OwnControls.swift` | `OwnControls`: each named control of the app's own while it is mounted, and where it shows on screen now when the agent rings it by name |

#if os(macOS)
extension View {
    @ViewBuilder public func ownControl(_ name: OwnControlName?) -> some View {
        if let name { background(OwnControlAnchor(name: name)) } else { self }
    }
}

@MainActor
public enum OwnControls {
    fileprivate static let anchors = NSHashTable<OwnControlAnchor.AnchorView>.weakObjects()

    public static func screenFrame(of name: OwnControlName) -> CGRect? {
        let showing = anchors.allObjects.filter { $0.name == name && $0.isShowing }
        guard let view = showing.min(by: { rank($0) < rank($1) }), let window = unsafe view.window else { return nil }
        let onScreen = window.convertToScreen(view.convert(view.visibleRect, to: nil))
        let primary = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: onScreen.minX, y: primary - onScreen.maxY, width: onScreen.width, height: onScreen.height)
    }

    private static func rank(_ view: NSView) -> Int {
        guard let window = unsafe view.window else { return 3 }
        if window.isKeyWindow { return 0 }
        return window.level.rawValue > NSWindow.Level.normal.rawValue ? 1 : 2
    }
}

private struct OwnControlAnchor: NSViewRepresentable {
    let name: OwnControlName

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.name = name
        OwnControls.anchors.add(view)
        return view
    }

    func updateNSView(_ view: AnchorView, context: Context) { view.name = name }

    static func dismantleNSView(_ view: AnchorView, coordinator: ()) { OwnControls.anchors.remove(view) }

    final class AnchorView: NSView {
        var name: OwnControlName?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        var isShowing: Bool {
            guard let window = unsafe window, window.isVisible, !window.isMiniaturized, window.alphaValue > 0,
                  window.occlusionState.contains(.visible), !isHiddenOrHasHiddenAncestor else { return false }
            return !visibleRect.isEmpty
        }
    }
}
#else
extension View {
    public func ownControl(_ name: OwnControlName?) -> some View { self }
}
#endif
