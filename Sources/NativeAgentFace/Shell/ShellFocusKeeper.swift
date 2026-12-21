import AppKit
import NativeAgentShared
import SwiftUI
// Blueprint: | `ShellFocusKeeper.swift` | `ShellFocusKeeper`: keyboard focus never rests on a stage that is not shown; it reads the stages of whatever holds focus (`faceStages`) and puts focus down the moment one of them is hidden |

struct ShellFocusKeeper: View {
    @FocusedValue(\.faceStages) private var stages

    var body: some View {
        Release(hidden: stages?.contains { !$0.shown } == true)
    }

    private struct Release: NSViewRepresentable {
        let hidden: Bool

        func makeNSView(context: Context) -> Mark { Mark() }

        func updateNSView(_ view: Mark, context: Context) {
            if hidden { view.window?.makeFirstResponder(nil) }
        }
    }

    private final class Mark: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
