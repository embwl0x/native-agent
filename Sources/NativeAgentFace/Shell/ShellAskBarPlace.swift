import AppKit
import NativeAgentShared
import SwiftUI
// Blueprint: | `ShellAskBarPlace.swift` | `ShellAskBarPlace`: where a page's ask bar stands, so a press in its window finds the bar's own hand and can put the caret in it (`Bar`); a bar that is only kept laid out has none |

struct ShellAskBarPlace: NSViewRepresentable {
    struct Bar {
        let hand: ConversationHand
        let come: @MainActor () -> Void
    }

    let bar: Bar?

    func makeNSView(context: Context) -> Mark { Mark() }
    func updateNSView(_ mark: Mark, context: Context) {
        mark.bar = bar
        Self.mounted.add(mark)
    }
    static func dismantleNSView(_ mark: Mark, coordinator: ()) { mounted.remove(mark) }

    @MainActor private static let mounted = NSHashTable<Mark>.weakObjects()

    @MainActor static func bar(in window: NSWindow) -> Bar? {
        mounted.allObjects.first { $0.window === window && $0.bar != nil && !$0.isHiddenOrHasHiddenAncestor }?.bar
    }

    final class Mark: NSView {
        var bar: Bar?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
